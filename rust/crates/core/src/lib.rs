pub mod config;
pub mod engine;
pub mod http;

use std::sync::Arc;

use anyhow::{Context, Result};
use tokio::{net::TcpListener, sync::oneshot, task::JoinHandle};

use crate::{config::EngineConfig, engine::MagnetEngine, http::build_router};

pub struct RunningEngine {
    pub port: u16,
    engine: Arc<MagnetEngine>,
    shutdown_tx: Option<oneshot::Sender<()>>,
    server_task: Option<JoinHandle<()>>,
}

impl RunningEngine {
    pub async fn shutdown(mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(handle) = self.server_task.take() {
            let _ = handle.await;
        }
        self.engine.stop().await;
    }
}

pub async fn start_engine(config: EngineConfig) -> Result<RunningEngine> {
    let engine = Arc::new(
        MagnetEngine::new(config.download_dir, config.persistence_dir)
            .await
            .context("启动磁力核心引擎失败")?,
    );

    let bind_addr = format!("{}:{}", config.bind_host, config.bind_port);
    let listener = TcpListener::bind(&bind_addr)
        .await
        .with_context(|| format!("绑定本地回环端口失败: {bind_addr}"))?;
    let port = listener.local_addr()?.port();

    let router = build_router(engine.clone());
    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();

    let server_task = tokio::spawn(async move {
        let server = axum::serve(listener, router).with_graceful_shutdown(async {
            let _ = shutdown_rx.await;
        });
        if let Err(err) = server.await {
            tracing::error!(error = %err, "HTTP 引擎服务异常退出");
        }
    });

    Ok(RunningEngine {
        port,
        engine,
        shutdown_tx: Some(shutdown_tx),
        server_task: Some(server_task),
    })
}
