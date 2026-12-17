use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use jiyi_box_core::{engine::MagnetEngine, http::build_router};
use librqbit::{CreateTorrentOptions, ListenerMode, ListenerOptions, Session, SessionOptions};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
};

#[tokio::test]
async fn e2e_inspect_selective_download_and_lifecycle() {
    let base = std::env::temp_dir().join(format!(
        "jiyi_box_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let seed_root = base.join("seed_src");
    let seed_bundle = seed_root.join("demo_pack");
    let dl_dir = base.join("downloads");
    let custom_dir = base.join("custom_out");
    let state_dir = base.join("state");

    tokio::fs::create_dir_all(&seed_bundle).await.unwrap();
    let expected_text = b"Hello Jiyi-Box! Magnet parse + local download verified.\n";
    let second_payload = vec![0xABu8; 64 * 1024];
    tokio::fs::write(seed_bundle.join("readme.txt"), expected_text)
        .await
        .unwrap();
    tokio::fs::write(seed_bundle.join("blob.bin"), &second_payload)
        .await
        .unwrap();

    // 1. Spin up a local loopback seeder session
    let seeder_opts = SessionOptions {
        dht: None,
        disable_trackers: true,
        disable_local_service_discovery: true,
        ipv4_only: true,
        listen: Some(ListenerOptions {
            mode: ListenerMode::TcpOnly,
            listen_addr: SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
            ipv4_only: true,
            ..Default::default()
        }),
        ..Default::default()
    };
    let seeder = Session::new_with_opts(seed_root.clone(), seeder_opts)
        .await
        .unwrap();
    let seeder_addr = seeder.listen_addr().expect("seeder listen addr");

    let (created, _seed_handle) = seeder
        .create_and_serve_torrent(
            &seed_bundle,
            CreateTorrentOptions {
                name: Some("demo_pack"),
                piece_length: Some(16384),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let info_hash = created.info_hash().as_string();

    let magnet = format!("magnet:?xt=urn:btih:{info_hash}&dn=demo_pack");

    // 2. Start our MagnetEngine and inspect the magnet link
    let engine = Arc::new(
        MagnetEngine::new(dl_dir.clone(), state_dir.clone())
            .await
            .unwrap(),
    );

    let inspected = engine
        .inspect_magnet_with_peers(&magnet, Some(vec![seeder_addr]))
        .await
        .unwrap();
    assert_eq!(inspected.info_hash, info_hash);
    assert_eq!(inspected.name, "demo_pack");
    assert_eq!(inspected.files.len(), 2);

    let readme_file = inspected
        .files
        .iter()
        .find(|f| f.name == "readme.txt")
        .expect("readme.txt should be in inspected files");

    // 3. Selectively download ONLY readme.txt to custom_dir
    let created_task = engine
        .add_torrent_with_peers(
            &magnet,
            Some(vec![readme_file.id]),
            Some(custom_dir.to_string_lossy().into_owned()),
            Some(vec![seeder_addr]),
        )
        .await
        .unwrap();

    // Poll until finished (up to 15s)
    let mut finished = false;
    for _ in 0..60 {
        let detail = engine.get_torrent_detail(created_task.id).unwrap();
        if detail.summary.finished {
            finished = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    assert!(finished, "selective download should finish quickly over localhost");

    // Verify exact downloaded content on disk
    let saved_readme = custom_dir.join("readme.txt");
    let saved_readme_nested = custom_dir.join("demo_pack").join("readme.txt");
    let actual_path = if saved_readme.exists() {
        saved_readme
    } else {
        saved_readme_nested
    };
    let actual_bytes = tokio::fs::read(&actual_path).await.unwrap();
    assert_eq!(actual_bytes, expected_text);

    // 3.5 Verify HTTP Range streaming endpoint returns 206 Partial Content with exact bytes
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let http_port = listener.local_addr().unwrap().port();
    let router = build_router(engine.clone());
    let server = tokio::spawn(async move {
        let _ = axum::serve(listener, router).await;
    });

    let mut conn = TcpStream::connect(("127.0.0.1", http_port)).await.unwrap();
    let req = format!(
        "GET /api/v1/torrents/{}/files/{}/stream HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=6-14\r\nConnection: close\r\n\r\n",
        created_task.id, readme_file.id
    );
    conn.write_all(req.as_bytes()).await.unwrap();
    let mut raw_resp = Vec::new();
    conn.read_to_end(&mut raw_resp).await.unwrap();
    let resp_str = String::from_utf8_lossy(&raw_resp);
    assert!(
        resp_str.starts_with("HTTP/1.1 206 Partial Content"),
        "expected 206 Partial Content, got: {resp_str}"
    );
    let body_part = resp_str.split("\r\n\r\n").nth(1).unwrap_or("");
    assert_eq!(body_part.as_bytes(), &expected_text[6..15]);
    server.abort();

    // 4. Pause, resume, and delete (with files)
    engine.pause_torrent(created_task.id).await.unwrap();
    engine.resume_torrent(created_task.id).await.unwrap();
    engine.delete_torrent(created_task.id, true).await.unwrap();
    assert!(engine.list_torrents().is_empty());

    engine.stop().await;
    seeder.stop().await;
    let _ = tokio::fs::remove_dir_all(&base).await;
}
