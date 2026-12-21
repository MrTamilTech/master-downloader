//! Tauri app: windows, tray, close-to-tray, autostart, hotkey, clipboard watcher,
//! notifications, UI commands. The tray panel and the corner card are in surfaces.rs, updates to the pages in push.rs.
//! Notes: Windows/ARCHITECTURE.md.
pub mod clipboard;
pub mod commands;
pub mod push;
pub mod surfaces;

use crate::engine::{manager, update::Release};
use crate::model::*;
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};
use surfaces::{hide_card, hide_panel, open_panel, show_card, Surfaces};
use tauri::image::Image;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, Manager as _, RunEvent, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as _};
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons};
use tauri_plugin_global_shortcut::{GlobalShortcutExt, ShortcutState};
use tauri_plugin_notification::NotificationExt;

const DOUBLE_PRESS: Duration = Duration::from_millis(380);
/// Copied links remembered for the panel (in memory only).
const COPIED_MAX: usize = 10;

/// Platform state (looked up with try_state: events may arrive before setup is done).
pub struct Plat {
    pub mock: bool,
    pub settings: Mutex<Settings>,
    hotkey: Mutex<String>,
    /// What a window that is still loading has to show (its page takes it when it is ready).
    pub pending_add: Mutex<Vec<Value>>,
    pub pending_show: Mutex<Option<String>>,
    pub surf: Surfaces,
    pub push: push::Push,
    /// Newest first; empty again when the app quits.
    pub copied: Mutex<VecDeque<String>>,
    main_bounds: Mutex<Option<(tauri::PhysicalPosition<i32>, tauri::PhysicalSize<u32>, bool)>>,
    hotkey_seq: AtomicU64,
    last_press: Mutex<Option<Instant>>,
    failed_seen: Mutex<HashSet<String>>,
    speeds: Mutex<HashMap<String, f64>>,
    last_tooltip: Mutex<Instant>,
    tooltip: Mutex<String>,
}

struct TrayItems {
    open: MenuItem<tauri::Wry>,
}

pub fn plat(app: &AppHandle) -> Option<tauri::State<'_, Plat>> {
    app.try_state::<Plat>()
}

pub fn settings_of(app: &AppHandle) -> Settings {
    plat(app).map(|p| p.settings.lock().clone()).unwrap_or_else(|| manager().settings())
}

// ---------- small persisted flags (data_dir/platform.json) ----------

fn flags_path() -> std::path::PathBuf {
    data_dir().join("platform.json")
}
fn flag_get(k: &str) -> Value {
    std::fs::read_to_string(flags_path()).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok()).and_then(|v| v.get(k).cloned()).unwrap_or(Value::Null)
}
fn flag_set(k: &str, val: Value) {
    let mut v = std::fs::read_to_string(flags_path()).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok()).unwrap_or(json!({}));
    v[k] = val;
    let _ = std::fs::write(flags_path(), v.to_string());
}

// ---------- windows ----------

/// MASTERDL_MOCK=1 (or =light / =dark to force a theme) runs the UI on ui/mock.js data.
fn mock_script(mock: bool) -> String {
    if !mock {
        return String::new();
    }
    let theme = std::env::var("MASTERDL_MOCK").unwrap_or_default();
    let t = if theme == "light" || theme == "dark" { format!("window.__MD_MOCK_THEME = '{theme}';") } else { String::new() };
    format!("window.__MD_MOCK = true;{t}")
}

fn theme_of(s: &Settings) -> Option<tauri::Theme> {
    match s.theme.as_str() {
        "light" => Some(tauri::Theme::Light),
        "dark" => Some(tauri::Theme::Dark),
        _ => None,
    }
}

/// Runs `f` off the main thread. Windows are always created this way: WebView2 can't start while the main loop is busy
/// in a command or an event handler.
pub fn background(f: impl FnOnce() + Send + 'static) {
    std::thread::spawn(f);
}

/// Page colour for the moment before the page is drawn (same as --bg in ui/style.css).
fn paper(app: &AppHandle, s: &Settings) -> tauri::window::Color {
    let dark = match s.theme.as_str() {
        "light" => false,
        "dark" => true,
        _ => system_dark(app),
    };
    if dark { tauri::window::Color(0x17, 0x18, 0x1a, 255) } else { tauri::window::Color(255, 255, 255, 255) }
}

#[cfg(windows)]
fn system_dark(_app: &AppHandle) -> bool {
    use windows_sys::Win32::System::Registry::*;
    let w = |s: &str| s.encode_utf16().chain(Some(0)).collect::<Vec<u16>>();
    let (key, name) = (w("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), w("AppsUseLightTheme"));
    let (mut v, mut n) = (1u32, 4u32);
    let r = unsafe {
        RegGetValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr(), RRF_RT_REG_DWORD, std::ptr::null_mut(), &mut v as *mut u32 as *mut _, &mut n)
    };
    r == 0 && v == 0
}
#[cfg(not(windows))]
fn system_dark(app: &AppHandle) -> bool {
    app.webview_windows().values().next().and_then(|w| w.theme().ok()) == Some(tauri::Theme::Dark)
}

fn build_main(app: &AppHandle) -> tauri::Result<WebviewWindow> {
    let p = plat(app).unwrap();
    let s = p.settings.lock().clone();
    let w = WebviewWindowBuilder::new(app, "main", WebviewUrl::App("index.html".into()))
        .title(APP_NAME)
        .inner_size(860.0, 720.0)
        .min_inner_size(620.0, 440.0)
        .theme(theme_of(&s))
        .background_color(paper(app, &s))
        .disable_drag_drop_handler() // the page takes drops itself: on Windows that is the only way links can be dropped
        .initialization_script(mock_script(p.mock))
        .build()?;
    if let Some((pos, size, max)) = *p.main_bounds.lock() {
        let mid = (pos.x as f64 + size.width as f64 / 2.0, pos.y as f64 + size.height as f64 / 2.0);
        if app.monitor_from_point(mid.0, mid.1).ok().flatten().is_some() {
            let _ = w.set_position(pos);
            let _ = w.set_size(size);
        }
        if max {
            let _ = w.maximize();
        }
    }
    push::wake(app, "main");
    Ok(w)
}

/// One thread at a time creates or destroys windows. Never take this on the main thread: creating a window needs the main loop.
static CREATE: Mutex<()> = Mutex::new(());

/// Off the main thread only (see `background`).
pub fn show_main(app: &AppHandle) {
    let _one = CREATE.lock();
    surfaces::keep(app, "main");
    let w = match app.get_webview_window("main") {
        Some(w) => w,
        None => match build_main(app) {
            Ok(w) => w,
            Err(e) => {
                eprintln!("main window: {e}");
                return;
            }
        },
    };
    let _ = w.show();
    let _ = w.unminimize();
    let _ = w.set_focus();
    push::wake(app, "main");
}

/// Closing the main window: hidden at once, released after a while; it comes back where it was.
fn hide_main(app: &AppHandle) {
    if let (Some(w), Some(p)) = (app.get_webview_window("main"), plat(app)) {
        let max = w.is_maximized().unwrap_or(false);
        if let (Ok(pos), Ok(size)) = (w.outer_position(), w.inner_size()) {
            let mut b = p.main_bounds.lock();
            // maximized: keep the last normal size for when it is restored
            *b = match (max, *b) {
                (true, Some((op, os, _))) => Some((op, os, true)),
                (true, None) => None,
                _ => Some((pos, size, false)),
            };
        }
        let _ = w.hide();
    }
    push::sleep(app, "main");
    surfaces::release_later(app, "main");
}

/// Opens (or focuses) a secondary window; these are destroyed on close so they cost nothing in the background.
fn show_secondary(app: &AppHandle, label: &str, page: &str, title: &str, size: (f64, f64)) -> Option<WebviewWindow> {
    let _one = CREATE.lock();
    if let Some(w) = app.get_webview_window(label) {
        let _ = w.show();
        let _ = w.unminimize();
        let _ = w.set_focus();
        return Some(w);
    }
    let p = plat(app)?;
    let s = p.settings.lock().clone();
    let mut b = WebviewWindowBuilder::new(app, label, WebviewUrl::App(page.into()))
        .title(title)
        .inner_size(size.0, size.1)
        .min_inner_size(480.0, 380.0)
        .theme(theme_of(&s))
        .background_color(paper(app, &s))
        .center()
        .initialization_script(mock_script(p.mock));
    // Windows: the Add window is owned by the main window (stays above it, one taskbar button).
    if cfg!(windows) && label == "add" {
        if let Some(main) = app.get_webview_window("main").filter(|m| m.is_visible().unwrap_or(false)) {
            b = b.parent(&main).ok()?;
        }
    }
    b.build().ok()
}

/// section: a page of ui/settings.js ("browser", "copied"...) or "".
pub fn open_settings(app: &AppHandle, section: &str) {
    let existed = app.get_webview_window("settings").is_some();
    let page = if section.chars().all(|c| c.is_ascii_alphanumeric()) && !section.is_empty() { format!("settings.html#{section}") } else { "settings.html".into() };
    show_secondary(app, "settings", &page, "Master Downloader Settings", (820.0, 680.0));
    if existed && !section.is_empty() {
        let _ = app.emit_to("settings", "settings-go", section);
    }
}

/// Show the Add window, prefilled with `urls`. action: "" | "download" | "audio" | "clip".
pub fn open_add(app: &AppHandle, urls: Vec<String>, action: &str) {
    open_add_with(app, json!({ "urls": urls, "action": action }));
}

/// payload: {urls, action, title?, start_at?, referrer?, cookies?}
fn open_add_with(app: &AppHandle, payload: Value) {
    let existed = app.get_webview_window("add").is_some();
    let mut wait = !existed;
    if let Some(p) = plat(app) {
        let mut q = p.pending_add.lock();
        if !existed {
            q.clear(); // left over from a window that closed before it was ready
        }
        wait |= !q.is_empty();
        if wait {
            q.push(payload.clone());
        }
    }
    show_secondary(app, "add", "add.html", "Add downloads", (660.0, 620.0));
    if !wait {
        let _ = app.emit_to("add", "add-prefill", payload);
    }
}

/// Hotkey / tray "Add link…": main window + Add, prefilled with a copied link if there is one.
pub fn show_main_and_add(app: &AppHandle) {
    show_main(app);
    let urls: Vec<String> = clipboard::read_text().and_then(|t| clipboard::as_link(&t)).into_iter().collect();
    open_add(app, urls, "");
}

// ---------- hotkey ----------

fn normalize_hotkey(s: &str) -> String {
    s.replace(' ', "").replace('`', "Backquote")
}

fn on_hotkey(app: &AppHandle) {
    let Some(p) = plat(app) else { return };
    let now = Instant::now();
    let double = p.last_press.lock().map_or(false, |t| now.duration_since(t) < DOUBLE_PRESS);
    let seq = p.hotkey_seq.fetch_add(1, Ordering::SeqCst) + 1;
    if double {
        *p.last_press.lock() = None;
        drop(p);
        open_panel(app, None, false);
        return;
    }
    *p.last_press.lock() = Some(now);
    drop(p);
    let app = app.clone();
    background(move || {
        std::thread::sleep(DOUBLE_PRESS);
        if plat(&app).map_or(false, |p| p.hotkey_seq.load(Ordering::SeqCst) == seq) {
            show_main_and_add(&app);
        }
    });
}

fn register_hotkey(app: &AppHandle, hotkey: &str) -> Result<(), String> {
    let hk = normalize_hotkey(hotkey);
    if hk.is_empty() {
        return Ok(());
    }
    app.global_shortcut()
        .on_shortcut(hk.as_str(), |app, _sc, ev| {
            if ev.state() == ShortcutState::Pressed {
                on_hotkey(app);
            }
        })
        .map_err(|e| format!("Can't use the shortcut {hotkey}: {e}"))
}

/// Switch the global shortcut; on failure the old one stays and the error is returned.
fn apply_hotkey(app: &AppHandle, new: &str) -> Result<(), String> {
    let Some(p) = plat(app) else { return Err("not ready".into()) };
    let old = p.hotkey.lock().clone();
    if normalize_hotkey(&old) == normalize_hotkey(new) && !old.is_empty() {
        return Ok(());
    }
    drop(p);
    if !old.is_empty() {
        let _ = app.global_shortcut().unregister(normalize_hotkey(&old).as_str());
    }
    if let Err(e) = register_hotkey(app, new) {
        if !old.is_empty() && register_hotkey(app, &old).is_err() {
            if let Some(p) = plat(app) {
                p.hotkey.lock().clear();
            }
        }
        return Err(e);
    }
    if let Some(p) = plat(app) {
        *p.hotkey.lock() = new.to_string();
    }
    Ok(())
}

// ---------- settings side effects ----------

fn apply_autostart(app: &AppHandle, on: bool) {
    if cfg!(debug_assertions) {
        return; // never register dev builds to start with the OS
    }
    let al = app.autolaunch();
    let cur = al.is_enabled().unwrap_or(false);
    if on != cur {
        let _ = if on { al.enable() } else { al.disable() };
    }
}

/// Everything the platform does with settings. Returns a hotkey error (the rest is applied anyway).
pub fn apply_settings(app: &AppHandle, s: &Settings) -> Result<(), String> {
    let Some(p) = plat(app) else { return Ok(()) };
    let old = std::mem::replace(&mut *p.settings.lock(), s.clone());
    clipboard::WATCH.store(s.clipboard_watch, Ordering::Relaxed);
    drop(p);
    if old.start_at_login != s.start_at_login || old.theme.is_empty() {
        apply_autostart(app, s.start_at_login);
    }
    if old.theme != s.theme {
        for w in app.webview_windows().values() {
            let _ = w.set_theme(theme_of(s));
        }
    }
    let r = apply_hotkey(app, &s.hotkey);
    let (keep, r) = hotkey_to_keep(&old.hotkey, &s.hotkey, r);
    if let Some(p) = plat(app) {
        p.settings.lock().hotkey = keep.clone();
    }
    if let Some(t) = app.try_state::<TrayItems>() {
        let _ = t.open.set_text(open_label(&keep));
    }
    r
}

/// Which shortcut stays in the settings. One that was saved before stays even when it can't be registered now (another
/// app may hold it for a while), and saving other settings is then no error. A new one that fails gives way to the old one.
fn hotkey_to_keep(old: &str, new: &str, r: Result<(), String>) -> (String, Result<(), String>) {
    match r {
        Err(e) if old == new => {
            eprintln!("hotkey: {e}");
            (old.into(), Ok(()))
        }
        Err(e) => (old.into(), Err(e)),
        Ok(()) => (new.into(), Ok(())),
    }
}

/// False while the saved shortcut could not be registered.
pub fn hotkey_works(app: &AppHandle) -> bool {
    plat(app).map_or(true, |p| { let (want, have) = (p.settings.lock().hotkey.clone(), p.hotkey.lock().clone()); want == have })
}

// ---------- tray ----------

fn open_label(hotkey: &str) -> String {
    if hotkey.is_empty() { "Open Master Downloader".into() } else { format!("Open Master Downloader ({hotkey})") }
}

pub fn open_downloads_folder(app: &AppHandle) {
    let dir = settings_of(app).download_folder;
    let _ = std::fs::create_dir_all(&dir);
    let _ = tauri_plugin_opener::open_path(dir, None::<&str>);
}

fn build_tray(app: &AppHandle, s: &Settings) -> tauri::Result<()> {
    let open = MenuItem::with_id(app, "open", open_label(&s.hotkey), true, None::<&str>)?;
    let add = MenuItem::with_id(app, "add", "Add link…", true, None::<&str>)?;
    let pause = MenuItem::with_id(app, "pause_all", "Pause all", true, None::<&str>)?;
    let resume = MenuItem::with_id(app, "resume_all", "Resume all", true, None::<&str>)?;
    let folder = MenuItem::with_id(app, "folder", "Open downloads folder", true, None::<&str>)?;
    let settings = MenuItem::with_id(app, "settings", "Settings", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit Master Downloader", true, None::<&str>)?;
    let (s1, s2, s3) = (PredefinedMenuItem::separator(app)?, PredefinedMenuItem::separator(app)?, PredefinedMenuItem::separator(app)?);
    let menu = Menu::with_items(app, &[&open, &add, &s1, &pause, &resume, &s2, &folder, &settings, &s3, &quit])?;
    TrayIconBuilder::with_id("main")
        .icon(Image::from_bytes(include_bytes!("../../icons/32x32.png"))?)
        .tooltip(APP_NAME)
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, ev| {
            let a = app.clone();
            match ev.id().as_ref() {
                "open" => background(move || show_main(&a)),
                "add" => background(move || show_main_and_add(&a)),
                "pause_all" => manager().pause_all(),
                "resume_all" => manager().resume_all(),
                "folder" => open_downloads_folder(app),
                "settings" => background(move || open_settings(&a, "")),
                "quit" => request_quit(app),
                _ => {}
            }
        })
        .on_tray_icon_event(|tray, ev| {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state, rect, .. } = ev {
                surfaces::tray_click(tray.app_handle(), rect, button_state == MouseButtonState::Down);
            }
        })
        .build(app)?;
    app.manage(TrayItems { open });
    Ok(())
}

fn update_tooltip(app: &AppHandle, force: bool) {
    let Some(p) = plat(app) else { return };
    if !force && p.last_tooltip.lock().elapsed() < Duration::from_secs(1) {
        return;
    }
    *p.last_tooltip.lock() = Instant::now();
    let sp = p.speeds.lock();
    let n = sp.len();
    let total: f64 = sp.values().sum();
    drop(sp);
    let text = if n == 0 {
        format!("{APP_NAME}\nNothing running")
    } else {
        format!("{APP_NAME}\n{n} running, {}", fmt_speed(total))
    };
    if std::mem::replace(&mut *p.tooltip.lock(), text.clone()) == text {
        return;
    }
    if let Some(t) = app.tray_by_id("main") {
        let _ = t.set_tooltip(Some(text));
    }
}

/// Same units as ui/common.js and Windows Explorer (1 KB = 1024 bytes).
pub fn fmt_speed(bps: f64) -> String {
    let (mut v, mut u) = (bps.max(0.0) / 1024.0, "KB/s");
    for next in ["MB/s", "GB/s"] {
        if v < 1024.0 {
            break;
        }
        (v, u) = (v / 1024.0, next);
    }
    if v < 100.0 && v > 0.0 { format!("{v:.1} {u}") } else { format!("{v:.0} {u}") }
}

// ---------- quit ----------

fn active_count() -> usize {
    manager().jobs().iter().filter(|j| matches!(j.status, JobStatus::Active)).count()
}

pub fn request_quit(app: &AppHandle) {
    let n = active_count();
    if n == 0 {
        app.exit(0);
        return;
    }
    let app2 = app.clone();
    app.dialog()
        .message(format!("{n} download{} still running. Quit anyway? They will continue next time you open the app.", if n == 1 { " is" } else { "s are" }))
        .title("Quit Master Downloader")
        .buttons(MessageDialogButtons::OkCancelCustom("Quit".into(), "Keep downloading".into()))
        .show(move |ok| {
            if ok {
                app2.exit(0);
            }
        });
}

// ---------- notifications ----------

pub fn notify(app: &AppHandle, title: &str, body: &str) {
    let _ = app.notification().builder().title(title).body(body).show();
}

fn tray_hint_once(app: &AppHandle) {
    if flag_get("tray_hint_shown") == json!(true) {
        return;
    }
    flag_set("tray_hint_shown", json!(true));
    notify(app, "Still running in the tray", "Downloads keep going. Open the app or quit it from the tray icon. You can change this in Settings, Background.");
}

// ---------- engine events ----------

fn on_event(app: &AppHandle, ev: &Event) {
    let Some(p) = plat(app) else { return };
    match ev {
        Event::Job { job } => {
            push::job(app, job);
            {
                let mut sp = p.speeds.lock();
                if job.status == JobStatus::Active {
                    sp.insert(job.id.clone(), job.speed);
                } else {
                    sp.remove(&job.id);
                }
            }
            if job.status == JobStatus::Failed && p.failed_seen.lock().insert(job.id.clone()) {
                let s = p.settings.lock().clone();
                drop(p);
                if s.notifications {
                    notify(app, "Download failed", &format!("{}\n{}", title_of(job), job.error.clone().unwrap_or_default()));
                }
                update_tooltip(app, true);
                return;
            } else if job.status != JobStatus::Failed {
                p.failed_seen.lock().remove(&job.id);
            }
            drop(p);
            update_tooltip(app, job.status != JobStatus::Active);
        }
        Event::Removed { ids } => {
            push::removed(app, ids);
            let mut sp = p.speeds.lock();
            for id in ids {
                sp.remove(id);
            }
            drop(sp);
            drop(p);
            update_tooltip(app, true);
        }
        Event::Finished { job } => {
            let s = p.settings.lock().clone();
            p.speeds.lock().remove(&job.id);
            drop(p);
            if s.notifications {
                notify(app, "Download complete", &title_of(job));
            }
            // Windows shows notifications in the same corner: one message is enough
            if !s.notifications {
                show_card(app, json!({ "mode": "flash", "title": title_of(job), "ok": true }));
            }
            update_tooltip(app, true);
        }
        Event::Settings { settings } => {
            drop(p);
            let _ = app.emit("md-event", ev);
            let _ = apply_settings(app, settings);
        }
        Event::Open { request: r } => {
            drop(p);
            let urls: Vec<&String> = Some(&r.url).filter(|u| !u.is_empty()).into_iter().collect();
            let payload = json!({ "urls": urls, "action": r.action, "title": r.title, "start_at": r.start_at, "referrer": r.referrer, "cookies": r.cookies });
            let app2 = app.clone();
            background(move || {
                show_main(&app2);
                open_add_with(&app2, payload);
            });
        }
    }
}

pub fn title_of(j: &Job) -> String {
    if !j.title.is_empty() { j.title.clone() } else { j.url.clone() }
}

fn spawn_event_forwarder(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        let mut rx = manager().subscribe();
        loop {
            match rx.recv().await {
                Ok(ev) => on_event(&app, &ev),
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(_) => break,
            }
        }
    });
}

/// ffmpeg is not in the installer. Get it early, so the first video does not have to wait for it.
fn spawn_ffmpeg_check() {
    tauri::async_runtime::spawn(async {
        if let Err(e) = crate::media::tools::ensure_ffmpeg(|_| {}).await { eprintln!("{e}"); }
    });
}

/// yt-dlp: fetch it when missing; with auto-update, refresh at most once a day.
fn spawn_ytdlp_check(s: &Settings) {
    let missing = crate::media::tools::ytdlp().is_none();
    let last = flag_get("ytdlp_checked_at").as_i64().unwrap_or(0);
    let due = s.auto_update_ytdlp && now_ms() - last > 24 * 3600 * 1000;
    if !(missing || due) {
        return;
    }
    tauri::async_runtime::spawn(async move {
        if crate::media::tools::update_ytdlp().await.is_ok() {
            flag_set("ytdlp_checked_at", json!(now_ms()));
        }
    });
}

static NEWER: Mutex<Option<Release>> = Mutex::new(None);
fn newer_release() -> Option<Release> { NEWER.lock().clone() }

/// Asks GitHub which version is the newest and tells the windows. `asked`: someone pressed the button, so the notice comes back.
async fn look_for_update(app: &AppHandle, asked: bool) -> Result<Option<Release>, String> {
    let r = crate::engine::update::latest().await?;
    let new = crate::engine::update::is_newer(&r.version, VERSION).then_some(r);
    *NEWER.lock() = new.clone();
    if asked {
        flag_set("update_seen", Value::Null);
    }
    let _ = app.emit("update", ());
    Ok(new)
}

/// At the start and then once a day, unless it is turned off in Settings. A failure is not worth a word.
fn spawn_update_check(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(Duration::from_secs(10)).await; // the start belongs to the downloads
        loop {
            if manager().settings().check_updates {
                let _ = look_for_update(&app, false).await;
            }
            tokio::time::sleep(Duration::from_secs(24 * 3600)).await;
        }
    });
}

/// A link was copied somewhere: remember it for the panel and offer it in the corner.
fn on_copied_link(app: &AppHandle, url: String) {
    if let Some(p) = plat(app) {
        let mut c = p.copied.lock();
        c.retain(|u| *u != url);
        c.push_front(url.clone());
        c.truncate(COPIED_MAX);
    }
    show_card(app, json!({ "mode": "link", "url": url }));
    let _ = app.emit_to("panel", "copied", ());
}

/// Test hook: MASTERDL_TEST_CTL=<file>; lines "main", "hide main", "add [url]", "clip <url>", "settings [section]",
/// "card link <url>", "card flash", "hide card", "panel", "hide panel", "quit" trigger those actions.
fn spawn_test_hook(app: AppHandle) {
    let Ok(path) = std::env::var("MASTERDL_TEST_CTL") else { return };
    background(move || loop {
        std::thread::sleep(Duration::from_millis(150));
        let Ok(cmd) = std::fs::read_to_string(&path) else { continue };
        let _ = std::fs::remove_file(&path);
        for l in cmd.lines() {
            let a = &app;
            match l.split_whitespace().collect::<Vec<_>>().as_slice() {
                ["main"] => show_main(a),
                ["hide", "main"] => hide_main(a),
                ["add"] => open_add(a, vec![], ""),
                ["add", url, ..] => open_add(a, vec![url.to_string()], ""),
                ["clip", url] => open_add(a, vec![url.to_string()], "clip"),
                ["settings"] => open_settings(a, ""),
                ["settings", section] => open_settings(a, section),
                ["card", "link", url] => show_card(a, json!({ "mode": "link", "url": url, "force": true, "hold": true })),
                ["card", "flash"] => show_card(a, json!({ "mode": "flash", "title": "Big Buck Bunny 4K.mp4", "ok": true, "force": true, "hold": true })),
                ["hide", "card"] => hide_card(a),
                ["panel"] => open_panel(a, None, true),
                ["hide", "panel"] => hide_panel(a),
                ["quit"] => a.exit(0),
                _ => {}
            }
        }
    });
}

// ---------- run ----------

pub fn run() {
    let mock = std::env::var("MASTERDL_MOCK").map_or(false, |v| v != "0");
    let autostarted = std::env::args().any(|a| a == "--autostart");
    let mut b = tauri::Builder::default();
    // With MASTERDL_HOME set (tests) allow a second instance next to the real app.
    if std::env::var("MASTERDL_HOME").is_err() {
        b = b.plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            let a = app.clone();
            background(move || show_main(&a));
        }));
    }
    let app = b
        .plugin(tauri_plugin_global_shortcut::Builder::new().build())
        .plugin(tauri_plugin_autostart::init(MacosLauncher::LaunchAgent, Some(vec!["--autostart"])))
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .invoke_handler(commands::handler())
        .on_window_event(|window, event| {
            let app = window.app_handle();
            match (window.label(), event) {
                ("card", WindowEvent::CloseRequested { api, .. }) => {
                    api.prevent_close();
                    hide_card(app);
                }
                ("panel", WindowEvent::CloseRequested { api, .. }) => {
                    api.prevent_close();
                    hide_panel(app);
                }
                ("panel", WindowEvent::Focused(false)) => surfaces::panel_blur(app),
                ("main", WindowEvent::CloseRequested { api, .. }) => {
                    api.prevent_close();
                    if settings_of(app).close_to_tray {
                        hide_main(app);
                        tray_hint_once(app);
                    } else {
                        request_quit(app);
                    }
                }
                // a minimized window gets no updates
                ("main", WindowEvent::Resized(_)) => {
                    if window.is_minimized().unwrap_or(false) {
                        push::sleep(app, "main");
                    } else if window.is_visible().unwrap_or(false) {
                        push::wake(app, "main");
                    }
                }
                _ => {} // add / settings: really close (rebuilt on demand)
            }
        })
        .setup(move |app| {
            let handle = app.handle().clone();
            if let Ok(res) = app.path().resource_dir() {
                crate::media::tools::set_resource_dir(res);
            }
            // The manager spawns its queue + API server: create it inside the async runtime.
            let m = tauri::async_runtime::block_on(async { manager() });
            let mut s = m.settings();
            if let Ok(t @ ("light" | "dark")) = std::env::var("MASTERDL_MOCK").as_deref() {
                s.theme = t.to_string(); // mock screenshots: native title bars match the forced theme
            }
            let jobs = m.jobs();
            app.manage(Plat {
                mock,
                settings: Mutex::new(Settings { theme: String::new(), ..s.clone() }),
                hotkey: Mutex::new(String::new()),
                pending_add: Mutex::new(vec![]),
                pending_show: Mutex::new(None),
                surf: Surfaces::default(),
                push: push::Push::default(),
                copied: Mutex::new(VecDeque::new()),
                main_bounds: Mutex::new(None),
                hotkey_seq: AtomicU64::new(0),
                last_press: Mutex::new(None),
                failed_seen: Mutex::new(jobs.iter().filter(|j| j.status == JobStatus::Failed).map(|j| j.id.clone()).collect()),
                speeds: Mutex::new(jobs.iter().filter(|j| j.status == JobStatus::Active).map(|j| (j.id.clone(), j.speed)).collect()),
                last_tooltip: Mutex::new(Instant::now() - Duration::from_secs(5)),
                tooltip: Mutex::new(String::new()),
            });
            build_tray(&handle, &s)?;
            if let Err(e) = apply_settings(&handle, &s) {
                eprintln!("hotkey: {e}");
            }
            update_tooltip(&handle, true);
            // started quietly with Windows: no window (and no web page) until somebody asks for one
            if !(autostarted && s.start_minimized) {
                build_main(&handle)?;
            }
            spawn_event_forwarder(handle.clone());
            let h2 = handle.clone();
            clipboard::spawn_watcher(move |url| on_copied_link(&h2, url));
            spawn_ytdlp_check(&s);
            spawn_update_check(app.handle().clone());
            spawn_ffmpeg_check();
            spawn_test_hook(handle);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while starting Master Downloader");
    app.run(|app, ev| match ev {
        // Closing every window never quits: the app lives in the tray. Quit = app.exit(code).
        RunEvent::ExitRequested { code: None, api, .. } => api.prevent_exit(),
        // keep the last second of progress
        RunEvent::Exit => {
            if let Some(m) = crate::engine::manager::existing() {
                m.save_now();
            }
        }
        #[cfg(target_os = "macos")]
        RunEvent::Reopen { .. } => {
            let a = app.clone();
            background(move || show_main(&a));
        }
        _ => {
            let _ = app;
        }
    });
}

#[cfg(test)]
mod tests {
    use super::{fmt_speed, hotkey_to_keep};
    #[test]
    fn saved_hotkey_survives_a_failed_start() {
        let no = || Err("taken".to_string());
        assert_eq!(hotkey_to_keep("Ctrl+Alt+D", "Ctrl+Alt+D", no()), ("Ctrl+Alt+D".into(), Ok(())));
        assert_eq!(hotkey_to_keep("Ctrl+Alt+D", "Ctrl+Alt+K", no()), ("Ctrl+Alt+D".into(), no()));
        assert_eq!(hotkey_to_keep("Ctrl+Alt+D", "Ctrl+Alt+K", Ok(())), ("Ctrl+Alt+K".into(), Ok(())));
        assert_eq!(hotkey_to_keep("Ctrl+Alt+D", "", Ok(())), ("".into(), Ok(())));
    }
    #[test]
    fn speeds() {
        assert_eq!(fmt_speed(0.0), "0 KB/s");
        assert_eq!(fmt_speed(512.0 * 1024.0), "512 KB/s");
        assert_eq!(fmt_speed(11.9 * 1048576.0), "11.9 MB/s");
        assert_eq!(fmt_speed(2.0 * 1073741824.0), "2.0 GB/s");
    }
}
