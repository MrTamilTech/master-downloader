//! Finds bundled tools: <install dir>\bin (Tauri resources), then data_dir()\bin, then PATH.
//!
//! ffmpeg / ffprobe / deno: the bundled copy always wins (a random ffmpeg on PATH broke clips in the Mac app
//! with "ffmpeg exited with code 251"). yt-dlp: the data_dir copy wins because it updates itself (`-U`),
//! then the bundled one.
use crate::model::data_dir;
use parking_lot::RwLock;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

static RESOURCE_DIR: RwLock<Option<PathBuf>> = RwLock::new(None);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tool { YtDlp, Ffmpeg, Ffprobe, Deno }

pub fn ytdlp() -> Option<PathBuf> { find(Tool::YtDlp) }
pub fn ffmpeg() -> Option<PathBuf> { find(Tool::Ffmpeg) }
pub fn deno() -> Option<PathBuf> { find(Tool::Deno) }
/// ffprobe, preferring the one next to the chosen ffmpeg (yt-dlp gets one `--ffmpeg-location` dir).
pub fn ffprobe() -> Option<PathBuf> {
    if let Some(ff) = ffmpeg() {
        let p = ff.with_file_name(exe("ffprobe"));
        if is_exec(&p) { return Some(p); }
    }
    find(Tool::Ffprobe)
}

/// Called once at startup by platform with the Tauri resource dir (contains bin/).
pub fn set_resource_dir(dir: PathBuf) { *RESOURCE_DIR.write() = Some(dir); }

pub fn resource_dir() -> Option<PathBuf> { RESOURCE_DIR.read().clone() }

/// "yt-dlp" -> "yt-dlp.exe" on Windows.
pub fn exe(name: &str) -> String {
    if cfg!(windows) { format!("{name}.exe") } else { name.to_string() }
}

fn find(tool: Tool) -> Option<PathBuf> {
    let bundled = resource_dir().map(|d| d.join("bin"));
    let data_bin = data_dir().join("bin");
    candidates(tool, bundled.as_deref(), &data_bin, std::env::var_os("PATH")).into_iter().find(|p| is_exec(p))
}

/// Every place a tool is looked for, best first. Pure (no file checks) so the order is testable.
pub fn candidates(tool: Tool, bundled_bin: Option<&Path>, data_bin: &Path, path_env: Option<OsString>) -> Vec<PathBuf> {
    let names: Vec<String> = match tool {
        Tool::YtDlp => {
            let mut v = vec![exe("yt-dlp")];
            if cfg!(target_os = "macos") { v.push("yt-dlp_macos".into()); }
            v
        }
        Tool::Ffmpeg => vec![exe("ffmpeg")],
        Tool::Ffprobe => vec![exe("ffprobe")],
        Tool::Deno => vec![exe("deno")],
    };
    let in_dir = |d: &Path| names.iter().map(|n| d.join(n)).collect::<Vec<_>>();
    let mut out = vec![];
    match tool {
        Tool::YtDlp => {
            out.extend(in_dir(data_bin));
            if let Some(b) = bundled_bin { out.extend(in_dir(b)); }
        }
        _ => {
            if let Some(b) = bundled_bin { out.extend(in_dir(b)); }
            out.extend(in_dir(data_bin));
        }
    }
    if cfg!(target_os = "macos") {
        out.extend(in_dir(Path::new("/opt/homebrew/bin")));
        out.extend(in_dir(Path::new("/usr/local/bin")));
    }
    if let Some(p) = path_env {
        for d in std::env::split_paths(&p) {
            if !d.as_os_str().is_empty() { out.extend(in_dir(&d)); }
        }
    }
    let mut seen = std::collections::HashSet::new();
    out.retain(|p| seen.insert(p.clone()));
    out
}

pub(crate) fn is_exec(p: &Path) -> bool {
    let Ok(m) = std::fs::metadata(p) else { return false };
    if !m.is_file() { return false; }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        m.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    { true }
}

/// A tokio Command for a tool: no console window on Windows, piped output, own process group on unix
/// (so a cancel can kill yt-dlp and the ffmpeg it started).
pub(crate) fn command(program: &Path) -> tokio::process::Command {
    let mut c = tokio::process::Command::new(program);
    c.stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .env("PYTHONIOENCODING", "utf-8")
        .env("PYTHONUTF8", "1")
        .kill_on_drop(true);
    #[cfg(windows)]
    {
        c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    #[cfg(unix)]
    {
        c.process_group(0);
    }
    c
}

/// Kill a process we started, with all its children (yt-dlp -> ffmpeg).
pub(crate) fn kill_tree(pid: u32) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("taskkill")
            .args(["/PID", &pid.to_string(), "/T", "/F"])
            .creation_flags(0x0800_0000)
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status();
    }
    #[cfg(unix)]
    unsafe {
        // Our children run in their own process group (pgid == pid), see `command`.
        libc::kill(-(pid as i32), libc::SIGKILL);
        libc::kill(pid as i32, libc::SIGKILL);
    }
}

/// Ask a process we started to stop cleanly (Ctrl+C), so yt-dlp/ffmpeg finish the file (live recordings).
pub(crate) fn interrupt(pid: u32) {
    #[cfg(unix)]
    unsafe {
        libc::kill(pid as i32, libc::SIGINT);
    }
    #[cfg(windows)]
    win_ctrl_c(pid);
}

/// The child has its own hidden console (CREATE_NO_WINDOW). Attach to it, send Ctrl+C to everything on it
/// (yt-dlp and its ffmpeg), detach. Our own process ignores Ctrl+C meanwhile.
#[cfg(windows)]
fn win_ctrl_c(pid: u32) {
    use windows_sys::Win32::System::Console::{AttachConsole, FreeConsole, GenerateConsoleCtrlEvent, SetConsoleCtrlHandler, CTRL_C_EVENT};
    static LOCK: parking_lot::Mutex<()> = parking_lot::Mutex::new(());
    let _g = LOCK.lock();
    unsafe {
        FreeConsole();
        if AttachConsole(pid) != 0 {
            SetConsoleCtrlHandler(None, 1);
            GenerateConsoleCtrlEvent(CTRL_C_EVENT, 0);
            std::thread::sleep(std::time::Duration::from_millis(300));
            FreeConsole();
            SetConsoleCtrlHandler(None, 0);
        }
    }
}

/// Downloads/updates yt-dlp into data_dir()\bin. Returns a short status line.
pub async fn update_ytdlp() -> Result<String, String> {
    crate::engine::http::ensure_tls();
    let bin = data_dir().join("bin");
    std::fs::create_dir_all(&bin).map_err(|e| e.to_string())?;
    let asset = if cfg!(windows) { "yt-dlp.exe" } else if cfg!(target_os = "macos") { "yt-dlp_macos" } else { "yt-dlp" };
    let dest = bin.join(asset);
    if is_exec(&dest) {
        let out = command(&dest).arg("-U").output().await.map_err(|e| e.to_string())?;
        let text = String::from_utf8_lossy(&out.stdout).to_string() + &String::from_utf8_lossy(&out.stderr);
        let last = text.lines().map(str::trim).filter(|l| !l.is_empty()).last().unwrap_or("").to_string();
        if !out.status.success() {
            return Err(if last.is_empty() { "yt-dlp update failed".into() } else { last.replace("ERROR: ", "") });
        }
        return Ok(if last.is_empty() { "yt-dlp is up to date".into() } else { last });
    }
    let url = format!("https://github.com/yt-dlp/yt-dlp/releases/latest/download/{asset}");
    let resp = reqwest::Client::builder()
        .user_agent(format!("MasterDownloader/{}", crate::model::VERSION))
        .build()
        .map_err(|e| e.to_string())?
        .get(&url)
        .send()
        .await
        .map_err(|e| format!("Couldn't download yt-dlp: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("Couldn't download yt-dlp (HTTP {})", resp.status().as_u16()));
    }
    let bytes = resp.bytes().await.map_err(|e| format!("Couldn't download yt-dlp: {e}"))?;
    if bytes.len() < 1_000_000 {
        return Err("Couldn't download yt-dlp (file too small)".into());
    }
    let tmp = bin.join(format!("{asset}.download"));
    std::fs::write(&tmp, &bytes).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755));
    }
    std::fs::rename(&tmp, &dest).map_err(|e| e.to_string())?;
    let v = command(&dest).arg("--version").output().await.map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).unwrap_or_default();
    Ok(format!("yt-dlp {v} installed").replace("  ", " "))
}
