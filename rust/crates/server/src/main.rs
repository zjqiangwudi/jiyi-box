use std::{net::SocketAddr, time::Duration};

use anyhow::{Context, Result};
use jiyi_box_server::{build_server_runtime, config::ServerConfig};
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| EnvFilter::new("info,librqbit=warn")),
        )
        .init();

    let cfg = ServerConfig::from_env_and_args()?;
    let runtime = build_server_runtime(&cfg).await?;

    let addr = format!("{}:{}", cfg.host, cfg.port);
    let listener = TcpListener::bind(&addr)
        .await
        .with_context(|| format!("监听地址失败: {addr}"))?;

    println!("============================================================");
    println!("  Jiyi-Box NAS 服务端已启动 (v{})", env!("CARGO_PKG_VERSION"));
    println!("  监听地址 : http://{addr}");
    println!("  数据目录 : {}", cfg.data_dir.display());
    println!("  离线下载 : {}", cfg.downloads_dir().display());
    println!("  公共共享 : {}", cfg.uploads_dir().display());
    println!("  私密空间 : {}", cfg.private_dir().display());
    println!(
        "  反代信任 : {}",
        if cfg.trust_proxy_headers {
            "已开启（信任 X-Forwarded-For / X-Real-IP）"
        } else {
            "关闭（按真实 TCP 来源 IP 限流）"
        }
    );
    println!("  上传清理 : 会话超时 {} 秒后自动清理暂存分片", cfg.upload_ttl_secs);
    if let Some(ref qb) = cfg.qbit {
        println!(
            "  下载内核 : qBittorrent 强力内核 ({}) [支持 MSE 加密 + 全功能 uTP]",
            qb.url
        );
        if let Some(ref p) = qb.download_path {
            println!("             映射目录 : qBittorrent({p}) <-> downloads/");
        }
    } else {
        println!("  下载内核 : 内置 Rust 磁力引擎 (librqbit)");
    }
    if let Some(ref jiyi) = cfg.jiyi_auth_url {
        println!("  账号生态 : 已绑定《迹忆》统一账号 ({jiyi})");
        println!("             客户端可直接使用《迹忆》用户名/密码或邀请码登录！");
    } else {
        println!("  账号生态 : 独立令牌模式（可配 JIYI_AUTH_URL 对接《迹忆》账号）");
    }
    if cfg.token_generated {
        println!("  [已生成备用管理令牌，保存在 data_dir/access_token.txt]");
    }
    println!("  备用令牌 : {}", cfg.access_token);
    println!("============================================================");

    // Periodic background sweeper for abandoned upload sessions & stray `.part` files
    let uploads_sweeper = runtime.uploads.clone();
    let upload_ttl_secs = cfg.upload_ttl_secs;
    let sweeper_task = tokio::spawn(async move {
        let mut ticker = tokio::time::interval(Duration::from_secs(1800));
        ticker.tick().await; // skip immediate tick (already swept on boot)
        loop {
            ticker.tick().await;
            uploads_sweeper
                .cleanup_expired_uploads(upload_ttl_secs, 60)
                .await;
        }
    });

    axum::serve(
        listener,
        runtime
            .router
            .into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async {
        let _ = tokio::signal::ctrl_c().await;
        println!("\n正在优雅停止 Jiyi-Box NAS 服务端...");
    })
    .await
    .context("HTTP 服务运行异常")?;

    sweeper_task.abort();
    runtime.backend.stop().await;
    Ok(())
}
