//! Torrents. The real swarm test needs MASTERDL_NET_TESTS=1.
use masterdl_lib::media::torrent;
use masterdl_lib::model::*;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

/// Both net tests use the same swarm and the one shared session: run them one after the other.
static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[test]
fn local_paths() {
    assert_eq!(torrent::local_path("/Users/me/a.torrent"), PathBuf::from("/Users/me/a.torrent"));
    assert_eq!(torrent::local_path("file:///Users/me/my%20file.torrent"), PathBuf::from("/Users/me/my file.torrent"));
    assert_eq!(torrent::local_path("file:///C:/Users/me/a.torrent"), PathBuf::from("C:/Users/me/a.torrent"));
}

/// Sintel (Blender open movie, CC-BY) from the WebTorrent test set; only its smallest file is downloaded.
#[tokio::test(flavor = "multi_thread")]
async fn net_real_torrent_small_file() {
    if std::env::var("MASTERDL_NET_TESTS").ok().as_deref() != Some("1") { eprintln!("skipped (MASTERDL_NET_TESTS=1 to run)"); return; }
    let _serial = SERIAL.lock().await;
    let home = std::env::temp_dir().join(format!("mdl-torrent-{}", uuid::Uuid::new_v4().simple()));
    std::env::set_var("MASTERDL_HOME", &home);
    let folder = home.join("out");
    let url = "https://webtorrent.io/torrents/sintel.torrent";

    // Pick the smallest file.
    let bytes = reqwest::get(url).await.unwrap().bytes().await.unwrap();
    let meta = librqbit_core::torrent_metainfo::torrent_from_bytes(&bytes).unwrap();
    let info = meta.info.data.clone().validate().unwrap();
    let files: Vec<(usize, u64, String)> = info.iter_file_details().enumerate().map(|(i, f)| (i, f.len, f.filename.to_string())).collect();
    let (idx, size, name) = files.iter().min_by_key(|f| f.1).cloned().unwrap();
    eprintln!("files: {files:?}\npicked #{idx} {name} ({size} bytes)");

    let seen = Arc::new(parking_lot::Mutex::new(Vec::<Progress>::new()));
    let s2 = seen.clone();
    let req = AddRequest { urls: vec![url.into()], torrent_files: Some(vec![idx]), ..Default::default() };
    let ctx = TaskCtx {
        job: Job { url: url.into(), kind: JobKind::Torrent, folder: folder.to_string_lossy().into(), request: req, ..Default::default() },
        cancel: Arc::new(AtomicBool::new(false)),
        pause: Arc::new(AtomicBool::new(false)),
        report: Arc::new(move |p| s2.lock().push(p)),
        settings: Settings::default(),
        speed_limit: Arc::new(parking_lot::Mutex::new(0)),
    };
    let cancel = ctx.cancel.clone();
    let h = tokio::spawn(torrent::run(ctx));
    let r = match tokio::time::timeout(std::time::Duration::from_secs(240), h).await {
        Ok(r) => r.unwrap(),
        Err(_) => {
            cancel.store(true, std::sync::atomic::Ordering::Relaxed);
            let last = seen.lock().last().cloned();
            panic!("torrent did not finish in 4 min; last progress: {:?}", last.map(|p| (p.phase, p.downloaded, p.total, p.torrent.map(|t| t.peers))));
        }
    };
    let paths = r.expect("torrent run");
    eprintln!("paths: {paths:?}");
    assert_eq!(paths.len(), 1);
    assert!(paths[0].ends_with(&name), "{}", paths[0]);
    assert!(paths[0].contains("Sintel"), "multi-file torrent goes into its own folder");
    assert_eq!(std::fs::metadata(&paths[0]).unwrap().len(), size);
    let last = seen.lock().last().cloned().unwrap();
    let t = last.torrent.unwrap();
    assert_eq!(t.files.len(), files.len());
    assert_eq!(t.files.iter().filter(|f| f.selected).count(), 1);
    let _ = std::fs::remove_dir_all(&home);
}

/// Same swarm through a magnet link (metadata comes from peers / DHT), one small file.
#[tokio::test(flavor = "multi_thread")]
async fn net_real_magnet_small_file() {
    if std::env::var("MASTERDL_NET_TESTS").ok().as_deref() != Some("1") { return; }
    let _serial = SERIAL.lock().await;
    let home = std::env::temp_dir().join(format!("mdl-magnet-{}", uuid::Uuid::new_v4().simple()));
    std::env::set_var("MASTERDL_HOME", &home);
    let folder = home.join("out");
    let magnet = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Sintel&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337&tr=udp%3A%2F%2Fexplodie.org%3A6969&tr=udp%3A%2F%2Ftracker.leechers-paradise.org%3A6969";
    let seen = Arc::new(parking_lot::Mutex::new(Vec::<Progress>::new()));
    let s2 = seen.clone();
    let req = AddRequest { urls: vec![magnet.into()], torrent_files: Some(vec![10]), ..Default::default() };
    let ctx = TaskCtx {
        job: Job { url: magnet.into(), kind: JobKind::Torrent, folder: folder.to_string_lossy().into(), request: req, ..Default::default() },
        cancel: Arc::new(AtomicBool::new(false)),
        pause: Arc::new(AtomicBool::new(false)),
        report: Arc::new(move |p| s2.lock().push(p)),
        settings: Settings::default(),
        speed_limit: Arc::new(parking_lot::Mutex::new(0)),
    };
    let cancel = ctx.cancel.clone();
    let h = tokio::spawn(torrent::run(ctx));
    let r = match tokio::time::timeout(std::time::Duration::from_secs(240), h).await {
        Ok(r) => r.unwrap(),
        Err(_) => {
            cancel.store(true, std::sync::atomic::Ordering::Relaxed);
            let last = seen.lock().last().cloned();
            panic!("magnet did not finish in 4 min; last progress: {:?}", last.map(|p| (p.phase, p.downloaded, p.total)));
        }
    };
    let paths = r.expect("magnet run");
    eprintln!("paths: {paths:?}");
    assert_eq!(paths.len(), 1);
    assert!(paths[0].ends_with("poster.jpg"));
    assert_eq!(std::fs::metadata(&paths[0]).unwrap().len(), 46115);
    let _ = std::fs::remove_dir_all(&home);
}
