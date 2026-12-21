//! Shared helpers for engine tests: a tiny HTTP/1.1 test server with Range support.
//! (Also compiled as its own empty test binary.)
#![allow(dead_code)]
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

pub fn byte_at(i: u64) -> u8 {
    ((i * 31 + i / 7) % 251) as u8
}

pub fn content(n: u64) -> Vec<u8> {
    (0..n).map(byte_at).collect()
}

#[derive(Default)]
pub struct Log {
    /// (path, Range header) of every request
    pub requests: Mutex<Vec<(String, Option<String>)>>,
    pub served: AtomicU64,
}

pub struct TestServer {
    pub port: u16,
    pub log: Arc<Log>,
}

impl TestServer {
    pub fn url(&self, path: &str) -> String {
        format!("http://127.0.0.1:{}{}", self.port, path)
    }
    pub fn ranges_for(&self, path: &str) -> Vec<Option<String>> {
        self.log.requests.lock().unwrap().iter().filter(|(p, _)| p == path).map(|(_, r)| r.clone()).collect()
    }
    pub fn clear(&self) {
        self.log.requests.lock().unwrap().clear();
        self.log.served.store(0, Ordering::SeqCst);
    }
}

/// Routes:
///  /file/<size>[/name][?slow=<ms per 64 KB>]  bytes with Range support
///  /other/<size>[/name]                 like /file, with one other byte near the start; its own ETag
///  /norange/<size>                      ignores Range (always 200)
///  /cd                                  Content-Disposition name
///  /page                                text/html
///  /missing                             404
pub async fn start() -> TestServer {
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = l.local_addr().unwrap().port();
    let log = Arc::new(Log::default());
    let lg = log.clone();
    tokio::spawn(async move {
        loop {
            let Ok((mut s, _)) = l.accept().await else { continue };
            let lg = lg.clone();
            tokio::spawn(async move {
                let mut buf = vec![];
                let mut tmp = [0u8; 4096];
                loop {
                    let Ok(n) = s.read(&mut tmp).await else { return };
                    if n == 0 {
                        return;
                    }
                    buf.extend_from_slice(&tmp[..n]);
                    if buf.windows(4).any(|w| w == b"\r\n\r\n") {
                        break;
                    }
                }
                let head = String::from_utf8_lossy(&buf).to_string();
                let mut lines = head.split("\r\n");
                let first = lines.next().unwrap_or("");
                let target = first.split(' ').nth(1).unwrap_or("/").to_string();
                let mut range = None;
                for l in lines {
                    if let Some((k, v)) = l.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("range") {
                            range = Some(v.trim().to_string());
                        }
                    }
                }
                let (path, query) = target.split_once('?').map(|(a, b)| (a.to_string(), b.to_string())).unwrap_or((target.clone(), String::new()));
                lg.requests.lock().unwrap().push((path.clone(), range.clone()));
                let slow: u64 = query.strip_prefix("slow=").and_then(|v| v.parse().ok()).unwrap_or(0);

                let send_simple = |status: &str, ctype: &str, extra: &str, body: &[u8]| {
                    let mut out = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nConnection: close\r\n{extra}\r\n",
                        body.len()
                    )
                    .into_bytes();
                    out.extend_from_slice(body);
                    out
                };
                if path == "/cd" {
                    let body = content(1000);
                    let _ = s
                        .write_all(&send_simple(
                            "200 OK",
                            "application/octet-stream",
                            "Content-Disposition: attachment; filename=\"report: final.pdf\"\r\n",
                            &body,
                        ))
                        .await;
                    return;
                }
                if path == "/page" {
                    let _ = s.write_all(&send_simple("200 OK", "text/html; charset=utf-8", "", b"<html><body>hi</body></html>")).await;
                    return;
                }
                let (ranges_ok, size) = if let Some(n) = path.strip_prefix("/file/") {
                    (true, n.split('/').next().unwrap_or("").parse::<u64>().unwrap_or(0))
                } else if let Some(n) = path.strip_prefix("/other/") {
                    (true, n.split('/').next().unwrap_or("").parse::<u64>().unwrap_or(0))
                } else if let Some(n) = path.strip_prefix("/norange/") {
                    (false, n.parse::<u64>().unwrap_or(0))
                } else {
                    let _ = s.write_all(&send_simple("404 Not Found", "text/plain", "", b"nope")).await;
                    return;
                };
                let (mut start, mut end, partial) = (0u64, size.saturating_sub(1), false);
                let mut partial = partial;
                if ranges_ok {
                    if let Some(r) = range.as_deref().and_then(|r| r.strip_prefix("bytes=")) {
                        let (a, b) = r.split_once('-').unwrap_or((r, ""));
                        start = a.parse().unwrap_or(0);
                        end = if b.is_empty() { size - 1 } else { b.parse::<u64>().unwrap_or(size - 1).min(size - 1) };
                        partial = true;
                    }
                }
                let len = end - start + 1;
                let head = if partial {
                    format!(
                        "HTTP/1.1 206 Partial Content\r\nContent-Type: application/zip\r\nContent-Length: {len}\r\nContent-Range: bytes {start}-{end}/{size}\r\nAccept-Ranges: bytes\r\nETag: \"{path}\"\r\nConnection: close\r\n\r\n"
                    )
                } else {
                    format!("HTTP/1.1 200 OK\r\nContent-Type: application/zip\r\nContent-Length: {len}\r\nConnection: close\r\n\r\n")
                };
                if s.write_all(head.as_bytes()).await.is_err() {
                    return;
                }
                let mut at = start;
                while at <= end {
                    let n = (end - at + 1).min(65536);
                    let chunk: Vec<u8> = (at..at + n).map(|i| byte_at(i) ^ u8::from(i == 100 && path.starts_with("/other/"))).collect();
                    if s.write_all(&chunk).await.is_err() {
                        return;
                    }
                    lg.served.fetch_add(n, Ordering::SeqCst);
                    at += n;
                    if slow > 0 {
                        tokio::time::sleep(std::time::Duration::from_millis(slow)).await;
                    }
                }
                let _ = s.shutdown().await;
            });
        }
    });
    TestServer { port, log }
}

pub fn temp_dir(tag: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("masterdl-test-{tag}-{}-{}", std::process::id(), uuid::Uuid::new_v4().simple()));
    std::fs::create_dir_all(&d).unwrap();
    d
}
