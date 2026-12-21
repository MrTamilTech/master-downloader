//! Is the file on the server still the one we have a part of? And: a fresh link for a download whose old one ran out.
//! Same rules as the Mac app (FreshLink.swift).
use super::{classify, http, manager::Manager};
use crate::model::*;
use reqwest::header::RANGE;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// A Last-Modified date says something only when the server did not make it up for this answer:
/// pages built on the fly send "now", which would look like a new file every time.
pub fn real_date(last_modified: Option<&str>, answered: Option<&str>) -> Option<String> {
    let lm = last_modified?;
    let changed = httpdate::parse_http_date(lm.trim()).ok()?;
    let now = answered.and_then(|a| httpdate::parse_http_date(a.trim()).ok()).unwrap_or_else(std::time::SystemTime::now);
    (changed + Duration::from_secs(60) <= now).then(|| lm.to_string())
}

/// Size first, then the tag, and the date only when there is no tag to compare. What is not known does not count.
pub fn changed(size: (Option<u64>, Option<u64>), tag: (&Option<String>, &Option<String>), date: (&Option<String>, &Option<String>)) -> bool {
    if let (Some(a), Some(b)) = size {
        if a != b {
            return true;
        }
    }
    if let (Some(a), Some(b)) = tag {
        return a != b;
    }
    matches!(date, (Some(a), Some(b)) if a != b)
}

/// Up to three short pieces (first and last byte) of what is on disk: the start, the middle of the longest part, the start of the last part.
pub fn samples(segments: &[http::Seg], length: u64) -> Vec<(u64, u64)> {
    let mut have: Vec<&http::Seg> = segments.iter().filter(|s| s.pos > s.start).collect();
    have.sort_by_key(|s| s.start);
    let (Some(first), Some(last)) = (have.first(), have.last()) else { return vec![] };
    let long = have.iter().max_by_key(|s| s.pos - s.start).unwrap_or(first);
    let mut out: Vec<(u64, u64)> = vec![];
    for (from, end) in [(first.start, first.pos), (long.start + (long.pos - long.start) / 2, long.pos), (last.start, last.pos)] {
        let r = (from, (from + length).min(end) - 1);
        if !out.iter().any(|o| o.0 <= r.1 && r.0 <= o.1) {
            out.push(r);
        }
    }
    out
}

/// A download that can be given another link: a file that is not running and not finished.
pub fn can_refresh(j: &Job) -> bool {
    j.kind == JobKind::File && matches!(j.status, JobStatus::Failed | JobStatus::Paused | JobStatus::Queued)
}

fn local_piece(path: &Path, r: (u64, u64)) -> Option<Vec<u8>> {
    let mut f = std::fs::File::open(path).ok()?;
    f.seek(SeekFrom::Start(r.0)).ok()?;
    let mut b = vec![0u8; (r.1 - r.0 + 1) as usize];
    f.read_exact(&mut b).ok()?;
    Some(b)
}

async fn piece(url: &str, req: &AddRequest, r: (u64, u64)) -> Result<Vec<u8>, String> {
    let mut a = http::shared_client().get(url).headers(http::headers(req)).header(RANGE, format!("bytes={}-{}", r.0, r.1)).send().await
        .map_err(|_| "The new link could not be checked. Try again.".to_string())?;
    if a.status().as_u16() != 206 {
        return Err(format!("The new link could not be checked (HTTP {}). Try again.", a.status().as_u16()));
    }
    let want = (r.1 - r.0 + 1) as usize;
    let mut out = Vec::with_capacity(want);
    while out.len() < want {
        match a.chunk().await {
            Ok(Some(c)) => out.extend_from_slice(&c),
            Ok(None) => break,
            Err(_) => return Err("The new link could not be checked. Try again.".into()),
        }
    }
    out.truncate(want);
    Ok(out)
}

/// "12 MB instead of 341 MB", with exact numbers when the rounded ones look the same.
pub fn sizes(new: u64, old: u64) -> String {
    let (a, b) = (size(new), size(old));
    if a == b { format!("{new} bytes instead of {old}") } else { format!("{a} instead of {b}") }
}

fn size(n: u64) -> String {
    let (mut v, mut u) = (n as f64, 0);
    while v >= 1024.0 && u < 4 {
        v /= 1024.0;
        u += 1;
    }
    if u == 0 { format!("{n} bytes") } else { format!("{v:.1} {}", ["", "KB", "MB", "GB", "TB"][u]) }
}

impl Manager {
    /// Puts a new link under a download and carries on from where it stopped, but only after the new link has
    /// shown that it leads to the same file. Nothing changes otherwise.
    pub async fn refresh_link(&self, id: &str, link: &str) -> Result<Job, String> {
        let j = self.job(id).ok_or("This download is no longer in the list.")?;
        if j.kind != JobKind::File {
            return Err("Only file downloads can take a new link.".into());
        }
        if !can_refresh(&j) {
            return Err(if j.status.is_finished() { "This download is already finished." } else { "Pause this download first, then give it the new link." }.into());
        }
        let link = link.trim();
        let bad = "That is not a full link. It should start with https://";
        let new = reqwest::Url::parse(link).map_err(|_| bad)?;
        if !matches!(new.scheme(), "http" | "https") || new.host_str().is_none() {
            return Err(bad.into());
        }
        // The sign-in belongs to the old site: another host never gets it.
        let mut req = j.request.clone();
        let old = reqwest::Url::parse(&j.url).ok();
        let same_site = old.as_ref().is_some_and(|o| o.host_str() == new.host_str() && !(o.scheme() == "https" && new.scheme() == "http"));
        if !same_site {
            req.cookies = None;
        }
        req.urls = vec![link.to_string()];

        let slow = "The server didn't answer within 45 seconds. Try again later.";
        let limit = Duration::from_secs(45);
        let (h, _) = tokio::time::timeout(limit, http::head(&http::shared_client(), link, &req)).await.map_err(|_| slow)?
            .map_err(|e| format!("The new link does not work: {e}. Copy it again from the page."))?;
        if h.is_html() {
            return Err("That link opens a web page, not the file. Copy the link of the download itself.".into());
        }

        // A download paused a moment ago may still be writing its last bytes.
        for _ in 0..50 {
            if !self.is_running(id) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let path = j.output_paths.first().map(PathBuf::from);
        let state = path.as_ref().and_then(|p| http::load_state(p));
        let ranges = state.as_ref().map(|s| samples(&s.segments, 64 << 10)).unwrap_or_default();
        if let (false, Some(p), Some(st)) = (ranges.is_empty(), &path, &state) {
            let other = "Your download was left as it was. To get this file too, add the link as a new download.";
            if let Some(n) = h.total.filter(|n| *n != st.total) {
                return Err(format!("This is a different file: {}. {other}", sizes(n, st.total)));
            }
            if !h.ranges || h.total.is_none() {
                return Err(format!("This server can't carry on from the middle of a file, so the part you have can't be used with it. {other}"));
            }
            for r in &ranges {
                let theirs = tokio::time::timeout(limit, piece(&h.final_url, &req, *r)).await.map_err(|_| slow)??;
                if local_piece(&http::part_path(p), *r).as_deref() != Some(&theirs[..]) {
                    return Err(format!("This is a different file with the same size. {other}"));
                }
            }
        }

        // The checks took a moment: the download may have been removed, started or changed meanwhile.
        self.change(id, |j2, running| {
            if running || !can_refresh(j2) || j2.url != j.url {
                return Err("The download changed while the link was being checked. Try again.".to_string());
            }
            // The next run compares with this, so it must know the new server's own marks.
            if let (false, Some(p), Some(st)) = (ranges.is_empty(), &path, &state) {
                http::save_state(p, &http::State { url: link.into(), etag: h.etag.clone(), last_modified: h.last_modified.clone(), ..st.clone() });
            }
            j2.url = link.into();
            j2.site = classify::host(link);
            j2.request = req;
            j2.total = h.total.or(j2.total);
            j2.error = None;
            j2.finished_at = None;
            j2.status = JobStatus::Queued;
            if ranges.is_empty() {
                j2.downloaded = 0;
            }
            Ok(())
        })
    }
}
