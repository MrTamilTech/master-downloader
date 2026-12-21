//! Tauri commands used by ui/*.js. Manager methods are wrapped 1:1; the rest is window / OS glue.
use super::*;
use tauri_plugin_dialog::DialogExt;

// ---------- manager ----------

#[tauri::command]
fn jobs() -> Vec<Job> { manager().jobs() }
#[tauri::command]
fn job(id: String) -> Option<Job> { manager().job(&id) }
#[tauri::command]
async fn add(req: AddRequest) -> Result<Vec<Job>, String> {
    let m = manager();
    m.add(req).await
}
#[tauri::command]
async fn probe(url: String, referrer: Option<String>, cookies: Option<String>) -> Result<LinkInfo, String> {
    let m = manager();
    m.probe_as(&url, &AddRequest { referrer, cookies, ..Default::default() }).await
}
#[tauri::command]
fn pause(id: String) { manager().pause(&id) }
#[tauri::command]
fn resume(id: String) { manager().resume(&id) }
#[tauri::command]
fn retry(id: String) { manager().retry(&id) }
#[tauri::command]
fn remove(id: String, delete_files: bool) { manager().remove(&id, delete_files) }
#[tauri::command]
async fn refresh_link(id: String, url: String) -> Result<Job, String> {
    let m = manager();
    m.refresh_link(&id, &url).await
}
/// to: "up" | "down" | "next"
#[tauri::command]
fn move_in_queue(ids: Vec<String>, to: String) -> Result<(), String> {
    manager().move_in_queue(&ids, to.parse()?);
    Ok(())
}
/// Free bytes where new downloads go, or in the given folder.
#[tauri::command]
async fn disk_free(folder: Option<String>) -> Option<u64> {
    let f = folder.filter(|f| !f.is_empty()).unwrap_or_else(|| manager().settings().download_folder);
    tauri::async_runtime::spawn_blocking(move || crate::engine::disk::free(&f)).await.ok().flatten()
}
/// The web page a download came from.
#[tauri::command]
fn open_referrer(id: String) -> Result<(), String> {
    let page = manager().job(&id).and_then(|j| j.request.referrer).filter(|r| r.starts_with("https://") || r.starts_with("http://")).ok_or("The page is not known")?;
    tauri_plugin_opener::open_url(page, None::<&str>).map_err(|e| e.to_string())
}

// ---------- new version ----------

/// Looks now. None = this is the newest.
#[tauri::command]
async fn check_update(app: AppHandle) -> Result<Option<Release>, String> { look_for_update(&app, true).await }
/// The new version to tell about, unless its notice was closed.
#[tauri::command]
fn update_notice() -> Option<Release> { newer_release().filter(|r| flag_get("update_seen").as_str() != Some(&r.version)) }
#[tauri::command]
fn update_known() -> Option<Release> { newer_release() }
#[tauri::command]
fn close_update_notice() {
    if let Some(r) = newer_release() {
        flag_set("update_seen", json!(r.version));
    }
}
#[tauri::command]
fn open_release() -> Result<(), String> {
    let r = newer_release().ok_or("This is the newest version")?;
    tauri_plugin_opener::open_url(r.page, None::<&str>).map_err(|e| e.to_string())
}

/// Like remove(): a torrent that leaves the list stops sharing.
#[tauri::command]
async fn clear_finished(completed: bool, failed: bool) -> Vec<Job> {
    let gone = manager().clear_finished(completed, failed);
    let hashes: Vec<String> = gone.iter().filter_map(|j| j.torrent.as_ref()).map(|t| t.info_hash.clone()).filter(|h| !h.is_empty()).collect();
    if !hashes.is_empty() {
        tauri::async_runtime::spawn(async move {
            for h in hashes {
                crate::media::torrent::stop_seeding(&h).await;
            }
        });
    }
    gone
}
/// Which files of a running torrent to download (the engine reports the new choice with its next progress).
#[tauri::command]
fn select_files(id: String, indexes: Vec<usize>) -> Result<(), String> {
    if indexes.is_empty() {
        return Err("Keep at least one file".into());
    }
    crate::media::torrent::select_files(&id, indexes);
    Ok(())
}
#[tauri::command]
fn restore(jobs: Vec<Job>) { manager().restore(jobs) }
#[tauri::command]
fn pause_all() { manager().pause_all() }
#[tauri::command]
fn resume_all() { manager().resume_all() }
#[tauri::command]
fn networks() -> Vec<NetworkIface> { manager().networks() }
#[tauri::command]
fn get_settings(app: AppHandle) -> Settings { settings_of(&app) }

/// Saves everything; a shortcut that can't be registered keeps the old one and returns an error text.
#[tauri::command]
fn set_settings(app: AppHandle, settings: Settings) -> Result<Settings, String> {
    let r = apply_settings(&app, &settings);
    let saved = settings_of(&app); // hotkey reverted on failure
    manager().set_settings(saved.clone());
    r.map(|_| saved)
}

#[tauri::command]
async fn update_ytdlp() -> Result<String, String> {
    let r = crate::media::tools::update_ytdlp().await;
    if r.is_ok() {
        flag_set("ytdlp_checked_at", json!(now_ms()));
    }
    r
}

// ---------- OS ----------

#[tauri::command]
fn open_path(path: String) -> Result<(), String> {
    tauri_plugin_opener::open_path(&path, None::<&str>).map_err(|e| e.to_string())
}
#[tauri::command]
fn reveal_path(path: String) -> Result<(), String> {
    if std::path::Path::new(&path).exists() {
        tauri_plugin_opener::reveal_item_in_dir(&path).map_err(|e| e.to_string())
    } else {
        // file gone: open the folder it was in
        let dir = std::path::Path::new(&path).parent().map(|p| p.to_path_buf()).unwrap_or_default();
        tauri_plugin_opener::open_path(dir, None::<&str>).map_err(|e| e.to_string())
    }
}
#[tauri::command]
fn copy_text(text: String) -> Result<(), String> { clipboard::copy(&text) }
#[tauri::command]
fn clipboard_links() -> Vec<String> { clipboard::read_text().map(|t| clipboard::links_in(&t)).unwrap_or_default() }
#[tauri::command]
async fn pick_folder(app: AppHandle, start: Option<String>) -> Option<String> {
    let mut d = app.dialog().file().set_title("Choose a folder");
    if let Some(s) = start.filter(|s| !s.is_empty()) {
        d = d.set_directory(s);
    }
    d.blocking_pick_folder().and_then(|p| p.into_path().ok()).map(|p| p.to_string_lossy().into_owned())
}
#[tauri::command]
fn app_info(app: AppHandle) -> Value {
    let t = |p: Option<std::path::PathBuf>| p.map(show_path);
    json!({
        "name": APP_NAME,
        "version": VERSION,
        "data_dir": show_path(data_dir()),
        "api_port": running_api("port").and_then(|v| v.as_u64()).unwrap_or(api_port() as u64),
        "extension_dir": t(extension_dir(&app)),
        "ytdlp": t(crate::media::tools::ytdlp()),
        "ffmpeg": t(crate::media::tools::ffmpeg()),
        "hotkey_works": hotkey_works(&app),
        "os": std::env::consts::OS,
    })
}

/// A path for people: without the \\?\ prefix Windows adds to some of them.
fn show_path(p: std::path::PathBuf) -> String {
    let s = p.to_string_lossy();
    s.strip_prefix(r"\\?\").unwrap_or(&s).to_string()
}

/// One value of api.json, if this run wrote it (the port may differ from the default when that one was busy).
fn running_api(key: &str) -> Option<Value> {
    let v: Value = serde_json::from_slice(&std::fs::read(crate::engine::api::api_file()).ok()?).ok()?;
    (v["pid"].as_u64() == Some(std::process::id() as u64)).then(|| v[key].clone())
}

/// The browser extension that is installed next to the app.
fn extension_dir(app: &AppHandle) -> Option<std::path::PathBuf> {
    let d = app.path().resource_dir().ok()?.join("extension");
    d.join("manifest.json").exists().then_some(d)
}
#[tauri::command]
fn open_extension_dir(app: AppHandle) -> Result<(), String> {
    let d = extension_dir(&app).ok_or("The extension folder is missing. Install Master Downloader again.")?;
    tauri_plugin_opener::open_path(show_path(d), None::<&str>).map_err(|e| e.to_string())
}

/// Puts the local API token on the clipboard; the page never sees it.
#[tauri::command]
fn copy_api_token() -> Result<(), String> {
    let v = running_api("token").ok_or("The local API is not running. Restart Master Downloader and try again.")?;
    clipboard::copy(v.as_str().unwrap_or_default())
}

/// A .torrent file dropped on the window (the page only gets its content, not its path): keep a copy to download from.
#[tauri::command]
fn save_torrent(name: String, bytes: Vec<u8>) -> Result<String, String> {
    // bencoded dictionary: starts with "d", ends with "e"
    if bytes.len() > 20 << 20 || bytes.first() != Some(&b'd') || bytes.last() != Some(&b'e') {
        return Err(format!("{name} is not a torrent file"));
    }
    let dir = data_dir().join("torrents");
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let name = crate::engine::names::sanitize(&name);
    let stem = name.strip_suffix(".torrent").unwrap_or(&name);
    for n in 1..1000 {
        let p = dir.join(if n == 1 { format!("{stem}.torrent") } else { format!("{stem} ({n}).torrent") });
        match std::fs::read(&p) {
            Ok(have) if have == bytes => return Ok(p.to_string_lossy().into_owned()), // same torrent again
            Ok(_) => continue,
            Err(_) => {
                std::fs::write(&p, &bytes).map_err(|e| e.to_string())?;
                return Ok(p.to_string_lossy().into_owned());
            }
        }
    }
    Err("Could not save the torrent file".into())
}
#[tauri::command]
fn open_data_dir() -> Result<(), String> {
    tauri_plugin_opener::open_path(data_dir(), None::<&str>).map_err(|e| e.to_string())
}

// ---------- windows ----------

// Commands that may create a window are async: that keeps them off the main thread (see platform::background).

/// id: a download to open in the list.
#[tauri::command]
async fn show_main_window(app: AppHandle, id: Option<String>) {
    let existed = app.get_webview_window("main").is_some();
    if let (false, Some(p)) = (existed, plat(&app)) {
        *p.pending_show.lock() = id.clone(); // only a new page asks for it; kept otherwise, it would come up much later
    }
    show_main(&app);
    if let (true, Some(id)) = (existed, id) {
        let _ = app.emit_to("main", "show-job", id);
    }
}
/// The download a newly opened main window should show.
#[tauri::command]
fn take_pending_show(app: AppHandle) -> Option<String> { plat(&app).and_then(|p| p.pending_show.lock().take()) }
#[tauri::command]
async fn open_add_window(app: AppHandle, urls: Vec<String>, action: Option<String>) {
    open_add(&app, urls, action.as_deref().unwrap_or(""))
}
#[tauri::command]
fn take_pending_add(app: AppHandle) -> Vec<Value> { plat(&app).map(|p| std::mem::take(&mut *p.pending_add.lock())).unwrap_or_default() }
#[tauri::command]
async fn open_settings_window(app: AppHandle, section: Option<String>) { open_settings(&app, section.as_deref().unwrap_or("")) }
#[tauri::command]
fn open_downloads(app: AppHandle) { open_downloads_folder(&app) }
#[tauri::command]
fn quit_app(app: AppHandle) { request_quit(&app) }

// ---------- tray panel ----------

#[tauri::command]
fn panel_fit(app: AppHandle, height: f64) { surfaces::fit(&app, "panel", height) }
#[tauri::command]
fn panel_hide(app: AppHandle) { hide_panel(&app) }
#[tauri::command]
fn copied_links(app: AppHandle) -> Vec<String> { plat(&app).map(|p| p.copied.lock().iter().cloned().collect()).unwrap_or_default() }
#[tauri::command]
fn clear_copied_links(app: AppHandle) {
    if let Some(p) = plat(&app) {
        p.copied.lock().clear();
    }
}

// ---------- corner card ----------

#[tauri::command]
fn card_pending(app: AppHandle) -> Option<Value> { plat(&app).and_then(|p| p.surf.card_payload.lock().clone()) }
#[tauri::command]
fn card_fit(app: AppHandle, height: f64) { surfaces::fit(&app, "card", height) }
#[tauri::command]
fn card_hide(app: AppHandle) { hide_card(&app) }

/// Card buttons: "download" (default settings) | "audio" (settings audio format) | "clip" (opens Add).
#[tauri::command]
async fn card_action(app: AppHandle, action: String, url: String) -> Result<String, String> {
    if action == "clip" {
        hide_card(&app);
        open_add(&app, vec![url], "clip");
        return Ok(String::new());
    }
    let s = settings_of(&app);
    let req = AddRequest {
        urls: vec![url],
        audio_format: (action == "audio").then(|| s.audio_format.clone()),
        kind: (action == "audio").then_some(JobKind::Audio),
        ..Default::default()
    };
    let m = manager();
    let jobs = m.add(req).await?;
    Ok(jobs.first().map(title_of).unwrap_or_default())
}

pub fn handler() -> impl Fn(tauri::ipc::Invoke) -> bool + Send + Sync + 'static {
    tauri::generate_handler![
        jobs, job, add, probe, pause, resume, retry, remove, clear_finished, select_files, restore, pause_all, resume_all,
        refresh_link, move_in_queue, disk_free, open_referrer, check_update, update_notice, update_known, close_update_notice, open_release,
        networks, get_settings, set_settings, update_ytdlp,
        open_path, reveal_path, copy_text, clipboard_links, pick_folder, app_info, open_data_dir,
        open_extension_dir, copy_api_token, save_torrent,
        show_main_window, take_pending_show, open_add_window, take_pending_add, open_settings_window, open_downloads, quit_app,
        panel_fit, panel_hide, copied_links, clear_copied_links, card_pending, card_fit, card_hide, card_action
    ]
}

#[cfg(test)]
mod tests {
    use super::show_path;
    #[test]
    fn paths_for_people() {
        assert_eq!(show_path(r"\\?\C:\Apps\extension".into()), r"C:\Apps\extension");
        assert_eq!(show_path(r"C:\Apps".into()), r"C:\Apps");
    }
}
