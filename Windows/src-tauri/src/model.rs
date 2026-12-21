//! Types shared by the engine, media, platform and UI. Add fields only with `#[serde(default)]`; never rename.
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

pub const APP_NAME: &str = "Master Downloader";
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

// ---------- paths ----------

/// %APPDATA%\Master Downloader on Windows. Elsewhere (dev runs on the Mac) "Master Downloader Win",
/// so it never touches the Mac app's data. `MASTERDL_HOME` overrides (tests use a temp dir).
pub fn data_dir() -> PathBuf {
    let d = if let Ok(h) = std::env::var("MASTERDL_HOME") {
        PathBuf::from(h)
    } else {
        let base = dirs::data_dir().unwrap_or_else(std::env::temp_dir);
        if cfg!(windows) { base.join(APP_NAME) } else { base.join("Master Downloader Win") }
    };
    let _ = std::fs::create_dir_all(&d);
    d
}

/// Local API port: 47913 on Windows (same as the Mac app, so the Chrome extension works unchanged).
/// Dev runs elsewhere use 47923 so they don't clash with the Mac app. `MASTERDL_PORT` overrides.
pub fn api_port() -> u16 {
    std::env::var("MASTERDL_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(if cfg!(windows) { 47913 } else { 47923 })
}

pub fn default_download_folder() -> String {
    dirs::download_dir().unwrap_or_else(|| dirs::home_dir().unwrap_or_default().join("Downloads")).to_string_lossy().into_owned()
}

// ---------- jobs ----------

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum JobKind { File, Video, Audio, Torrent }

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum JobStatus { Queued, Active, Paused, Completed, Failed, Canceled, Seeding }

impl JobStatus {
    pub fn is_active(self) -> bool { matches!(self, JobStatus::Active) }
    pub fn is_finished(self) -> bool { matches!(self, JobStatus::Completed | JobStatus::Failed | JobStatus::Canceled | JobStatus::Seeding) }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
pub struct ClipRange {
    pub start: f64,
    #[serde(default)] pub end: Option<f64>,
    #[serde(default)] pub name: Option<String>,
}

/// What the user (UI, API, extension) asks for. One request may hold many URLs.
#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct AddRequest {
    pub urls: Vec<String>,
    /// None = decide automatically.
    pub kind: Option<JobKind>,
    /// None = settings folder (+ type subfolder when auto folders is on).
    pub folder: Option<String>,
    pub filename: Option<String>,
    /// false = add paused.
    pub start: Option<bool>,
    pub referrer: Option<String>,
    pub cookies: Option<String>,
    pub user_agent: Option<String>,
    // video
    pub quality: Option<String>,       // "best" | "2160" | "1080" | ...
    pub container: Option<String>,     // "mp4" | "mkv" | "webm" | "any"
    pub audio_format: Option<String>,  // set => audio only: mp3 | m4a | opus | wav | flac
    /// Sound language of a video that has several ("hi"); None = the original.
    pub audio_language: Option<String>,
    pub format_id: Option<String>,
    pub clips: Vec<ClipRange>,
    pub precise_cut: Option<bool>,
    pub playlist_items: Option<String>, // "1-5,8"; set => playlist
    pub subtitles: Option<bool>,
    pub live_from_start: Option<bool>,
    // torrent
    pub torrent_files: Option<Vec<usize>>, // selected file indexes; None = all
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct TorrentFile { pub index: usize, pub path: String, pub size: u64, pub selected: bool, pub done: u64 }

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct TorrentInfo {
    pub info_hash: String,
    pub files: Vec<TorrentFile>,
    pub peers: u32,
    pub upload_speed: f64,
    pub uploaded: u64,
}

/// One network's part of a download.
#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
#[serde(default)]
pub struct NetworkShare {
    pub bytes: u64,
    /// bytes/s
    pub speed: f64,
    /// connections open now
    pub streams: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default)]
pub struct Job {
    pub id: String,
    pub url: String,
    pub kind: JobKind,
    pub status: JobStatus,
    pub title: String,
    pub site: Option<String>,
    pub thumbnail: Option<String>,
    pub folder: String,
    /// Every file this job produced (clips => several). First = main file.
    pub output_paths: Vec<String>,
    pub downloaded: u64,
    pub total: Option<u64>,
    /// bytes/s
    pub speed: f64,
    pub eta: Option<f64>,
    /// "Downloading", "Merging", "Cutting clip"...
    pub phase: Option<String>,
    pub error: Option<String>,
    /// unix ms
    pub created_at: i64,
    pub finished_at: Option<i64>,
    /// Place among the waiting downloads once someone moved it (see engine::queue); else created_at counts.
    pub queue_order: Option<f64>,
    /// bytes per network name (multi-network files)
    pub per_network: Vec<(String, u64)>,
    /// The same with speed and connections, in the Mac app's shape (the extension and the CLI read it).
    pub networks: BTreeMap<String, NetworkShare>,
    pub torrent: Option<TorrentInfo>,
    /// The single-URL request this job came from (used by retry).
    pub request: AddRequest,
}

impl Default for Job {
    fn default() -> Self {
        Job {
            id: uuid::Uuid::new_v4().simple().to_string()[..8].to_uppercase(),
            url: String::new(), kind: JobKind::File, status: JobStatus::Queued, title: String::new(),
            site: None, thumbnail: None, folder: String::new(), output_paths: vec![], downloaded: 0, total: None,
            speed: 0.0, eta: None, phase: None, error: None, created_at: now_ms(), finished_at: None, queue_order: None,
            per_network: vec![], networks: BTreeMap::new(), torrent: None, request: AddRequest::default(),
        }
    }
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// What a link is (probe result).
#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct LinkInfo {
    pub url: String,
    pub kind: Option<JobKind>,
    pub title: Option<String>,
    pub site: Option<String>,
    pub thumbnail: Option<String>,
    pub duration: Option<f64>,
    pub filesize: Option<u64>,
    pub filename: Option<String>,
    pub heights: Vec<u32>,
    pub is_playlist: bool,
    pub playlist_count: Option<u32>,
    pub is_live: bool,
    /// Languages the video has sound in, the original first.
    pub audio_languages: Vec<AudioLanguage>,
    /// About how many bytes a video takes with its sound, for each height the site gives sizes for; tallest first.
    pub sizes: Vec<VideoSize>,
    /// Bytes of the sound alone.
    pub audio_size: Option<u64>,
    pub error: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
pub struct AudioLanguage { pub code: String, pub original: bool }

/// mp4 = what is saved when MP4 is chosen, which prefers H.264.
#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
pub struct VideoSize { pub height: u32, pub any: u64, pub mp4: u64 }

// ---------- settings ----------

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub download_folder: String,
    /// Videos/Music/Torrents/Software/... subfolders.
    pub auto_folders: bool,
    pub max_active: u32,
    /// Connections per file download.
    pub connections: u32,
    /// 0 = unlimited (KB/s)
    pub speed_limit_kbps: u64,
    /// Network names the user switched off.
    pub disabled_networks: Vec<String>,
    pub use_all_networks: bool,
    // background / window behaviour
    pub close_to_tray: bool,
    pub start_at_login: bool,
    pub start_minimized: bool,
    /// Look on GitHub once a day whether a newer version is out.
    pub check_updates: bool,
    pub notifications: bool,
    // quick access
    pub clipboard_watch: bool,
    /// The corner card for copied links and finished downloads (older name kept in the settings file).
    pub island: bool,
    pub hotkey: String,
    // video defaults
    pub quality: String,
    pub container: String,
    pub precise_cut: bool,
    pub audio_format: String,
    pub auto_update_ytdlp: bool,
    // torrents
    pub seed_after: bool,
    pub theme: String, // "system" | "light" | "dark"
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            download_folder: default_download_folder(), auto_folders: true, max_active: 3, connections: 8,
            speed_limit_kbps: 0, disabled_networks: vec![], use_all_networks: true,
            close_to_tray: true, start_at_login: true, start_minimized: false, check_updates: true, notifications: true,
            clipboard_watch: true, island: true, hotkey: "Ctrl+Alt+D".into(),
            quality: "best".into(), container: "mp4".into(), precise_cut: true, audio_format: "mp3".into(),
            auto_update_ytdlp: true, seed_after: false, theme: "system".into(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct NetworkIface {
    pub name: String,
    pub display_name: String,
    /// "ethernet" | "wifi" | "other"
    pub kind: String,
    pub addresses: Vec<String>,
    pub enabled: bool,
}

// ---------- events (engine -> UI) ----------

#[derive(Clone, Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    /// A job was added or changed (progress, status...).
    Job { job: Job },
    Removed { ids: Vec<String> },
    Settings { settings: Settings },
    /// A job just finished successfully (for notifications and the corner card).
    Finished { job: Job },
    /// Somebody (extension, CLI) asked the app to show the Add window for a link.
    Open { request: OpenRequest },
}

/// A link for the Add window, with what the browser knows about it.
#[derive(Clone, Serialize, Default)]
pub struct OpenRequest {
    pub url: String,
    /// "add" | "clip" | "audio"
    pub action: String,
    pub title: Option<String>,
    /// Where the clip starts (seconds).
    pub start_at: Option<f64>,
    pub referrer: Option<String>,
    pub cookies: Option<String>,
}

/// Cookies sign people in: they must not end up in a log.
impl std::fmt::Debug for OpenRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenRequest").field("url", &self.url).field("action", &self.action).field("start_at", &self.start_at).finish_non_exhaustive()
    }
}

// ---------- task context (engine <-> media) ----------

#[derive(Clone, Debug, Default)]
pub struct Progress {
    pub downloaded: u64,
    pub total: Option<u64>,
    pub speed: f64,
    pub eta: Option<f64>,
    pub phase: Option<String>,
    pub title: Option<String>,
    pub thumbnail: Option<String>,
    pub output_paths: Option<Vec<String>>,
    pub torrent: Option<TorrentInfo>,
    pub per_network: Option<Vec<(String, u64)>>,
    pub networks: Option<BTreeMap<String, NetworkShare>>,
}

/// Handed by the manager to whichever engine runs a job.
#[derive(Clone)]
pub struct TaskCtx {
    pub job: Job,
    pub cancel: Arc<AtomicBool>,
    /// true = stop because the user paused (keep partial files), false = cancel/remove.
    pub pause: Arc<AtomicBool>,
    pub report: Arc<dyn Fn(Progress) + Send + Sync>,
    pub settings: Settings,
    /// Live speed limit for this job in bytes/s (0 = none); the manager may change it.
    pub speed_limit: Arc<Mutex<u64>>,
}

impl TaskCtx {
    pub fn stopped(&self) -> bool { self.cancel.load(Ordering::Relaxed) || self.pause.load(Ordering::Relaxed) }
}

/// Result of running a job. Ok(paths) = completed with these files. Err = failed with a readable message.
pub type TaskResult = Result<Vec<String>, String>;
