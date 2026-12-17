use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use anyhow::{Result, anyhow};
use axum::{
    Json,
    extract::{Request, State},
    http::{Method, StatusCode, header},
    middleware::Next,
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize};

const SESSION_CACHE_TTL: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthUser {
    #[serde(rename = "accountId")]
    pub account_id: String,
    pub name: String,
    pub admin: bool,
    #[serde(rename = "instanceId", default)]
    pub instance_id: String,
}

#[derive(Clone)]
pub struct AuthService {
    fallback_token: String,
    jiyi_auth_url: Option<String>,
    http: reqwest::Client,
    cache: Arc<Mutex<HashMap<String, (AuthUser, Instant)>>>,
}

#[derive(Debug, Deserialize)]
pub struct JiyiLoginPayload {
    pub name: String,
    pub password: String,
}

#[derive(Debug, Deserialize)]
pub struct JiyiRegisterPayload {
    pub name: String,
    pub password: String,
    pub invite: String,
}

#[derive(Debug, Clone)]
pub struct CallerToken(pub String);

#[derive(Debug, Serialize, Deserialize)]
pub struct JiyiInviteResponse {
    pub code: String,
    #[serde(default)]
    pub days: i64,
    #[serde(default)]
    pub uses: i64,
    #[serde(rename = "serviceUrl", default)]
    pub service_url: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct JiyiLoginResponse {
    pub token: String,
    pub name: String,
    pub admin: bool,
    #[serde(rename = "instanceId", default)]
    pub instance_id: String,
    #[serde(rename = "accountId", default)]
    pub account_id: String,
}

impl AuthService {
    pub fn new(fallback_token: String, jiyi_auth_url: Option<String>) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(12))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            fallback_token,
            jiyi_auth_url,
            http,
            cache: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn jiyi_url(&self) -> Option<&str> {
        self.jiyi_auth_url.as_deref()
    }

    pub fn is_jiyi_mode(&self) -> bool {
        self.jiyi_auth_url.is_some()
    }

    pub async fn fetch_jiyi_instance_id(&self) -> Option<String> {
        let base = self.jiyi_auth_url.as_deref()?;
        let resp = self
            .http
            .get(format!("{base}/api/v2/status"))
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let val: serde_json::Value = resp.json().await.ok()?;
        val.get("instanceId")
            .and_then(|v| v.as_str())
            .map(ToOwned::to_owned)
    }

    pub async fn login_via_jiyi(&self, req: JiyiLoginPayload) -> Result<(StatusCode, JiyiLoginResponse)> {
        let base = self
            .jiyi_auth_url
            .as_deref()
            .ok_or_else(|| anyhow!("当前 NAS 服务端未绑定迹忆账号地址（JIYI_AUTH_URL）"))?;
        let resp = self
            .http
            .post(format!("{base}/api/v2/login"))
            .json(&serde_json::json!({
                "name": req.name.trim(),
                "password": req.password,
            }))
            .send()
            .await
            .map_err(|e| anyhow!("连接迹忆认证服务失败: {e}"))?;

        let status = StatusCode::from_u16(resp.status().as_u16())
            .unwrap_or(StatusCode::BAD_GATEWAY);
        if !status.is_success() {
            let err_msg = extract_jiyi_error(resp).await;
            return Err(anyhow!("{err_msg}"));
        }

        let parsed: JiyiLoginResponse = resp
            .json()
            .await
            .map_err(|e| anyhow!("解析迹忆登录响应失败: {e}"))?;

        let user = AuthUser {
            account_id: parsed.account_id.clone(),
            name: parsed.name.clone(),
            admin: parsed.admin,
            instance_id: parsed.instance_id.clone(),
        };
        self.cache_user(&parsed.token, user);
        Ok((StatusCode::OK, parsed))
    }

    pub async fn register_via_jiyi(
        &self,
        req: JiyiRegisterPayload,
    ) -> Result<(StatusCode, JiyiLoginResponse)> {
        let base = self
            .jiyi_auth_url
            .as_deref()
            .ok_or_else(|| anyhow!("当前 NAS 服务端未绑定迹忆账号地址（JIYI_AUTH_URL）"))?;
        let resp = self
            .http
            .post(format!("{base}/api/v2/register"))
            .json(&serde_json::json!({
                "name": req.name.trim(),
                "password": req.password,
                "invite": req.invite.trim(),
            }))
            .send()
            .await
            .map_err(|e| anyhow!("连接迹忆注册服务失败: {e}"))?;

        let status = StatusCode::from_u16(resp.status().as_u16())
            .unwrap_or(StatusCode::BAD_GATEWAY);
        if !status.is_success() {
            let err_msg = extract_jiyi_error(resp).await;
            return Err(anyhow!("{err_msg}"));
        }

        let parsed: JiyiLoginResponse = resp
            .json()
            .await
            .map_err(|e| anyhow!("解析迹忆注册响应失败: {e}"))?;

        let user = AuthUser {
            account_id: parsed.account_id.clone(),
            name: parsed.name.clone(),
            admin: parsed.admin,
            instance_id: parsed.instance_id.clone(),
        };
        self.cache_user(&parsed.token, user);
        Ok((StatusCode::OK, parsed))
    }

    pub async fn create_invite_via_jiyi(&self, caller_token: &str) -> Result<JiyiInviteResponse> {
        let base = self
            .jiyi_auth_url
            .as_deref()
            .ok_or_else(|| anyhow!("当前 NAS 服务端运行在独立令牌模式，未绑定《迹忆》账号服务"))?;
        let resp = self
            .http
            .post(format!("{base}/api/v2/invites"))
            .header(header::AUTHORIZATION, format!("Bearer {}", caller_token.trim()))
            .send()
            .await
            .map_err(|e| anyhow!("连接迹忆服务生成邀请码失败: {e}"))?;

        if !resp.status().is_success() {
            let err_msg = extract_jiyi_error(resp).await;
            return Err(anyhow!("{err_msg}"));
        }

        resp.json::<JiyiInviteResponse>()
            .await
            .map_err(|e| anyhow!("解析迹忆邀请码响应失败: {e}"))
    }

    pub async fn verify_token(&self, candidate: &str) -> Option<AuthUser> {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            return None;
        }

        // Always allow standalone admin fallback token (for CLI / standalone users)
        if constant_time_eq(trimmed.as_bytes(), self.fallback_token.as_bytes()) {
            return Some(AuthUser {
                account_id: "local_admin".to_string(),
                name: "NAS 管理员".to_string(),
                admin: true,
                instance_id: "standalone".to_string(),
            });
        }

        let base = self.jiyi_auth_url.as_deref()?;

        // Check short-lived cache first so media_kit range requests don't spam Jiyi /api/v2/me
        if let Ok(guard) = self.cache.lock()
            && let Some((user, expires)) = guard.get(trimmed)
            && *expires > Instant::now()
        {
            return Some(user.clone());
        }

        let resp = self
            .http
            .get(format!("{base}/api/v2/me"))
            .header(header::AUTHORIZATION, format!("Bearer {trimmed}"))
            .send()
            .await
            .ok()?;

        if !resp.status().is_success() {
            if let Ok(mut guard) = self.cache.lock() {
                guard.remove(trimmed);
            }
            return None;
        }

        let user: AuthUser = resp.json().await.ok()?;
        self.cache_user(trimmed, user.clone());
        Some(user)
    }

    fn cache_user(&self, token: &str, user: AuthUser) {
        if let Ok(mut guard) = self.cache.lock() {
            let now = Instant::now();
            guard.retain(|_, (_, exp)| *exp > now);
            guard.insert(token.to_string(), (user, now + SESSION_CACHE_TTL));
        }
    }
}

pub async fn require_auth(
    State(auth): State<AuthService>,
    mut req: Request,
    next: Next,
) -> Response {
    let path = req.uri().path();
    if req.method() == Method::OPTIONS
        || path == "/api/v1/health"
        || path == "/api/v1/auth/login"
        || path == "/api/v1/auth/register"
        || path == "/s"
        || path.starts_with("/s/")
        || path.starts_with("/api/v1/public/shares/")
    {
        return next.run(req).await;
    }

    let header_token = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .map(str::trim)
        .map(ToOwned::to_owned);

    let query_token = req.uri().query().and_then(|q| {
        q.split('&').find_map(|pair| {
            let (k, v) = pair.split_once('=')?;
            if k == "token" {
                Some(v.to_string())
            } else {
                None
            }
        })
    });

    if let Some(candidate) = header_token.or(query_token)
        && let Some(user) = auth.verify_token(&candidate).await
    {
        req.extensions_mut().insert(CallerToken(candidate));
        req.extensions_mut().insert(user);
        return next.run(req).await;
    }

    #[derive(Serialize)]
    struct ErrBody {
        error: &'static str,
    }
    (
        StatusCode::UNAUTHORIZED,
        Json(ErrBody {
            error: "登录会话已失效或令牌无效，请重新登录迹忆账号",
        }),
    )
        .into_response()
}

async fn extract_jiyi_error(resp: reqwest::Response) -> String {
    let status = resp.status();
    if let Ok(text) = resp.text().await {
        if let Ok(val) = serde_json::from_str::<serde_json::Value>(&text) {
            if let Some(detail) = val.get("detail").and_then(|v| v.as_str()) {
                return detail.to_string();
            }
            if let Some(err) = val.get("error").and_then(|v| v.as_str()) {
                return err.to_string();
            }
        }
        if !text.trim().is_empty() {
            return text;
        }
    }
    format!("认证失败（HTTP {}）", status.as_u16())
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}
