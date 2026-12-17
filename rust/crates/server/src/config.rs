use std::path::PathBuf;

use anyhow::{Context, Result};
use rand::RngCore;

#[derive(Debug, Clone)]
pub struct QbitConfig {
    pub url: String,
    pub username: String,
    pub password: String,
    /// Path inside the qBittorrent host/container that maps to `ServerConfig::downloads_dir()`
    /// (e.g. `/downloads` in Docker Compose). Used for saving & mapping streaming paths.
    pub download_path: Option<String>,
}

pub const DEFAULT_UPLOAD_TTL_SECS: u64 = 24 * 3600;

#[derive(Debug, Clone)]
pub struct ServerConfig {
    pub host: String,
    pub port: u16,
    pub data_dir: PathBuf,
    pub access_token: String,
    pub token_generated: bool,
    /// Optional URL of an existing Jiyi (迹忆) server (e.g. `http://192.168.31.98:8788`).
    /// When set, Jiyi-Box delegates login/register/session verification to Jiyi so both apps share one account ecosystem.
    pub jiyi_auth_url: Option<String>,
    /// Optional external qBittorrent Web API v2 backend (e.g. `http://qbittorrent:8085`).
    /// When set, NAS offline downloads use qBittorrent (libtorrent: MSE encryption + full uTP + IPv6).
    pub qbit: Option<QbitConfig>,
    /// Whether to trust `X-Forwarded-For` / `X-Real-IP` headers for rate limiting.
    /// Defaults to `false` to prevent clients from spoofing IPs and bypassing passcode rate limits.
    pub trust_proxy_headers: bool,
    /// Expiration time (seconds) for abandoned chunked upload sessions and temporary `.part` files.
    pub upload_ttl_secs: u64,
}

impl ServerConfig {
    pub fn from_env_and_args() -> Result<Self> {
        let mut host = std::env::var("JIYI_BOX_HOST").unwrap_or_else(|_| "0.0.0.0".to_string());
        let mut port: u16 = std::env::var("JIYI_BOX_PORT")
            .ok()
            .and_then(|s| s.parse().ok())
            .unwrap_or(8790);
        let mut data_dir = std::env::var("JIYI_BOX_DATA_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| PathBuf::from("./jiyi_box_nas_data"));
        let mut env_token = std::env::var("JIYI_BOX_TOKEN")
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let mut jiyi_auth_url = std::env::var("JIYI_AUTH_URL")
            .ok()
            .map(|s| normalize_base_url(&s))
            .filter(|s| !s.is_empty());

        let mut qbit_url = std::env::var("QBIT_URL")
            .ok()
            .map(|s| normalize_base_url(&s))
            .filter(|s| !s.is_empty());
        let mut qbit_user = std::env::var("QBIT_USERNAME")
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "admin".to_string());
        let mut qbit_pass = std::env::var("QBIT_PASSWORD").unwrap_or_default();
        let mut qbit_download_path = std::env::var("QBIT_DOWNLOAD_PATH")
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let mut trust_proxy_headers = std::env::var("JIYI_BOX_TRUST_PROXY_HEADERS")
            .ok()
            .map(|s| parse_bool_flag(&s))
            .unwrap_or(false);
        let mut upload_ttl_secs: u64 = std::env::var("JIYI_BOX_UPLOAD_TTL_SECS")
            .ok()
            .and_then(|s| s.trim().parse().ok())
            .unwrap_or(DEFAULT_UPLOAD_TTL_SECS)
            .max(60);

        let args: Vec<String> = std::env::args().collect();
        let mut i = 1;
        while i < args.len() {
            match args[i].as_str() {
                "--host" if i + 1 < args.len() => {
                    host = args[i + 1].clone();
                    i += 2;
                }
                "--port" if i + 1 < args.len() => {
                    port = args[i + 1]
                        .parse()
                        .with_context(|| format!("无效端口号: {}", args[i + 1]))?;
                    i += 2;
                }
                "--data-dir" if i + 1 < args.len() => {
                    data_dir = PathBuf::from(&args[i + 1]);
                    i += 2;
                }
                "--token" if i + 1 < args.len() => {
                    let t = args[i + 1].trim().to_string();
                    if !t.is_empty() {
                        env_token = Some(t);
                    }
                    i += 2;
                }
                "--jiyi-url" if i + 1 < args.len() => {
                    let cleaned = normalize_base_url(&args[i + 1]);
                    if !cleaned.is_empty() {
                        jiyi_auth_url = Some(cleaned);
                    }
                    i += 2;
                }
                "--qbit-url" if i + 1 < args.len() => {
                    let cleaned = normalize_base_url(&args[i + 1]);
                    if !cleaned.is_empty() {
                        qbit_url = Some(cleaned);
                    }
                    i += 2;
                }
                "--qbit-user" if i + 1 < args.len() => {
                    qbit_user = args[i + 1].trim().to_string();
                    i += 2;
                }
                "--qbit-pass" if i + 1 < args.len() => {
                    qbit_pass = args[i + 1].clone();
                    i += 2;
                }
                "--qbit-download-path" if i + 1 < args.len() => {
                    let p = args[i + 1].trim().to_string();
                    if !p.is_empty() {
                        qbit_download_path = Some(p);
                    }
                    i += 2;
                }
                "--trust-proxy" => {
                    trust_proxy_headers = true;
                    i += 1;
                }
                "--upload-ttl-secs" if i + 1 < args.len() => {
                    upload_ttl_secs = args[i + 1]
                        .parse::<u64>()
                        .with_context(|| format!("无效的上传超时时间: {}", args[i + 1]))?
                        .max(60);
                    i += 2;
                }
                _ => {
                    i += 1;
                }
            }
        }

        std::fs::create_dir_all(&data_dir)
            .with_context(|| format!("创建数据目录失败: {}", data_dir.display()))?;
        let data_dir = std::fs::canonicalize(&data_dir).unwrap_or(data_dir);

        let token_file = data_dir.join("access_token.txt");
        let (access_token, token_generated) = if let Some(t) = env_token {
            (t, false)
        } else if token_file.exists() {
            let existing = std::fs::read_to_string(&token_file)
                .context("读取 access_token.txt 失败")?
                .trim()
                .to_string();
            if existing.is_empty() {
                let generated = generate_token();
                std::fs::write(&token_file, format!("{generated}\n"))?;
                (generated, true)
            } else {
                (existing, false)
            }
        } else {
            let generated = generate_token();
            std::fs::write(&token_file, format!("{generated}\n"))?;
            (generated, true)
        };

        let qbit = qbit_url.map(|url| QbitConfig {
            url,
            username: qbit_user,
            password: qbit_pass,
            download_path: qbit_download_path,
        });

        Ok(Self {
            host,
            port,
            data_dir,
            access_token,
            token_generated,
            jiyi_auth_url,
            qbit,
            trust_proxy_headers,
            upload_ttl_secs,
        })
    }

    pub fn downloads_dir(&self) -> PathBuf {
        self.data_dir.join("downloads")
    }

    pub fn uploads_dir(&self) -> PathBuf {
        self.data_dir.join("uploads")
    }

    pub fn private_dir(&self) -> PathBuf {
        self.data_dir.join("private")
    }

    pub fn tmp_uploads_dir(&self) -> PathBuf {
        self.data_dir.join("tmp_uploads")
    }

    pub fn state_dir(&self) -> PathBuf {
        self.data_dir.join("state")
    }

    pub fn db_path(&self) -> PathBuf {
        self.data_dir.join("jiyi_box.sqlite")
    }
}

fn normalize_base_url(raw: &str) -> String {
    let mut s = raw.trim().to_string();
    while s.ends_with('/') {
        s.pop();
    }
    if !s.is_empty() && !s.starts_with("http://") && !s.starts_with("https://") {
        s = format!("http://{s}");
    }
    s
}

fn parse_bool_flag(raw: &str) -> bool {
    matches!(
        raw.trim().to_ascii_lowercase().as_str(),
        "1" | "true" | "yes" | "on"
    )
}

fn generate_token() -> String {
    let mut bytes = [0u8; 20];
    rand::rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}
