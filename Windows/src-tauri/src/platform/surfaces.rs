//! The two small windows: the tray panel (opens above the tray icon, closes when you click elsewhere) and the corner
//! card (bottom right, never takes focus). Both are created when first needed, shown only after the page has told us
//! its height, and destroyed after they have been hidden for a while, so they cost nothing in the background.
use super::*;

pub const PANEL_W: f64 = 392.0;
pub const CARD_W: f64 = 404.0;
const MARGIN: f64 = 12.0;
/// A hidden window is kept this long (opening it again is instant), then released.
const KEEP_HIDDEN: Duration = Duration::from_secs(120);
/// If the page never reports its height, show the window anyway.
const SHOW_ANYWAY: Duration = Duration::from_millis(2500);

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Area {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

#[derive(Default)]
pub struct Surfaces {
    anchor: Mutex<Option<Area>>,
    pub card_payload: Mutex<Option<Value>>,
    heights: Mutex<HashMap<&'static str, f64>>,
    /// Labels waiting for their page before they are shown.
    want: Mutex<HashSet<&'static str>>,
    /// Bumped on every show/hide, so an old release timer does nothing.
    turn: Mutex<HashMap<String, u64>>,
    panel_hidden_at: Mutex<Option<Instant>>,
    was_open_on_press: AtomicBool,
    hold: AtomicBool,
}

// ---------- placement (physical pixels) ----------

/// Panel: centred on the tray icon, inside the work area, on the side of the icon that has room.
pub fn panel_pos(icon: Option<Area>, work: Area, w: f64, h: f64, m: f64) -> (f64, f64) {
    let right = work.x + work.w - w - m;
    let bottom = work.y + work.h - h - m;
    let Some(i) = icon else { return (right, bottom.max(work.y)) };
    let x = (i.x + i.w / 2.0 - w / 2.0).min(right).max(work.x + m);
    let above = i.y + i.h / 2.0 > work.y + work.h / 2.0;
    let y = if above { bottom.max(work.y) } else { work.y + m };
    (x, y)
}

/// Card: bottom right of the work area (so above the taskbar).
pub fn card_pos(work: Area, w: f64, h: f64, m: f64) -> (f64, f64) {
    (work.x + work.w - w - m, (work.y + work.h - h - m).max(work.y))
}

fn monitor_at(app: &AppHandle, at: Option<(f64, f64)>) -> Option<tauri::Monitor> {
    let at = at.or_else(|| app.cursor_position().ok().map(|c| (c.x, c.y)));
    at.and_then(|(x, y)| app.monitor_from_point(x, y).ok().flatten()).or_else(|| app.primary_monitor().ok().flatten())
}

fn place(app: &AppHandle, label: &'static str) {
    let (Some(p), Some(w)) = (plat(app), app.get_webview_window(label)) else { return };
    let height = p.surf.heights.lock().get(label).copied().unwrap_or(if label == "panel" { 360.0 } else { 150.0 });
    let anchor = if label == "panel" { *p.surf.anchor.lock() } else { None };
    let Some(m) = monitor_at(app, anchor.map(|a| (a.x + a.w / 2.0, a.y + a.h / 2.0))) else { return };
    let (sf, wa) = (m.scale_factor(), m.work_area());
    let work = Area { x: wa.position.x as f64, y: wa.position.y as f64, w: wa.size.width as f64, h: wa.size.height as f64 };
    let width = if label == "panel" { PANEL_W } else { CARD_W } * sf;
    let height = (height * sf).min(work.h - 2.0 * MARGIN * sf);
    let (x, y) = if label == "panel" { panel_pos(anchor, work, width, height, MARGIN * sf) } else { card_pos(work, width, height, MARGIN * sf) };
    // position first: on a screen with another scale Windows resizes the window when it moves
    let _ = w.set_position(tauri::PhysicalPosition::new(x.round() as i32, y.round() as i32));
    let _ = w.set_size(tauri::PhysicalSize::new(width.round() as u32, height.round() as u32));
}

// ---------- windows ----------

fn ensure(app: &AppHandle, label: &'static str) -> bool {
    let _one = CREATE.lock();
    if app.get_webview_window(label).is_some() {
        return false;
    }
    let Some(p) = plat(app) else { return false };
    let (s, mock) = (p.settings.lock().clone(), p.mock);
    drop(p);
    let panel = label == "panel";
    let (page, title, w) = if panel { ("panel.html", "Master Downloader panel", PANEL_W) } else { ("card.html", "Master Downloader card", CARD_W) };
    let r = WebviewWindowBuilder::new(app, label, WebviewUrl::App(page.into()))
        .title(title)
        .inner_size(w, 200.0)
        .theme(theme_of(&s))
        .background_color(paper(app, &s))
        .decorations(false)
        .shadow(true) // Windows 11 draws the rounded corners and the edge
        .always_on_top(true)
        .skip_taskbar(true)
        .resizable(false)
        .maximizable(false)
        .minimizable(false)
        .visible(false)
        .focused(false)
        .focusable(panel)
        .accept_first_mouse(true)
        .initialization_script(mock_script(mock))
        .build();
    if let Err(e) = &r {
        eprintln!("{label}: {e}");
    }
    r.is_ok()
}

/// Ask for a window: a new page renders by itself, an existing one gets `event`. It is shown by `fit`.
fn request(app: &AppHandle, label: &'static str, event: &'static str, payload: Value) {
    let Some(p) = plat(app) else { return };
    p.surf.want.lock().insert(label);
    bump(app, label);
    drop(p);
    let a = app.clone();
    background(move || {
        if !ensure(&a, label) {
            let _ = a.emit_to(label, event, payload);
        }
        std::thread::sleep(SHOW_ANYWAY);
        show_if_wanted(&a, label);
    });
}

fn show_if_wanted(app: &AppHandle, label: &'static str) {
    let Some(p) = plat(app) else { return };
    if !p.surf.want.lock().remove(label) {
        return;
    }
    drop(p);
    let Some(w) = app.get_webview_window(label) else { return };
    place(app, label);
    if label == "panel" {
        let _ = w.show();
        let _ = w.set_focus();
    } else {
        show_no_activate(&w);
    }
}

/// The page is drawn and this tall: place the window, and show it if it was asked for.
pub fn fit(app: &AppHandle, label: &'static str, height: f64) {
    let Some(p) = plat(app) else { return };
    p.surf.heights.lock().insert(label, height.clamp(40.0, 900.0));
    let wanted = p.surf.want.lock().contains(label);
    drop(p);
    if wanted {
        show_if_wanted(app, label);
    } else if is_visible(app, label) {
        place(app, label);
    }
}

pub fn is_visible(app: &AppHandle, label: &str) -> bool {
    app.get_webview_window(label).and_then(|w| w.is_visible().ok()).unwrap_or(false)
}

/// Show without taking focus from the app the user is in.
fn show_no_activate(w: &WebviewWindow) {
    #[cfg(windows)]
    {
        use windows_sys::Win32::UI::WindowsAndMessaging::*;
        if let Ok(h) = w.hwnd() {
            let h = h.0 as windows_sys::Win32::Foundation::HWND;
            unsafe {
                ShowWindow(h, SW_SHOWNOACTIVATE);
                SetWindowPos(h, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            return;
        }
    }
    let _ = w.show();
}

fn hide(app: &AppHandle, label: &'static str) {
    let Some(p) = plat(app) else { return };
    p.surf.want.lock().remove(label);
    drop(p);
    let Some(w) = app.get_webview_window(label) else { return };
    // SW_HIDE directly: the card was shown behind tao's back, which may think it is hidden already
    #[cfg(windows)]
    if let Ok(h) = w.hwnd() {
        unsafe { windows_sys::Win32::UI::WindowsAndMessaging::ShowWindow(h.0 as windows_sys::Win32::Foundation::HWND, windows_sys::Win32::UI::WindowsAndMessaging::SW_HIDE) };
    }
    let _ = w.hide();
    release_later(app, label);
}

fn bump(app: &AppHandle, label: &str) -> u64 {
    let Some(p) = plat(app) else { return 0 };
    let mut t = p.surf.turn.lock();
    let n = t.entry(label.to_string()).or_insert(0);
    *n += 1;
    *n
}

/// The window is in use again: a running release timer no longer applies.
pub fn keep(app: &AppHandle, label: &str) {
    bump(app, label);
}

/// Destroys a window that stays hidden (frees its web page and memory).
pub fn release_later(app: &AppHandle, label: &'static str) {
    let turn = bump(app, label);
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(KEEP_HIDDEN).await;
        let _ = tauri::async_runtime::spawn_blocking(move || {
            let _one = CREATE.lock();
            let same = plat(&app).map_or(false, |p| p.surf.turn.lock().get(label) == Some(&turn));
            // the Add window belongs to the main one on Windows and would go with it
            let in_use = label == "main" && app.get_webview_window("add").is_some();
            if same && !in_use && !is_visible(&app, label) {
                if let Some(w) = app.get_webview_window(label) {
                    let _ = w.destroy();
                }
            }
        })
        .await;
    });
}

// ---------- panel ----------

pub fn open_panel(app: &AppHandle, icon: Option<Area>, hold: bool) {
    let Some(p) = plat(app) else { return };
    *p.surf.anchor.lock() = icon.or_else(|| tray_area(app));
    p.surf.hold.store(hold, Ordering::Relaxed);
    drop(p);
    push::wake(app, "panel");
    request(app, "panel", "panel-open", Value::Null);
}

pub fn hide_panel(app: &AppHandle) {
    let Some(p) = plat(app) else { return };
    *p.surf.panel_hidden_at.lock() = Some(Instant::now());
    drop(p);
    push::sleep(app, "panel");
    let _ = app.emit_to("panel", "panel-hide", ());
    hide(app, "panel");
}

/// Where the tray icon is (None when Windows does not say).
fn tray_area(app: &AppHandle) -> Option<Area> {
    area_of(app.tray_by_id("main")?.rect().ok()??)
}

pub fn area_of(r: tauri::Rect) -> Option<Area> {
    let (p, s) = (r.position.to_physical::<f64>(1.0), r.size.to_physical::<f64>(1.0));
    (s.width > 0.0).then_some(Area { x: p.x, y: p.y, w: s.width, h: s.height })
}

/// Left click on the tray icon. Pressing the button already takes focus from an open panel (which hides it),
/// so whether it was open is remembered on press and acted on at release.
pub fn tray_click(app: &AppHandle, icon: tauri::Rect, down: bool) {
    let Some(p) = plat(app) else { return };
    if down {
        let just_closed = p.surf.panel_hidden_at.lock().map_or(false, |t| t.elapsed() < Duration::from_millis(250));
        p.surf.was_open_on_press.store(just_closed || is_visible(app, "panel"), Ordering::Relaxed);
        return;
    }
    let was_open = p.surf.was_open_on_press.swap(false, Ordering::Relaxed);
    drop(p);
    if was_open {
        if is_visible(app, "panel") {
            hide_panel(app);
        }
    } else {
        open_panel(app, area_of(icon), false);
    }
}

/// The panel lost focus: close it, unless the focus only moved into its own web page.
pub fn panel_blur(app: &AppHandle) {
    if plat(app).map_or(true, |p| p.surf.hold.load(Ordering::Relaxed)) {
        return;
    }
    let app = app.clone();
    background(move || {
        std::thread::sleep(Duration::from_millis(100));
        if let Some(w) = app.get_webview_window("panel") {
            if w.is_visible().unwrap_or(false) && !in_front(&w) {
                hide_panel(&app);
            }
        }
    });
}

fn in_front(w: &WebviewWindow) -> bool {
    #[cfg(windows)]
    if let Ok(h) = w.hwnd() {
        return unsafe { windows_sys::Win32::UI::WindowsAndMessaging::GetForegroundWindow() } == h.0 as windows_sys::Win32::Foundation::HWND;
    }
    w.is_focused().unwrap_or(false)
}

// ---------- card ----------

/// payload: {mode: "link", url} | {mode: "flash", label?, title, ok}
pub fn show_card(app: &AppHandle, payload: Value) {
    let Some(p) = plat(app) else { return };
    if !p.settings.lock().island && payload["force"] != json!(true) {
        return;
    }
    *p.surf.card_payload.lock() = Some(payload.clone());
    drop(p);
    request(app, "card", "card", payload);
}

pub fn hide_card(app: &AppHandle) {
    if let Some(p) = plat(app) {
        *p.surf.card_payload.lock() = None;
    }
    hide(app, "card");
}

#[cfg(test)]
mod tests {
    use super::*;
    const WORK: Area = Area { x: 0.0, y: 0.0, w: 1920.0, h: 1032.0 }; // 48 px taskbar below

    fn icon(x: f64, y: f64) -> Option<Area> {
        Some(Area { x, y, w: 24.0, h: 24.0 })
    }

    #[test]
    fn panel_sits_above_the_taskbar() {
        assert_eq!(panel_pos(icon(1500.0, 1044.0), WORK, 392.0, 500.0, 12.0), (1316.0, 520.0));
        // near the right edge it stays inside
        assert_eq!(panel_pos(icon(1890.0, 1044.0), WORK, 392.0, 500.0, 12.0).0, 1516.0);
        // unknown icon: the corner
        assert_eq!(panel_pos(None, WORK, 392.0, 500.0, 12.0), (1516.0, 520.0));
    }

    #[test]
    fn panel_goes_below_a_taskbar_at_the_top() {
        let work = Area { y: 48.0, ..WORK };
        assert_eq!(panel_pos(icon(1500.0, 12.0), work, 392.0, 500.0, 12.0), (1316.0, 60.0));
    }

    #[test]
    fn second_screen_and_tall_content() {
        let work = Area { x: -1920.0, y: 0.0, w: 1920.0, h: 1032.0 };
        assert_eq!(card_pos(work, 404.0, 150.0, 12.0), (-416.0, 870.0));
        assert_eq!(card_pos(WORK, 404.0, 2000.0, 12.0).1, 0.0);
    }
}
