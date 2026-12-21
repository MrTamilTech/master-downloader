//! Called by engine::manager.
//!
//! Torrents with librqbit (pure Rust). One shared session in data_dir()/torrent (DHT state + fastresume +
//! the list of torrents), files go into the job folder (multi-file torrents into "<folder>/<torrent name>").
use crate::model::*;
use librqbit::api::TorrentIdOrHash;
use librqbit::dht::Id20;
use librqbit::{AddTorrent, AddTorrentOptions, AddTorrentResponse, DhtSessionConfig, Magnet, Session, SessionOptions, SessionPersistenceConfig};
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::str::FromStr;
use std::sync::Arc;
use std::time::Duration;

type Handle = Arc<librqbit::ManagedTorrent>;

static SESSION: tokio::sync::OnceCell<Arc<Session>> = tokio::sync::OnceCell::const_new();
/// job id -> running torrent (for select_files).
static RUNNING: Mutex<Option<HashMap<String, Handle>>> = Mutex::new(None);
static RUNTIME: Mutex<Option<tokio::runtime::Handle>> = Mutex::new(None);

pub fn torrent_dir() -> PathBuf { data_dir().join("torrent") }

async fn session() -> Result<Arc<Session>, String> {
    SESSION.get_or_try_init(|| async {
        let dir = torrent_dir();
        let _ = std::fs::create_dir_all(dir.join("session"));
        *RUNTIME.lock() = tokio::runtime::Handle::try_current().ok();
        // 2+ enabled networks: peers are spread over them (TCP only); otherwise librqbit's own connect.
        super::torrent_net::install();
        let opts = SessionOptions {
            dht: Some(DhtSessionConfig {
                persistence: Some(librqbit::dht::DhtPersistenceConfig {
                    config_filename: Some(dir.join("dht.json")),
                    ..Default::default()
                }),
                ..Default::default()
            }),
            fastresume: true,
            persistence: Some(SessionPersistenceConfig::Json { folder: Some(dir.join("session")) }),
            ..Default::default()
        };
        Session::new_with_opts(dir.join("downloads"), opts).await.map_err(|e| format!("Couldn't start torrents: {e:#}"))
    }).await.cloned()
}

fn running() -> parking_lot::MappedMutexGuard<'static, HashMap<String, Handle>> {
    parking_lot::MutexGuard::map(RUNNING.lock(), |m| m.get_or_insert_with(HashMap::new))
}

/// Where the torrent comes from.
enum Source { Magnet(String), Bytes(bytes::Bytes) }

async fn load_source(url: &str) -> Result<Source, String> {
    let u = url.trim();
    if u.starts_with("magnet:") { return Ok(Source::Magnet(u.to_string())); }
    if u.len() == 40 && u.chars().all(|c| c.is_ascii_hexdigit()) { return Ok(Source::Magnet(format!("magnet:?xt=urn:btih:{u}"))); }
    if u.starts_with("http://") || u.starts_with("https://") {
        let r = reqwest::get(u).await.map_err(|e| format!("Couldn't download the .torrent file: {e}"))?;
        if !r.status().is_success() { return Err(format!("Couldn't download the .torrent file (HTTP {})", r.status().as_u16())); }
        return r.bytes().await.map(Source::Bytes).map_err(|e| format!("Couldn't download the .torrent file: {e}"));
    }
    let path = local_path(u);
    std::fs::read(&path).map(|b| Source::Bytes(b.into())).map_err(|e| format!("Couldn't read {}: {e}", path.display()))
}

/// "file:///C:/x.torrent" / "file:///Users/x.torrent" / plain path -> path.
pub fn local_path(u: &str) -> PathBuf {
    if let Some(rest) = u.strip_prefix("file://") {
        let rest = rest.strip_prefix("localhost").unwrap_or(rest);
        let decoded = percent_decode(rest);
        // file:///C:/x -> C:/x on Windows
        let bytes = decoded.as_bytes();
        if bytes.len() > 2 && bytes[0] == b'/' && bytes[2] == b':' { return PathBuf::from(&decoded[1..]); }
        return PathBuf::from(decoded);
    }
    PathBuf::from(u)
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Some(v) = std::str::from_utf8(&b[i + 1..i + 3]).ok().and_then(|h| u8::from_str_radix(h, 16).ok()) { out.push(v); i += 3; continue; }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn safe_name(n: &str) -> String {
    let s: String = n.chars().map(|c| if "<>:\"/\\|?*".contains(c) || (c as u32) < 32 { '_' } else { c }).collect();
    let s = s.trim().trim_end_matches(['.', ' ']).to_string();
    if s.is_empty() { "torrent".into() } else { s }
}

fn files_of(h: &Handle) -> Vec<(PathBuf, u64)> {
    h.with_metadata(|m| m.file_infos.iter().map(|f| (f.relative_filename.clone(), f.len)).collect()).unwrap_or_default()
}

fn info_of(h: &Handle) -> TorrentInfo {
    let st = h.stats();
    let only: Option<HashSet<usize>> = h.only_files().map(|v| v.into_iter().collect());
    let files = files_of(h).into_iter().enumerate().map(|(i, (p, size))| TorrentFile {
        index: i,
        path: p.to_string_lossy().replace('\\', "/"),
        size,
        selected: only.as_ref().map(|o| o.contains(&i)).unwrap_or(true),
        done: st.file_progress.get(i).copied().unwrap_or(0),
    }).collect();
    let live = st.live.as_ref();
    TorrentInfo {
        info_hash: h.info_hash().as_string(),
        files,
        peers: live.map(|l| l.snapshot.peer_stats.live).unwrap_or(0),
        upload_speed: live.map(|l| l.upload_speed.mbps * 1024.0 * 1024.0).unwrap_or(0.0),
        uploaded: st.uploaded_bytes,
    }
}

fn progress_of(h: &Handle) -> Progress {
    let st = h.stats();
    let live = st.live.as_ref();
    let speed = live.map(|l| l.download_speed.mbps * 1024.0 * 1024.0).unwrap_or(0.0);
    let remaining = st.total_bytes.saturating_sub(st.progress_bytes);
    let phase = match &st.state {
        librqbit::TorrentStatsState::Initializing { .. } => "Checking files",
        librqbit::TorrentStatsState::Paused => "Paused",
        librqbit::TorrentStatsState::Error => "Error",
        librqbit::TorrentStatsState::Live if st.finished => "Seeding",
        librqbit::TorrentStatsState::Live => "Downloading",
    };
    Progress {
        downloaded: st.progress_bytes,
        total: Some(st.total_bytes),
        speed,
        eta: (speed > 1.0 && remaining > 0).then(|| remaining as f64 / speed),
        phase: Some(phase.into()),
        title: h.name(),
        torrent: Some(info_of(h)),
        ..Default::default()
    }
}

/// Paths of the selected files on disk.
fn output_paths(h: &Handle) -> Vec<String> {
    let base = h.output_folder().to_path_buf();
    let only: Option<HashSet<usize>> = h.only_files().map(|v| v.into_iter().collect());
    files_of(h).into_iter().enumerate()
        .filter(|(i, _)| only.as_ref().map(|o| o.contains(i)).unwrap_or(true))
        .map(|(_, (p, _))| base.join(p).to_string_lossy().into_owned())
        .collect()
}

/// Waits for `fut` unless the job is stopped first (checked every 300 ms).
async fn unless_stopped<T>(ctx: &TaskCtx, fut: impl std::future::Future<Output = T>) -> Option<T> {
    tokio::pin!(fut);
    loop {
        tokio::select! {
            v = &mut fut => return Some(v),
            _ = tokio::time::sleep(Duration::from_millis(300)) => if ctx.stopped() { return None; },
        }
    }
}

fn stop_reason(ctx: &TaskCtx) -> String {
    if ctx.cancel.load(std::sync::atomic::Ordering::Relaxed) { "Canceled".into() } else { "Paused".into() }
}

async fn add(ctx: &TaskCtx, s: &Arc<Session>, url: &str) -> Result<Option<Handle>, String> {
    let folder = PathBuf::from(if ctx.job.folder.is_empty() { ctx.settings.download_folder.clone() } else { ctx.job.folder.clone() });
    let selection = ctx.job.request.torrent_files.clone();
    (ctx.report)(Progress { phase: Some("Getting torrent info".into()), ..Default::default() });
    let source = match unless_stopped(ctx, load_source(url)).await { Some(r) => r?, None => return Ok(None) };

    // Already in the session (resume after pause or app restart)?
    let known_hash: Option<Id20> = match &source {
        Source::Magnet(m) => Magnet::parse(m).ok().and_then(|m| m.as_id20()),
        Source::Bytes(_) => None,
    };
    let lookup = |h: Id20| s.get(TorrentIdOrHash::Hash(h));
    if let Some(h) = known_hash.and_then(lookup) { return Ok(Some(h)); }

    // Get the metadata first (for a magnet this asks peers), so a multi-file torrent gets its own folder.
    let list = AddTorrentOptions { list_only: true, ..Default::default() };
    let add_src = match &source { Source::Magnet(m) => AddTorrent::from_url(m.clone()), Source::Bytes(b) => AddTorrent::TorrentFileBytes(b.clone()) };
    if matches!(source, Source::Magnet(_)) { (ctx.report)(Progress { phase: Some("Finding peers for the magnet link".into()), ..Default::default() }); }
    let listed = match unless_stopped(ctx, s.add_torrent(add_src, Some(list))).await {
        Some(r) => r.map_err(|e| format!("{e:#}"))?,
        None => return Ok(None),
    };
    let AddTorrentResponse::ListOnly(meta) = listed else { return Err("Unexpected torrent response".into()) };
    if let Some(h) = lookup(meta.info_hash) { return Ok(Some(h)); }
    let file_count = meta.info.iter_file_details().count();
    let out = if file_count > 1 {
        folder.join(safe_name(&meta.info.name().map(|n| n.into_owned()).unwrap_or_else(|| meta.info_hash.as_string())))
    } else { folder.clone() };
    let only_files = selection.map(|v| v.into_iter().filter(|i| *i < file_count).collect::<Vec<_>>()).filter(|v| !v.is_empty());
    let limit = *ctx.speed_limit.lock();
    let opts = AddTorrentOptions {
        output_folder: Some(out.to_string_lossy().into_owned()),
        only_files,
        overwrite: true,
        initial_peers: Some(meta.seen_peers.clone()),
        ratelimits: librqbit::limits::LimitsConfig {
            download_bps: std::num::NonZeroU32::new(limit.min(u32::MAX as u64) as u32),
            upload_bps: None,
        },
        ..Default::default()
    };
    let resp = s.add_torrent(AddTorrent::TorrentFileBytes(meta.torrent_bytes.clone()), Some(opts)).await.map_err(|e| format!("{e:#}"))?;
    match resp {
        AddTorrentResponse::Added(_, h) | AddTorrentResponse::AlreadyManaged(_, h) => Ok(Some(h)),
        AddTorrentResponse::ListOnly(_) => Err("Unexpected torrent response".into()),
    }
}

/// Run a Torrent job (magnet, .torrent URL or local .torrent path). Report files/peers via ctx.report.
pub async fn run(ctx: TaskCtx) -> TaskResult {
    crate::engine::http::ensure_tls();
    super::torrent_net::set_settings(&ctx.settings);
    let s = session().await?;
    let url = if ctx.job.url.is_empty() { ctx.job.request.urls.first().cloned().unwrap_or_default() } else { ctx.job.url.clone() };
    let h = match add(&ctx, &s, &url).await? {
        Some(h) => h,
        None => return Err(stop_reason(&ctx)),
    };
    // Resumed: continue (and apply a selection the request carries).
    if let Some(sel) = ctx.job.request.torrent_files.clone() {
        let want: HashSet<usize> = sel.into_iter().collect();
        let have: Option<HashSet<usize>> = h.only_files().map(|v| v.into_iter().collect());
        if !want.is_empty() && have.as_ref() != Some(&want) { let _ = s.update_only_files(&h, &want).await; }
    }
    if h.is_paused() { s.unpause(&h).await.map_err(|e| format!("{e:#}"))?; }
    running().insert(ctx.job.id.clone(), h.clone());

    let result = loop {
        let p = progress_of(&h);
        let st = h.stats();
        (ctx.report)(p);
        if ctx.stopped() { break None; }
        if let Some(e) = st.error.clone() { break Some(Err(e)); }
        if st.finished && st.total_bytes > 0 && matches!(st.state, librqbit::TorrentStatsState::Live) {
            break Some(Ok(output_paths(&h)));
        }
        tokio::time::sleep(Duration::from_millis(700)).await;
    };
    running().remove(&ctx.job.id);
    let id = TorrentIdOrHash::Id(h.id());
    match result {
        None => {
            if ctx.cancel.load(std::sync::atomic::Ordering::Relaxed) {
                // Remove from the session, keep the files (the manager trashes them when asked).
                let _ = s.delete(id, false).await;
            } else {
                let _ = s.pause(&h).await;
            }
            Err(stop_reason(&ctx))
        }
        Some(Ok(paths)) => {
            if !ctx.settings.seed_after { let _ = s.delete(id, false).await; }
            Ok(paths)
        }
        Some(Err(e)) => { let _ = s.pause(&h).await; Err(e) }
    }
}

/// Change selected files of a running torrent job.
pub fn select_files(job_id: &str, indexes: Vec<usize>) {
    let Some(h) = running().get(job_id).cloned() else { return };
    let Some(rt) = RUNTIME.lock().clone().or_else(|| tokio::runtime::Handle::try_current().ok()) else { return };
    let set: HashSet<usize> = indexes.into_iter().collect();
    rt.spawn(async move {
        if let Ok(s) = session().await { let _ = s.update_only_files(&h, &set).await; }
    });
}

/// Stop seeding a finished torrent (removes it from the session, keeps the files). Returns true if it was there.
pub async fn stop_seeding(info_hash: &str) -> bool {
    let Ok(s) = session().await else { return false };
    let Ok(h) = Id20::from_str(info_hash) else { return false };
    s.delete(TorrentIdOrHash::Hash(h), false).await.is_ok()
}
