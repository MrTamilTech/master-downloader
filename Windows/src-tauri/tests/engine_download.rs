//! File downloader + helpers (no manager).
#[path = "engine_support.rs"]
mod support;

use masterdl_lib::engine::{classify, http, names};
use masterdl_lib::model::*;
use parking_lot::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use support::*;

struct Run {
    ctx: TaskCtx,
    reports: Arc<Mutex<Vec<Progress>>>,
}

fn ctx_for(url: &str, folder: &std::path::Path, connections: u32, output_paths: Vec<String>) -> Run {
    let reports = Arc::new(Mutex::new(vec![]));
    let r2 = reports.clone();
    let mut settings = Settings::default();
    settings.download_folder = folder.to_string_lossy().to_string();
    settings.auto_folders = false;
    settings.connections = connections;
    let job = Job {
        url: url.into(),
        folder: folder.to_string_lossy().to_string(),
        output_paths,
        request: AddRequest { urls: vec![url.into()], ..Default::default() },
        ..Default::default()
    };
    Run {
        ctx: TaskCtx {
            job,
            cancel: Arc::new(AtomicBool::new(false)),
            pause: Arc::new(AtomicBool::new(false)),
            report: Arc::new(move |p| r2.lock().push(p)),
            settings,
            speed_limit: Arc::new(Mutex::new(0)),
        },
        reports,
    }
}

fn reported_path(r: &Run) -> Vec<String> {
    r.reports.lock().iter().rev().find_map(|p| p.output_paths.clone()).unwrap_or_default()
}

#[tokio::test]
async fn segmented_download_gets_exact_bytes() {
    let srv = start().await;
    let dir = temp_dir("seg");
    let size = 5 * 1024 * 1024 + 123;
    let r = ctx_for(&srv.url(&format!("/file/{size}")), &dir, 6, vec![]);
    let out = http::download(r.ctx.clone()).await.expect("download");
    assert_eq!(out.len(), 1);
    assert!(out[0].ends_with(&format!("{size}")), "name from URL: {}", out[0]);
    let data = std::fs::read(&out[0]).unwrap();
    assert_eq!(data.len() as u64, size);
    assert!(data == content(size), "bytes differ");
    // several connections were used
    let ranges = srv.ranges_for(&format!("/file/{size}"));
    assert!(ranges.len() >= 4, "only {} requests", ranges.len());
    // no leftovers
    assert!(!std::path::Path::new(&format!("{}{}", out[0], names::PART_EXT)).exists());
    assert!(!std::path::Path::new(&format!("{}{}", out[0], names::STATE_EXT)).exists());
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn pause_then_resume_continues() {
    let srv = start().await;
    let dir = temp_dir("pause");
    let size: u64 = 8 * 1024 * 1024;
    let url = srv.url(&format!("/file/{size}?slow=60"));
    let r = ctx_for(&url, &dir, 4, vec![]);
    let pause = r.ctx.pause.clone();
    let task = tokio::spawn(http::download(r.ctx.clone()));
    tokio::time::sleep(Duration::from_millis(700)).await;
    pause.store(true, Ordering::Relaxed);
    let res = task.await.unwrap();
    assert_eq!(res, Err("Paused".to_string()));
    let paths = reported_path(&r);
    assert_eq!(paths.len(), 1);
    let part = format!("{}{}", paths[0], names::PART_EXT);
    assert!(std::path::Path::new(&part).exists(), "partial file kept");
    assert!(std::path::Path::new(&format!("{}{}", paths[0], names::STATE_EXT)).exists(), "state kept");
    let served_first = srv.log.served.load(Ordering::SeqCst);
    assert!(served_first > 0 && served_first < size, "first run served {served_first}");

    // second run (as after an app restart: only the job's output path is known)
    srv.clear();
    let url_fast = url.clone();
    let r2 = ctx_for(&url_fast, &dir, 4, paths.clone());
    let out = http::download(r2.ctx.clone()).await.expect("resume");
    assert_eq!(out, paths, "same file name, no (2)");
    let data = std::fs::read(&out[0]).unwrap();
    assert!(data == content(size), "bytes differ after resume");
    // every data request of the second run started after byte 0 for at least the first segment
    let ranges = srv.ranges_for(&format!("/file/{size}"));
    let restarted = ranges.iter().flatten().any(|r| r.starts_with("bytes=0-") && r != "bytes=0-0");
    assert!(!restarted, "resume restarted from 0: {ranges:?}");
    let served_second = srv.log.served.load(Ordering::SeqCst);
    assert!(served_second < size - served_first / 2, "second run served {served_second} of {size}");
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn no_range_server_falls_back_to_single_stream() {
    let srv = start().await;
    let dir = temp_dir("norange");
    let size = 2 * 1024 * 1024 + 7;
    let r = ctx_for(&srv.url(&format!("/norange/{size}")), &dir, 8, vec![]);
    let out = http::download(r.ctx.clone()).await.expect("download");
    let data = std::fs::read(&out[0]).unwrap();
    assert!(data == content(size));
    // the probe response itself was streamed: one request only
    assert_eq!(srv.ranges_for(&format!("/norange/{size}")).len(), 1);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn filename_from_content_disposition_and_no_overwrite() {
    let srv = start().await;
    let dir = temp_dir("names");
    let r = ctx_for(&srv.url("/cd"), &dir, 4, vec![]);
    let a = http::download(r.ctx.clone()).await.unwrap();
    assert!(a[0].ends_with("report- final.pdf"), "{}", a[0]);
    let r = ctx_for(&srv.url("/cd"), &dir, 4, vec![]);
    let b = http::download(r.ctx.clone()).await.unwrap();
    assert!(b[0].ends_with("report- final (2).pdf"), "{}", b[0]);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn http_errors_fail_with_message() {
    let srv = start().await;
    let dir = temp_dir("err");
    let r = ctx_for(&srv.url("/missing"), &dir, 4, vec![]);
    let e = http::download(r.ctx.clone()).await.unwrap_err();
    assert!(e.contains("404"), "{e}");
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn speed_limit_is_honoured() {
    let srv = start().await;
    let dir = temp_dir("limit");
    let size: u64 = 1024 * 1024;
    let r = ctx_for(&srv.url(&format!("/file/{size}")), &dir, 4, vec![]);
    *r.ctx.speed_limit.lock() = 512 * 1024; // 512 KB/s => ~2 s
    let t = std::time::Instant::now();
    http::download(r.ctx.clone()).await.unwrap();
    let secs = t.elapsed().as_secs_f64();
    assert!(secs > 1.4, "too fast for the limit: {secs:.2}s");
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn cancel_deletes_partial_file() {
    let srv = start().await;
    let dir = temp_dir("cancel");
    let size: u64 = 8 * 1024 * 1024;
    let r = ctx_for(&srv.url(&format!("/file/{size}?slow=60")), &dir, 4, vec![]);
    let cancel = r.ctx.cancel.clone();
    let task = tokio::spawn(http::download(r.ctx.clone()));
    tokio::time::sleep(Duration::from_millis(500)).await;
    cancel.store(true, Ordering::Relaxed);
    assert!(task.await.unwrap().is_err());
    let p = reported_path(&r);
    assert!(!std::path::Path::new(&format!("{}{}", p[0], names::PART_EXT)).exists());
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn names_rules() {
    assert_eq!(names::sanitize("a/b\\c:d*e?f\"g<h>i|j.txt"), "a-b-c-d-e-f-g-h-i-j.txt");
    assert_eq!(names::sanitize("  ..  "), "download");
    assert_eq!(names::sanitize("CON.txt"), "_CON.txt");
    assert_eq!(names::sanitize("name. "), "name");
    assert_eq!(names::from_content_disposition(Some("attachment; filename=\"a b.zip\"")).as_deref(), Some("a b.zip"));
    assert_eq!(
        names::from_content_disposition(Some("attachment; filename=\"fallback.zip\"; filename*=UTF-8''%E0%AE%A4%20x.zip")).as_deref(),
        Some("த x.zip")
    );
    assert_eq!(names::from_content_disposition(Some("inline")), None);
    assert_eq!(names::from_url("https://x.com/dl/My%20File.iso?token=1").as_deref(), Some("My File.iso"));
    assert_eq!(names::from_url("https://x.com/"), None);
    let d = temp_dir("uniq");
    std::fs::write(d.join("a.zip"), b"x").unwrap();
    std::fs::write(d.join("a (2).zip.mdlpart"), b"x").unwrap();
    assert_eq!(names::unique(&d, "a.zip"), "a (3).zip");
    assert_eq!(names::unique(&d, "b.zip"), "b.zip");
    std::fs::write(d.join("noext"), b"x").unwrap();
    assert_eq!(names::unique(&d, "noext"), "noext (2)");
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn batch_patterns() {
    let v = classify::expand_pattern("https://h/part[01-03].zip");
    assert_eq!(v, vec!["https://h/part01.zip", "https://h/part02.zip", "https://h/part03.zip"]);
    let v = classify::expand_pattern("https://h/img[a-c].png");
    assert_eq!(v, vec!["https://h/imga.png", "https://h/imgb.png", "https://h/imgc.png"]);
    let v = classify::expand_pattern("https://h/[1-2]/f[8-10].bin");
    assert_eq!(v, vec!["https://h/1/f8.bin", "https://h/1/f9.bin", "https://h/1/f10.bin", "https://h/2/f8.bin", "https://h/2/f9.bin", "https://h/2/f10.bin"]);
    assert_eq!(classify::expand_pattern("https://h/a[x].zip"), vec!["https://h/a[x].zip"]);
    assert_eq!(classify::expand_pattern("https://h/a[5-1].zip"), vec!["https://h/a[5-1].zip"]);
    assert_eq!(classify::expand_pattern("plain"), vec!["plain"]);
}

#[test]
fn brackets_in_local_paths_are_names() {
    for p in ["C:\\Users\\me\\Name [01-12].torrent", "\\\\nas\\x\\a [1-3].torrent", "/Users/me/a [1-3].torrent", "file:///C:/a[1-3].torrent"] {
        assert!(classify::is_local_path(p), "{p}");
    }
    for u in ["https://h/part[01-03].torrent", "magnet:?xt=urn:btih:abc", "h.com/a[1-2].zip"] {
        assert!(!classify::is_local_path(u), "{u}");
    }
}

#[test]
fn classification_helpers() {
    assert!(classify::is_torrent("magnet:?xt=urn:btih:abc&dn=Ubuntu"));
    assert!(classify::is_torrent("https://x.org/ubuntu.iso.torrent?x=1"));
    assert!(classify::is_torrent("C:\\Users\\me\\a.torrent"));
    assert!(!classify::is_torrent("https://x.org/ubuntu.iso"));
    assert!(classify::looks_like_media_page("https://www.youtube.com/watch?v=1"));
    assert!(classify::looks_like_media_page("https://m.youtube.com/watch?v=1"));
    assert!(classify::looks_like_media_page("https://cdn.x.com/a/master.m3u8"));
    assert!(!classify::looks_like_media_page("https://example.com/a.zip"));
    assert!(classify::is_local_host("http://127.0.0.1:9/a"));
    assert!(classify::is_local_host("http://localhost/a"));
    assert!(!classify::is_local_host("https://example.com/a"));
    assert_eq!(classify::category("a.ZIP", JobKind::File), "Archives");
    assert_eq!(classify::category("setup.exe", JobKind::File), "Software");
    assert_eq!(classify::category("x.unknown", JobKind::File), "Other");
    assert_eq!(classify::category("x", JobKind::Video), "Videos");
    assert_eq!(classify::category("x", JobKind::Audio), "Music");
    assert_eq!(classify::category("x", JobKind::Torrent), "Torrents");
    assert_eq!(classify::magnet_name("magnet:?xt=urn:btih:abc&dn=Ubuntu+24.04").as_deref(), Some("Ubuntu 24.04"));
    let mut s = Settings::default();
    s.download_folder = "/dl".into();
    assert_eq!(classify::folder_for(&s, "a.pdf", JobKind::File), std::path::PathBuf::from("/dl/Documents"));
    s.auto_folders = false;
    assert_eq!(classify::folder_for(&s, "a.pdf", JobKind::File), std::path::PathBuf::from("/dl"));
}

#[test]
fn segments_split() {
    let s = http::split(10 * 1024 * 1024, 4);
    assert_eq!(s.len(), 4);
    assert_eq!(s[0].start, 0);
    assert_eq!(s[3].end, 10 * 1024 * 1024 - 1);
    for w in s.windows(2) {
        assert_eq!(w[0].end + 1, w[1].start);
    }
    assert_eq!(http::split(1000, 8).len(), 1);
}

#[test]
fn network_kinds() {
    use masterdl_lib::engine::net;
    assert_eq!(net::kind_of("Wi-Fi"), "wifi");
    assert_eq!(net::kind_of("WLAN 2"), "wifi");
    assert_eq!(net::kind_of("Ethernet 3"), "ethernet");
    // listing never includes loopback
    let list = net::list(&Settings::default());
    assert!(list.iter().all(|n| !n.addresses.iter().any(|a| a.starts_with("127."))));
}
