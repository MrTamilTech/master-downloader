//! Manager + local REST API, end to end over HTTP (MASTERDL_HOME = temp dir, MASTERDL_PORT = free port).
#[path = "engine_support.rs"]
mod support;

use masterdl_lib::engine::{http, manager, manager::classify_kind};
use masterdl_lib::model::*;
use once_cell::sync::Lazy;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::time::Duration;
use support::*;

struct Env {
    home: PathBuf,
    dl: PathBuf,
    port: u16,
    token: String,
    srv: TestServer,
}

static RT: Lazy<tokio::runtime::Runtime> =
    Lazy::new(|| tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap());

static ENV: Lazy<Env> = Lazy::new(|| {
    let home = temp_dir("api-home");
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    std::env::set_var("MASTERDL_HOME", &home);
    std::env::set_var("MASTERDL_PORT", port.to_string());
    let dl = home.join("dl");
    RT.block_on(async {
        let srv = start().await;
        let m = manager();
        let mut s = m.settings();
        s.download_folder = dl.to_string_lossy().to_string();
        s.auto_folders = true;
        s.max_active = 8;
        m.set_settings(s);
        // wait for the API
        let mut token = String::new();
        for _ in 0..100 {
            if let Ok(d) = std::fs::read(home.join("api.json")) {
                let v: Value = serde_json::from_slice(&d).unwrap();
                token = v["token"].as_str().unwrap_or("").to_string();
                if v["port"].as_u64() == Some(port as u64) && !token.is_empty() {
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(token.len() >= 32, "api.json not written");
        Env { home: home.clone(), dl, port, token, srv }
    })
});

fn env() -> &'static Env {
    &ENV
}

const EXT: &str = "chrome-extension://abcdefghijklmnop";

async fn call(method: &str, path: &str, body: Option<Value>, token: bool, origin: Option<&str>) -> (u16, Value, reqwest::header::HeaderMap) {
    let e = env();
    let c = http::client(None).unwrap();
    let url = format!("http://127.0.0.1:{}{}", e.port, path);
    let mut rb = c.request(method.parse().unwrap(), &url);
    if token {
        rb = rb.header("X-MasterDL-Token", &e.token);
    }
    if let Some(o) = origin {
        rb = rb.header("Origin", o);
    }
    if let Some(b) = body {
        rb = rb.header("Content-Type", "application/json").body(b.to_string());
    }
    let r = rb.send().await.unwrap();
    let status = r.status().as_u16();
    let headers = r.headers().clone();
    let text = r.text().await.unwrap();
    (status, serde_json::from_str(&text).unwrap_or(Value::Null), headers)
}

#[test]
fn api_auth_and_cors() {
    let _ = env();
    RT.block_on(async {
        let (s, v, _) = call("GET", "/health", None, false, None).await;
        assert_eq!(s, 200);
        assert_eq!(v["ok"], json!(true));
        assert_eq!(v["version"], json!(VERSION));

        let (s, _, _) = call("GET", "/jobs", None, false, None).await;
        assert_eq!(s, 401, "no token, no origin");
        let (s, v, _) = call("GET", "/jobs", None, true, None).await;
        assert_eq!(s, 200);
        assert!(v["jobs"].is_array());

        let (s, _, h) = call("GET", "/jobs", None, false, Some(EXT)).await;
        assert_eq!(s, 200, "extension origin needs no token");
        assert_eq!(h.get("access-control-allow-origin").unwrap(), EXT);

        let (s, _, h) = call("GET", "/jobs", None, true, Some("https://evil.example")).await;
        assert_eq!(s, 403);
        assert!(h.get("access-control-allow-origin").is_none());

        let (s, _, h) = call("OPTIONS", "/add", None, false, Some(EXT)).await;
        assert_eq!(s, 204);
        assert!(h.get("access-control-allow-headers").unwrap().to_str().unwrap().contains("X-MasterDL-Token"));
        assert_eq!(h.get("access-control-allow-private-network").unwrap(), "true");

        let (s, v, _) = call("GET", "/sites", None, false, Some(EXT)).await;
        assert_eq!(s, 200);
        assert!(v["media_hosts"].as_array().unwrap().iter().any(|h| h == "youtube.com"));

        let (s, v, _) = call("GET", "/networks", None, true, None).await;
        assert_eq!(s, 200);
        assert!(v["networks"].is_array());

        let (s, _, _) = call("GET", "/nope", None, true, None).await;
        assert_eq!(s, 404);
    });
}

#[test]
fn api_add_wait_list_delete() {
    let e = env();
    RT.block_on(async {
        let size = 3 * 1024 * 1024 + 5;
        let url = e.srv.url(&format!("/file/{size}/bundle.zip"));
        let (s, v, _) = call("POST", "/add", Some(json!({ "url": url, "kind": "auto", "source": "browser" })), false, Some(EXT)).await;
        assert_eq!(s, 200, "{v}");
        assert_eq!(v["count"], json!(1));
        let id = v["job"]["id"].as_str().unwrap().to_string();
        assert_eq!(v["job"]["kind"], json!("file"));

        let (s, v, _) = call("GET", &format!("/jobs/{id}/wait?timeout=30"), None, true, None).await;
        assert_eq!(s, 200);
        assert_eq!(v["timed_out"], json!(false));
        let j = &v["job"];
        assert_eq!(j["status"], json!("completed"), "{j}");
        assert_eq!(j["progress"], json!(1.0));
        let out = PathBuf::from(j["outputPath"].as_str().unwrap());
        assert_eq!(out, e.dl.join("Archives").join("bundle.zip"));
        assert!(std::fs::read(&out).unwrap() == content(size));
        assert!(j.get("request").is_none(), "request (cookies) never leaves the app");

        // duplicate => 409 with the existing job
        let (s, v, _) = call("POST", "/add", Some(json!({ "url": url })), false, Some(EXT)).await;
        assert_eq!(s, 409);
        assert_eq!(v["job"]["id"], json!(id));

        // list + short id
        let (_, v, _) = call("GET", "/jobs?limit=50", None, true, None).await;
        assert!(v["jobs"].as_array().unwrap().iter().any(|j| j["id"] == json!(id)));
        let (s, v, _) = call("GET", &format!("/jobs/{}", &id[..6].to_lowercase()), None, true, None).await;
        assert_eq!(s, 200);
        assert_eq!(v["job"]["id"], json!(id));

        // saved to jobs.json (debounced ~1 s)
        tokio::time::sleep(Duration::from_millis(1500)).await;
        let saved = std::fs::read_to_string(e.home.join("jobs.json")).unwrap();
        assert!(saved.contains(&id));

        let (s, _, _) = call("DELETE", &format!("/jobs/{id}"), None, true, None).await;
        assert_eq!(s, 200);
        assert!(manager().job(&id).is_none());
        assert!(out.exists(), "files stay without delete_files");

        let (s, v, _) = call("POST", "/add", Some(json!({})), true, None).await;
        assert_eq!(s, 400);
        assert_eq!(v["error"], json!("url required"));
    });
}

#[test]
fn local_torrent_with_brackets_is_one_job() {
    let e = env();
    RT.block_on(async {
        let p = e.home.join("Name [01-12].torrent").to_string_lossy().to_string();
        let jobs = manager().add(AddRequest { urls: vec![p.clone()], start: Some(false), ..Default::default() }).await.unwrap();
        assert_eq!(jobs.iter().map(|j| j.url.as_str()).collect::<Vec<_>>(), [p.as_str()]);
        manager().remove(&jobs[0].id, false);
    });
}

#[test]
fn open_passes_everything_the_browser_sent() {
    let _ = env();
    RT.block_on(async {
        let mut rx = manager().subscribe();
        let url = "https://example.com/open-test";
        let body = json!({ "url": url, "action": "clip", "start_at": 83.5, "title": "T", "referrer": "https://example.com/", "cookies": "sid=secret" });
        let (s, v, _) = call("POST", "/open", Some(body), false, Some(EXT)).await;
        assert_eq!(s, 200);
        assert!(!v.to_string().contains("secret"));
        let r = loop {
            match tokio::time::timeout(Duration::from_secs(5), rx.recv()).await.expect("event") {
                Ok(Event::Open { request }) if request.url == url => break request,
                _ => {}
            }
        };
        assert_eq!((r.action.as_str(), r.start_at, r.title.as_deref()), ("clip", Some(83.5), Some("T")));
        assert_eq!((r.referrer.as_deref(), r.cookies.as_deref()), (Some("https://example.com/"), Some("sid=secret")));
        assert!(!format!("{r:?}").contains("secret"), "cookies must not be printable");
    });
}

#[test]
fn networks_in_the_shape_the_extension_reads() {
    use masterdl_lib::engine::api::encode_job;
    let share = NetworkShare { bytes: 10, speed: 5.0, streams: 2 };
    let mut j = Job { status: JobStatus::Active, per_network: vec![("Wi-Fi".into(), 10)], networks: [("Wi-Fi".to_string(), share)].into(), ..Default::default() };
    assert_eq!(encode_job(&j)["networks"], json!({ "Wi-Fi": { "bytes": 10, "speed": 5.0, "streams": 2 } }));
    j.status = JobStatus::Paused;
    assert_eq!(encode_job(&j)["networks"], json!({ "Wi-Fi": { "bytes": 10, "speed": 0.0, "streams": 0 } }));
    j.networks.clear(); // saved by an older version
    assert_eq!(encode_job(&j)["networks"]["Wi-Fi"]["bytes"], json!(10));
    assert_eq!(encode_job(&Job::default())["networks"], json!({}));
}

#[test]
fn api_pause_resume() {
    let e = env();
    RT.block_on(async {
        let size: u64 = 8 * 1024 * 1024;
        let url = e.srv.url(&format!("/file/{size}/slow.bin?slow=60"));
        let (s, v, _) = call("POST", "/add", Some(json!({ "url": url, "kind": "file" })), true, None).await;
        assert_eq!(s, 200, "{v}");
        let id = v["job"]["id"].as_str().unwrap().to_string();
        // wait until bytes flow
        for _ in 0..100 {
            if manager().job(&id).map(|j| j.downloaded > 0).unwrap_or(false) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let (s, v, _) = call("POST", &format!("/jobs/{id}/pause"), None, true, None).await;
        assert_eq!(s, 200);
        assert_eq!(v["job"]["status"], json!("paused"));
        tokio::time::sleep(Duration::from_millis(400)).await;
        let j = manager().job(&id).unwrap();
        assert_eq!(j.status, JobStatus::Paused);
        assert!(j.downloaded > 0 && j.downloaded < size, "partial: {}", j.downloaded);
        let (s, v, _) = call("POST", &format!("/jobs/{id}/resume"), None, true, None).await;
        assert_eq!(s, 200);
        assert_ne!(v["job"]["status"], json!("paused"));
        let (_, v, _) = call("GET", &format!("/jobs/{id}/wait?timeout=60"), None, true, None).await;
        assert_eq!(v["job"]["status"], json!("completed"), "{v}");
        let out = v["job"]["outputPath"].as_str().unwrap();
        assert!(std::fs::read(out).unwrap() == content(size));
        manager().remove(&id, false);
    });
}

#[test]
fn batch_add_and_clear() {
    let e = env();
    RT.block_on(async {
        let m = manager();
        let url = e.srv.url("/file/1000/part[1-3].bin");
        let jobs = m.add(AddRequest { urls: vec![url], start: Some(false), ..Default::default() }).await.unwrap();
        assert_eq!(jobs.len(), 3);
        assert!(jobs.iter().all(|j| j.status == JobStatus::Paused && j.kind == JobKind::File));
        assert!(jobs.iter().any(|j| j.url.ends_with("part2.bin")));
        for j in &jobs {
            m.remove(&j.id, false);
        }
        assert!(jobs.iter().all(|j| m.job(&j.id).is_none()));

        // clear_finished + restore
        let j = m.add(AddRequest { urls: vec![e.srv.url("/missing")], kind: Some(JobKind::File), ..Default::default() }).await.unwrap();
        let id = j[0].id.clone();
        for _ in 0..100 {
            if m.job(&id).map(|j| j.status == JobStatus::Failed).unwrap_or(false) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert_eq!(m.job(&id).unwrap().status, JobStatus::Failed);
        assert!(m.job(&id).unwrap().error.unwrap().contains("404"));
        let gone = m.clear_finished(false, true);
        assert!(gone.iter().any(|j| j.id == id));
        assert!(m.job(&id).is_none());
        m.restore(gone);
        assert!(m.job(&id).is_some());
        m.remove(&id, false);
    });
}

#[test]
fn classification() {
    let e = env();
    RT.block_on(async {
        let r = AddRequest::default();
        assert_eq!(classify_kind("magnet:?xt=urn:btih:abc", &r, true).await, JobKind::Torrent);
        assert_eq!(classify_kind("https://x.org/a.torrent", &r, true).await, JobKind::Torrent);
        assert_eq!(classify_kind("https://www.youtube.com/watch?v=x", &r, true).await, JobKind::Video);
        assert_eq!(classify_kind("https://youtu.be/x", &r, true).await, JobKind::Video);
        let a = AddRequest { audio_format: Some("mp3".into()), ..Default::default() };
        assert_eq!(classify_kind("https://www.youtube.com/watch?v=x", &a, true).await, JobKind::Audio);
        assert_eq!(classify_kind("https://example.com/a.zip", &r, true).await, JobKind::File);
        // no extension: asks the server (binary => file)
        assert_eq!(classify_kind(&e.srv.url("/file/100"), &r, true).await, JobKind::File);
        // HTML page that yt-dlp can't read => file
        assert_eq!(classify_kind(&e.srv.url("/page"), &r, true).await, JobKind::File);

        let m = manager();
        let i = m.probe(&e.srv.url("/cd")).await.unwrap();
        assert_eq!(i.kind, Some(JobKind::File));
        assert_eq!(i.filename.as_deref(), Some("report- final.pdf"));
        assert_eq!(i.filesize, Some(1000));
        let i = m.probe("magnet:?xt=urn:btih:abc&dn=Linux").await.unwrap();
        assert_eq!(i.kind, Some(JobKind::Torrent));
        assert_eq!(i.title.as_deref(), Some("Linux"));
    });
}
