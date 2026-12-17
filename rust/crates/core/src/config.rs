use std::path::PathBuf;

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub download_dir: PathBuf,
    pub persistence_dir: PathBuf,
    pub bind_host: String,
    pub bind_port: u16,
}

impl EngineConfig {
    pub fn local(download_dir: PathBuf, persistence_dir: PathBuf) -> Self {
        Self {
            download_dir,
            persistence_dir,
            bind_host: "127.0.0.1".to_string(),
            bind_port: 0,
        }
    }
}
