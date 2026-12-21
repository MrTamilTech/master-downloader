//! File downloader: segmented multi-connection Range download with work stealing, resume (.mdlpart + JSON
//! state), single-stream fallback, shared live speed limit, multi-network (one client per interface IPv4).
use super::{classify, fresh, names, net};
use crate::model::*;
use parking_lot::Mutex;
use reqwest::header::{HeaderMap, HeaderValue, CONTENT_DISPOSITION, CONTENT_RANGE, CONTENT_TYPE, COOKIE, DATE, ETAG, LAST_MODIFIED, RANGE, REFERER, USER_AGENT};
use reqwest::{Client, Response, StatusCode};
use serde::{Deserialize, Serialize};
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};

pub const DEFAULT_UA: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36";
/// Never split a range smaller than this.
const MIN_SPLIT: u64 = 1 << 20;
const STALL: Duration = Duration::from_secs(30);
const MAX_FAILS: u32 = 6;

pub fn ensure_tls() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

/// A client, optionally with every socket bound to `local` (one network interface).
pub fn client(local: Option<IpAddr>) -> Result<Client, String> {
    ensure_tls();
    let mut b = Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(STALL)
        .redirect(reqwest::redirect::Policy::limited(10))
        .pool_max_idle_per_host(32);
    if let Some(ip) = local {
        b = b.local_address(ip);
    }
    b.build().map_err(|e| e.to_string())
}

pub fn shared_client() -> Client {
    static C: once_cell::sync::OnceCell<Client> = once_cell::sync::OnceCell::new();
    C.get_or_init(|| client(None).expect("http client")).clone()
}

/// Referrer, cookies and user agent from the request.
pub fn headers(req: &AddRequest) -> HeaderMap {
    let mut h = HeaderMap::new();
    let ua = req.user_agent.as_deref().filter(|s| !s.is_empty()).unwrap_or(DEFAULT_UA);
    if let Ok(v) = HeaderValue::from_str(ua) {
        h.insert(USER_AGENT, v);
    }
    if let Some(r) = req.referrer.as_deref().filter(|s| !s.is_empty()) {
        if let Ok(v) = HeaderValue::from_str(r) {
            h.insert(REFERER, v);
        }
    }
    if let Some(c) = req.cookies.as_deref().filter(|s| !s.is_empty()) {
        if let Ok(v) = HeaderValue::from_str(c) {
            h.insert(COOKIE, v);
        }
    }
    h
}

fn readable(e: reqwest::Error) -> String {
    if e.is_timeout() {
        "The server stopped answering".into()
    } else if e.is_connect() {
        "Couldn't connect to the server".into()
    } else {
        let mut s = e.to_string();
        let mut src = std::error::Error::source(&e);
        while let Some(x) = src {
            s = format!("{s}: {x}");
            src = x.source();
        }
        s
    }
}

/// What the server says about a link (one GET with Range: bytes=0-0).
#[derive(Debug, Clone, Default)]
pub struct Head {
    pub final_url: String,
    pub status: u16,
    pub total: Option<u64>,
    pub ranges: bool,
    pub filename: Option<String>,
    pub content_type: Option<String>,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
}

impl Head {
    pub fn is_html(&self) -> bool {
        self.content_type.as_deref().map(|c| c.to_ascii_lowercase().contains("text/html")).unwrap_or(false)
    }
}

fn parse_head(r: &Response) -> Head {
    let hv = |k| r.headers().get(k).and_then(|v: &HeaderValue| v.to_str().ok()).map(|s| s.to_string());
    let status = r.status();
    let mut h = Head {
        final_url: r.url().to_string(),
        status: status.as_u16(),
        filename: names::from_content_disposition(hv(CONTENT_DISPOSITION).as_deref()),
        content_type: hv(CONTENT_TYPE),
        etag: hv(ETAG),
        last_modified: fresh::real_date(hv(LAST_MODIFIED).as_deref(), hv(DATE).as_deref()),
        ..Default::default()
    };
    if status == StatusCode::PARTIAL_CONTENT {
        h.ranges = true;
        h.total = hv(CONTENT_RANGE).and_then(|cr| cr.rsplit('/').next().and_then(|t| t.trim().parse().ok()));
    } else {
        h.total = r.content_length();
    }
    h
}

/// Probes a link. Returns the response too when the server ignored the range (200) so it can be streamed.
pub async fn head(c: &Client, url: &str, req: &AddRequest) -> Result<(Head, Option<Response>), String> {
    let r = c.get(url).headers(headers(req)).header(RANGE, "bytes=0-0").send().await.map_err(readable)?;
    if r.status() == StatusCode::RANGE_NOT_SATISFIABLE {
        // empty file or a picky server: plain GET
        let r = c.get(url).headers(headers(req)).send().await.map_err(readable)?;
        if !r.status().is_success() {
            return Err(format!("The server answered {}", r.status()));
        }
        let h = parse_head(&r);
        return Ok((h, Some(r)));
    }
    if !r.status().is_success() {
        return Err(format!("The server answered {}", r.status()));
    }
    let h = parse_head(&r);
    if h.ranges { Ok((h, None)) } else { Ok((h, Some(r))) }
}

/// Quick probe for classification / the Add window (no body read).
pub async fn quick_head(url: &str, req: &AddRequest) -> Result<Head, String> {
    let c = shared_client();
    match tokio::time::timeout(Duration::from_secs(8), head(&c, url, req)).await {
        Ok(r) => r.map(|(h, _)| h),
        Err(_) => Err("The server didn't answer in time".into()),
    }
}

// ---------- speed limit ----------

/// Shared token bucket (bytes/s, 0 = none) over every connection of a job; reads the live limit each time.
pub struct Limiter {
    limit: Arc<Mutex<u64>>,
    state: Mutex<(Instant, f64)>,
}

impl Limiter {
    pub fn new(limit: Arc<Mutex<u64>>) -> Self {
        Limiter { limit, state: Mutex::new((Instant::now(), 0.0)) }
    }

    pub async fn take(&self, n: usize, ctx: &TaskCtx) {
        let lim = *self.limit.lock();
        if lim == 0 {
            *self.state.lock() = (Instant::now(), 0.0);
            return;
        }
        let wait = {
            let mut g = self.state.lock();
            let now = Instant::now();
            let refill = now.duration_since(g.0).as_secs_f64() * lim as f64;
            g.0 = now;
            g.1 = (g.1 + refill).min(lim as f64 * 0.25) - n as f64;
            if g.1 < 0.0 { Duration::from_secs_f64(-g.1 / lim as f64) } else { Duration::ZERO }
        };
        let end = Instant::now() + wait;
        while Instant::now() < end && !ctx.stopped() {
            tokio::time::sleep((end - Instant::now()).min(Duration::from_millis(200))).await;
        }
    }
}

async fn until_stopped(ctx: &TaskCtx) {
    while !ctx.stopped() {
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

// ---------- resume state ----------

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Seg {
    pub start: u64,
    /// inclusive
    pub end: u64,
    pub pos: u64,
    #[serde(skip)]
    pub busy: bool,
}

impl Seg {
    fn remaining(&self) -> u64 {
        if self.pos > self.end { 0 } else { self.end - self.pos + 1 }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct State {
    pub url: String,
    pub total: u64,
    #[serde(default)]
    pub etag: Option<String>,
    #[serde(default)]
    pub last_modified: Option<String>,
    pub segments: Vec<Seg>,
}

pub(super) fn part_path(final_path: &Path) -> PathBuf {
    PathBuf::from(format!("{}{}", final_path.to_string_lossy(), names::PART_EXT))
}
fn state_path(final_path: &Path) -> PathBuf {
    PathBuf::from(format!("{}{}", final_path.to_string_lossy(), names::STATE_EXT))
}

pub(super) fn load_state(final_path: &Path) -> Option<State> {
    let s: State = serde_json::from_slice(&std::fs::read(state_path(final_path)).ok()?).ok()?;
    if !part_path(final_path).exists() {
        return None;
    }
    Some(s)
}

pub(super) fn save_state(final_path: &Path, s: &State) {
    if let Ok(d) = serde_json::to_vec(s) {
        let tmp = PathBuf::from(format!("{}.tmp", state_path(final_path).to_string_lossy()));
        if std::fs::write(&tmp, d).is_ok() {
            let _ = std::fs::rename(&tmp, state_path(final_path));
        }
    }
}

/// Deletes the partial file and its state (cancel / remove).
pub fn delete_partial(final_path: &Path) {
    let _ = std::fs::remove_file(part_path(final_path));
    let _ = std::fs::remove_file(state_path(final_path));
}

/// Splits [0, total) into n ranges.
pub fn split(total: u64, n: u64) -> Vec<Seg> {
    let n = n.max(1).min((total / MIN_SPLIT).max(1));
    let size = total / n;
    (0..n)
        .map(|i| {
            let start = i * size;
            let end = if i == n - 1 { total - 1 } else { (i + 1) * size - 1 };
            Seg { start, end, pos: start, busy: false }
        })
        .collect()
}

// ---------- download ----------

struct Net {
    name: Option<String>,
    client: Client,
    bytes: AtomicU64,
    streams: AtomicU32,
}

struct Shared {
    ctx: TaskCtx,
    url: String,
    part: PathBuf,
    segs: Mutex<Vec<Seg>>,
    nets: Vec<Net>,
    limiter: Limiter,
    error: Mutex<Option<String>>,
}

fn stop_result(ctx: &TaskCtx, final_path: &Path, keep: bool) -> TaskResult {
    if ctx.pause.load(Ordering::Relaxed) && keep {
        Err("Paused".into())
    } else {
        delete_partial(final_path);
        Err(if ctx.pause.load(Ordering::Relaxed) { "Paused".into() } else { "Canceled".into() })
    }
}

/// Runs a File job to the end. Partial data lives in "<final name>.mdlpart"; the job's first output path is set
/// (via report) before any byte is written so a later run (pause, app restart) resumes the same file.
pub async fn download(ctx: TaskCtx) -> TaskResult {
    let req = ctx.job.request.clone();
    let url = ctx.job.url.clone();
    let s = &ctx.settings;

    // networks
    let routes = if classify::is_local_host(&url) { vec![] } else { net::routes(s) };
    let mut nets = vec![];
    for r in &routes {
        if let Ok(c) = client(Some(IpAddr::V4(r.ip))) {
            nets.push(Net { name: Some(r.name.clone()), client: c, bytes: AtomicU64::new(0), streams: AtomicU32::new(0) });
        }
    }
    if nets.len() < 2 {
        nets = vec![Net { name: None, client: shared_client(), bytes: AtomicU64::new(0), streams: AtomicU32::new(0) }];
    }

    // probe (first network that answers)
    let mut probed = Err(String::from("No network"));
    for n in &nets {
        probed = head(&n.client, &url, &req).await;
        if probed.is_ok() {
            break;
        }
    }
    let (h, first_resp) = probed?;
    if ctx.stopped() {
        return Err("Stopped".into());
    }

    // resume?
    let mut resume: Option<(PathBuf, State)> = None;
    if let Some(p) = ctx.job.output_paths.first() {
        let p = PathBuf::from(p);
        if let Some(st) = load_state(&p) {
            if h.is_html() {
                return Err("The link now opens a web page, not a file (it may have expired).".into());
            }
            let same = h.ranges && h.total.is_some()
                && !fresh::changed((Some(st.total), h.total), (&st.etag, &h.etag), (&st.last_modified, &h.last_modified));
            if same {
                resume = Some((p, st));
            } else {
                delete_partial(&p);
            }
        } else if part_path(&p).exists() {
            delete_partial(&p);
        }
    }

    let final_path = match &resume {
        Some((p, _)) => p.clone(),
        None => {
            let name = req
                .filename
                .as_deref()
                .filter(|f| !f.trim().is_empty())
                .map(names::sanitize)
                .or(h.filename.clone())
                .or_else(|| names::from_url(&h.final_url))
                .or_else(|| names::from_url(&url))
                .unwrap_or_else(|| "download".into());
            let folder = if req.folder.is_none() && s.auto_folders {
                classify::folder_for(s, &name, JobKind::File)
            } else if ctx.job.folder.is_empty() {
                PathBuf::from(&s.download_folder)
            } else {
                PathBuf::from(&ctx.job.folder)
            };
            std::fs::create_dir_all(&folder).map_err(|e| format!("Can't create the folder {}: {e}", folder.display()))?;
            let name = names::unique(&folder, &name);
            folder.join(name)
        }
    };
    let title = final_path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    (ctx.report)(Progress {
        total: h.total,
        phase: Some("Downloading".into()),
        title: Some(title),
        output_paths: Some(vec![final_path.to_string_lossy().to_string()]),
        ..Default::default()
    });

    let segmented = h.ranges && h.total.unwrap_or(0) > 0;
    if !segmented {
        drop(nets);
        return single(&ctx, &url, &req, first_resp, &h, &final_path).await;
    }
    drop(first_resp);
    let total = h.total.unwrap_or(0);
    let part = part_path(&final_path);

    let segs = match resume {
        Some((_, st)) => st.segments,
        None => {
            let f = std::fs::File::create(&part).map_err(|e| format!("Can't write {}: {e}", part.display()))?;
            f.set_len(total).map_err(|e| format!("Not enough space for the file: {e}"))?;
            let segs = split(total, s.connections.clamp(1, 32) as u64);
            save_state(&final_path, &State { url: url.clone(), total, etag: h.etag.clone(), last_modified: h.last_modified.clone(), segments: segs.clone() });
            segs
        }
    };

    let sh = Arc::new(Shared {
        ctx: ctx.clone(),
        url: h.final_url.clone(),
        part: part.clone(),
        segs: Mutex::new(segs),
        nets,
        limiter: Limiter::new(ctx.speed_limit.clone()),
        error: Mutex::new(None),
    });

    let workers = (s.connections.clamp(1, 32) as usize).min((total / MIN_SPLIT).max(1) as usize);
    let mut handles = vec![];
    for i in 0..workers {
        let sh = sh.clone();
        handles.push(tokio::spawn(async move { worker(sh, i).await }));
    }

    // progress + state every 250 ms until the workers end
    let mut last = (Instant::now(), downloaded(&sh));
    let mut speed = 0.0f64;
    let mut tick = 0u32;
    let multi = sh.nets.len() > 1;
    let mut shares: std::collections::BTreeMap<String, NetworkShare> = Default::default();
    loop {
        let all_done = handles.iter().all(|h| h.is_finished());
        if !all_done {
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
        tick += 1;
        let d = downloaded(&sh);
        let now = Instant::now();
        let dt = now.duration_since(last.0).as_secs_f64().max(0.001);
        let inst = d.saturating_sub(last.1) as f64 / dt;
        speed = if speed == 0.0 { inst } else { speed * 0.7 + inst * 0.3 };
        last = (now, d);
        if multi {
            for n in &sh.nets {
                let e = shares.entry(n.name.clone().unwrap_or_default()).or_default();
                let b = n.bytes.load(Ordering::Relaxed);
                let inst = b.saturating_sub(e.bytes) as f64 / dt;
                e.speed = if e.speed == 0.0 { inst } else { e.speed * 0.7 + inst * 0.3 };
                e.bytes = b;
                e.streams = n.streams.load(Ordering::Relaxed);
            }
        }
        let rem = total.saturating_sub(d);
        (ctx.report)(Progress {
            downloaded: d,
            total: Some(total),
            speed,
            eta: (speed > 1.0).then(|| rem as f64 / speed),
            phase: Some("Downloading".into()),
            per_network: multi.then(|| shares.iter().map(|(n, s)| (n.clone(), s.bytes)).collect()),
            networks: multi.then(|| shares.clone()),
            ..Default::default()
        });
        if tick % 4 == 0 || all_done {
            let segments = sh.segs.lock().clone();
            save_state(&final_path, &State { url: url.clone(), total, etag: h.etag.clone(), last_modified: h.last_modified.clone(), segments });
        }
        if all_done {
            break;
        }
    }
    for h in handles {
        let _ = h.await;
    }

    let complete = sh.segs.lock().iter().all(|s| s.remaining() == 0);
    if complete {
        return finish(&final_path, &part).await;
    }
    if ctx.stopped() {
        return stop_result(&ctx, &final_path, true);
    }
    let e = sh.error.lock().clone().unwrap_or_else(|| "The download stopped before the end".into());
    Err(e)
}

fn downloaded(sh: &Shared) -> u64 {
    sh.segs.lock().iter().map(|s| s.pos.min(s.end + 1) - s.start).sum()
}

/// Rename the finished partial file to its final name (a new " (2)" name if that appeared meanwhile).
async fn finish(final_path: &Path, part: &Path) -> TaskResult {
    let mut target = final_path.to_path_buf();
    if target.exists() {
        let folder = target.parent().map(|p| p.to_path_buf()).unwrap_or_default();
        let name = target.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
        target = folder.join(names::unique(&folder, &name));
    }
    tokio::fs::rename(part, &target).await.map_err(|e| format!("Couldn't finish the file: {e}"))?;
    let _ = std::fs::remove_file(state_path(final_path));
    Ok(vec![target.to_string_lossy().to_string()])
}

/// Picks a free range, or steals the second half of the biggest busy one.
fn pick(sh: &Shared) -> Option<usize> {
    let mut segs = sh.segs.lock();
    if let Some(i) = segs.iter().position(|s| !s.busy && s.remaining() > 0) {
        segs[i].busy = true;
        return Some(i);
    }
    let (i, rem) = segs.iter().enumerate().filter(|(_, s)| s.busy).map(|(i, s)| (i, s.remaining())).max_by_key(|x| x.1)?;
    if rem < 2 * MIN_SPLIT {
        return None;
    }
    let mid = segs[i].pos + rem / 2;
    let end = segs[i].end;
    segs[i].end = mid - 1;
    segs.push(Seg { start: mid, end, pos: mid, busy: true });
    Some(segs.len() - 1)
}

async fn worker(sh: Arc<Shared>, n: usize) {
    let mut fails = 0u32;
    let net = n % sh.nets.len();
    loop {
        if sh.ctx.stopped() || sh.error.lock().is_some() {
            return;
        }
        let Some(i) = pick(&sh) else { return };
        sh.nets[net].streams.fetch_add(1, Ordering::Relaxed);
        let r = fetch_range(&sh, i, net).await;
        sh.nets[net].streams.fetch_sub(1, Ordering::Relaxed);
        sh.segs.lock()[i].busy = false;
        match r {
            Ok(progressed) => {
                if progressed {
                    fails = 0;
                }
            }
            Err(e) => {
                fails += 1;
                if fails >= MAX_FAILS {
                    // let the other connections finish the rest; the last one standing reports the error
                    let others_alive = sh.segs.lock().iter().any(|s| s.busy);
                    if !others_alive {
                        *sh.error.lock() = Some(e);
                    }
                    return;
                }
                tokio::time::sleep(Duration::from_millis(500 * fails as u64)).await;
            }
        }
    }
}

/// Downloads segment i until its (possibly shrinking) end. Ok(true) = some bytes arrived.
async fn fetch_range(sh: &Shared, i: usize, net: usize) -> Result<bool, String> {
    let (pos, end) = {
        let s = &sh.segs.lock()[i];
        (s.pos, s.end)
    };
    if pos > end {
        return Ok(false);
    }
    let n = &sh.nets[net];
    let req = &sh.ctx.job.request;
    let mut r = n
        .client
        .get(&sh.url)
        .headers(headers(req))
        .header(RANGE, format!("bytes={pos}-{end}"))
        .send()
        .await
        .map_err(readable)?;
    if r.status() == StatusCode::TOO_MANY_REQUESTS || r.status() == StatusCode::SERVICE_UNAVAILABLE {
        return Err(format!("The server is busy ({})", r.status()));
    }
    if r.status() != StatusCode::PARTIAL_CONTENT {
        return Err(format!("The server stopped sending parts ({})", r.status()));
    }
    let mut f = tokio::fs::OpenOptions::new().write(true).open(&sh.part).await.map_err(|e| e.to_string())?;
    f.seek(std::io::SeekFrom::Start(pos)).await.map_err(|e| e.to_string())?;
    let mut at = pos;
    let mut got = false;
    loop {
        let chunk = tokio::select! {
            c = tokio::time::timeout(STALL, r.chunk()) => c,
            _ = until_stopped(&sh.ctx) => break,
        };
        let chunk = match chunk {
            Err(_) => return Err("The server stopped sending data".into()),
            Ok(Err(e)) => return Err(readable(e)),
            Ok(Ok(None)) => break,
            Ok(Ok(Some(c))) => c,
        };
        sh.limiter.take(chunk.len(), &sh.ctx).await;
        let allowed = {
            let s = &sh.segs.lock()[i];
            if at > s.end { 0 } else { (s.end - at + 1).min(chunk.len() as u64) as usize }
        };
        if allowed > 0 {
            f.write_all(&chunk[..allowed]).await.map_err(|e| format!("Couldn't write the file: {e}"))?;
            at += allowed as u64;
            sh.segs.lock()[i].pos = at;
            n.bytes.fetch_add(allowed as u64, Ordering::Relaxed);
            got = true;
        }
        if allowed < chunk.len() || sh.ctx.stopped() {
            break;
        }
    }
    let _ = f.flush().await;
    let s = &sh.segs.lock()[i];
    if s.remaining() > 0 && !sh.ctx.stopped() {
        return Err("The connection closed early".into());
    }
    Ok(got)
}

/// No Range support: one stream from the start (a pause restarts it next time).
async fn single(ctx: &TaskCtx, url: &str, req: &AddRequest, resp: Option<Response>, h: &Head, final_path: &Path) -> TaskResult {
    let part = part_path(final_path);
    let _ = std::fs::remove_file(state_path(final_path));
    let mut r = match resp {
        Some(r) if r.status() == StatusCode::OK => r,
        _ => {
            let r = shared_client().get(url).headers(headers(req)).send().await.map_err(readable)?;
            if !r.status().is_success() {
                return Err(format!("The server answered {}", r.status()));
            }
            r
        }
    };
    let total = r.content_length().or(h.total);
    let mut f = tokio::fs::File::create(&part).await.map_err(|e| format!("Can't write {}: {e}", part.display()))?;
    let limiter = Limiter::new(ctx.speed_limit.clone());
    let mut d = 0u64;
    let (mut last_t, mut last_d, mut speed) = (Instant::now(), 0u64, 0.0f64);
    loop {
        let chunk = tokio::select! {
            c = tokio::time::timeout(STALL, r.chunk()) => c,
            _ = until_stopped(ctx) => { drop(f); return stop_result(ctx, final_path, false); }
        };
        let chunk = match chunk {
            Err(_) => return Err("The server stopped sending data".into()),
            Ok(Err(e)) => return Err(readable(e)),
            Ok(Ok(None)) => break,
            Ok(Ok(Some(c))) => c,
        };
        limiter.take(chunk.len(), ctx).await;
        f.write_all(&chunk).await.map_err(|e| format!("Couldn't write the file: {e}"))?;
        d += chunk.len() as u64;
        if ctx.stopped() {
            drop(f);
            return stop_result(ctx, final_path, false);
        }
        let dt = last_t.elapsed().as_secs_f64();
        if dt >= 0.25 {
            let inst = (d - last_d) as f64 / dt;
            speed = if speed == 0.0 { inst } else { speed * 0.7 + inst * 0.3 };
            (last_t, last_d) = (Instant::now(), d);
            (ctx.report)(Progress {
                downloaded: d,
                total,
                speed,
                eta: total.filter(|_| speed > 1.0).map(|t| t.saturating_sub(d) as f64 / speed),
                phase: Some("Downloading".into()),
                ..Default::default()
            });
        }
    }
    f.flush().await.map_err(|e| e.to_string())?;
    drop(f);
    if let Some(t) = total {
        if d < t {
            delete_partial(final_path);
            return Err("The connection closed before the end of the file".into());
        }
    }
    (ctx.report)(Progress { downloaded: d, total: Some(d), phase: Some("Downloading".into()), ..Default::default() });
    finish(final_path, &part).await
}
