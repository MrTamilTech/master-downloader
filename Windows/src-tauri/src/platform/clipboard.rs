//! Clipboard text read/write + the link watcher. Windows: raw Win32 (no extra crate). macOS (dev): pbpaste/pbcopy.
use parking_lot::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// Text the app itself put on the clipboard (the watcher ignores it).
pub static SELF_COPY: Mutex<String> = Mutex::new(String::new());
pub static WATCH: AtomicBool = AtomicBool::new(false);

/// A copied text that is one http(s) or magnet link (nothing else around it).
pub fn as_link(text: &str) -> Option<String> {
    let t = text.trim();
    if t.is_empty() || t.len() > 4096 || t.chars().any(char::is_whitespace) {
        return None;
    }
    let l = t.to_ascii_lowercase();
    let ok = (l.starts_with("http://") || l.starts_with("https://")) && t.len() > 10 && t[8..].contains('.')
        || l.starts_with("magnet:?");
    ok.then(|| t.to_string())
}

/// Every link in a copied text, without repeats.
pub fn links_in(text: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    for l in text.split_whitespace().filter_map(as_link) {
        if !out.contains(&l) {
            out.push(l);
        }
    }
    out
}

pub fn copy(text: &str) -> Result<(), String> {
    *SELF_COPY.lock() = text.to_string();
    write_text(text)
}

/// Looks once a second while WATCH is on and calls `on_link` for each new copied link.
pub fn spawn_watcher(on_link: impl Fn(String) + Send + 'static) {
    std::thread::spawn(move || {
        let mut last_seq = change_count();
        let mut last_text = read_text().unwrap_or_default(); // never react to what was there before launch
        loop {
            std::thread::sleep(Duration::from_secs(1));
            if !WATCH.load(Ordering::Relaxed) {
                continue;
            }
            let seq = change_count();
            if seq != 0 && seq == last_seq {
                continue; // cheap check on Windows: nothing changed
            }
            last_seq = seq;
            if excluded() {
                continue; // password managers mark their copies
            }
            let Some(text) = read_text() else { continue };
            if text == last_text {
                continue;
            }
            last_text = text.clone();
            if text.trim() == SELF_COPY.lock().trim() {
                continue;
            }
            if let Some(url) = as_link(&text) {
                on_link(url);
            }
        }
    });
}

#[cfg(windows)]
mod imp {
    use windows_sys::Win32::System::DataExchange::*;
    use windows_sys::Win32::System::Memory::*;
    const CF_UNICODETEXT: u32 = 13;

    fn open() -> bool {
        for _ in 0..5 {
            if unsafe { OpenClipboard(std::ptr::null_mut()) } != 0 {
                return true;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        false
    }

    pub fn change_count() -> u64 {
        unsafe { GetClipboardSequenceNumber() as u64 }
    }

    pub fn excluded() -> bool {
        unsafe {
            ["ExcludeClipboardContentFromMonitorProcessing", "Clipboard Viewer Ignore"]
                .iter()
                .any(|n| {
                    let w: Vec<u16> = n.encode_utf16().chain(Some(0)).collect();
                    let f = RegisterClipboardFormatW(w.as_ptr());
                    f != 0 && IsClipboardFormatAvailable(f) != 0
                })
        }
    }

    pub fn read_text() -> Option<String> {
        unsafe {
            if IsClipboardFormatAvailable(CF_UNICODETEXT) == 0 || !open() {
                return None;
            }
            let mut out = None;
            let h = GetClipboardData(CF_UNICODETEXT);
            if !h.is_null() {
                let p = GlobalLock(h) as *const u16;
                if !p.is_null() {
                    let max = GlobalSize(h) / 2;
                    let mut n = 0;
                    while n < max && *p.add(n) != 0 {
                        n += 1;
                    }
                    out = Some(String::from_utf16_lossy(std::slice::from_raw_parts(p, n)));
                    GlobalUnlock(h);
                }
            }
            CloseClipboard();
            out
        }
    }

    pub fn write_text(text: &str) -> Result<(), String> {
        let w: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
        unsafe {
            if !open() {
                return Err("Clipboard is busy".into());
            }
            EmptyClipboard();
            let h = GlobalAlloc(GMEM_MOVEABLE, w.len() * 2);
            let ok = if h.is_null() {
                false
            } else {
                let p = GlobalLock(h) as *mut u16;
                if !p.is_null() {
                    std::ptr::copy_nonoverlapping(w.as_ptr(), p, w.len());
                    GlobalUnlock(h);
                }
                !SetClipboardData(CF_UNICODETEXT, h).is_null()
            };
            CloseClipboard();
            if ok { Ok(()) } else { Err("Could not copy".into()) }
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use std::io::Write;
    use std::process::{Command, Stdio};
    pub fn change_count() -> u64 { 0 }
    pub fn excluded() -> bool { false }
    pub fn read_text() -> Option<String> {
        let o = Command::new("pbpaste").stderr(Stdio::null()).output().ok()?;
        o.status.success().then(|| String::from_utf8_lossy(&o.stdout).into_owned())
    }
    pub fn write_text(text: &str) -> Result<(), String> {
        let mut c = Command::new("pbcopy").stdin(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
        c.stdin.take().unwrap().write_all(text.as_bytes()).map_err(|e| e.to_string())?;
        c.wait().map(|_| ()).map_err(|e| e.to_string())
    }
}

pub use imp::{change_count, excluded, read_text, write_text};

#[cfg(test)]
mod tests {
    use super::{as_link, links_in};
    #[test]
    fn links() {
        assert!(as_link(" https://youtu.be/abc ").is_some());
        assert!(as_link("magnet:?xt=urn:btih:abc").is_some());
        assert!(as_link("hello world").is_none());
        assert!(as_link("https://a.b/c d").is_none());
        assert!(as_link("ftp://x.y").is_none());
        assert_eq!(links_in("see https://a.com/1\r\nhttps://b.com/2 https://a.com/1"), ["https://a.com/1", "https://b.com/2"]);
    }
}
