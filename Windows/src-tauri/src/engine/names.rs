//! File names: sanitizing (Windows rules), Content-Disposition, URL names, no-overwrite " (2)" names.
use std::path::Path;

/// Suffix of a partial download (the final name + this).
pub const PART_EXT: &str = ".mdlpart";
/// Resume state next to the partial file.
pub const STATE_EXT: &str = ".mdlpart.json";

const RESERVED: [&str; 22] = [
    "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2",
    "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
];

/// A name that is safe on Windows (and the Mac): no path separators, no <>:"|?*, no control chars,
/// no trailing dots/spaces, not a reserved device name, at most ~200 chars.
pub fn sanitize(name: &str) -> String {
    let mut s: String = name
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '-',
            c if c.is_control() => ' ',
            c => c,
        })
        .collect();
    s = s.trim().trim_matches('.').trim().to_string();
    if s.is_empty() {
        s = "download".into();
    }
    let stem = s.split('.').next().unwrap_or("").to_ascii_uppercase();
    if RESERVED.contains(&stem.as_str()) {
        s = format!("_{s}");
    }
    if s.len() > 200 {
        // keep the extension when cutting
        let ext = Path::new(&s).extension().map(|e| e.to_string_lossy().to_string()).filter(|e| e.len() <= 12);
        let mut cut: String = s.chars().take(180).collect();
        if let Some(e) = ext {
            cut = format!("{}.{e}", cut.trim_end_matches('.'));
        }
        s = cut;
    }
    s
}

fn pct_decode(s: &str) -> String {
    percent_encoding::percent_decode_str(s).decode_utf8_lossy().into_owned()
}

/// Filename from Content-Disposition (RFC 6266, incl. filename*=UTF-8'').
pub fn from_content_disposition(header: Option<&str>) -> Option<String> {
    let h = header?;
    for part in h.split(';') {
        let p = part.trim();
        if p.len() > 10 && p[..10].eq_ignore_ascii_case("filename*=") {
            let mut v = p[10..].trim_matches('"').to_string();
            if let Some(i) = v.find("''") {
                v = v[i + 2..].to_string();
            }
            let d = pct_decode(&v);
            if !d.is_empty() {
                return Some(sanitize(&d));
            }
        }
    }
    for part in h.split(';') {
        let p = part.trim();
        if p.len() > 9 && p[..9].eq_ignore_ascii_case("filename=") {
            let v = p[9..].trim_matches(|c| c == '"' || c == ' ');
            if !v.is_empty() {
                return Some(sanitize(&pct_decode(v)));
            }
        }
    }
    None
}

/// Last path segment of a URL, decoded and sanitized.
pub fn from_url(url: &str) -> Option<String> {
    let u = reqwest::Url::parse(url).ok()?;
    let last = u.path_segments()?.filter(|s| !s.is_empty()).last()?.to_string();
    let d = pct_decode(&last);
    if d.trim().is_empty() {
        return None;
    }
    Some(sanitize(&d))
}

fn exists(folder: &Path, name: &str) -> bool {
    folder.join(name).exists() || folder.join(format!("{name}{PART_EXT}")).exists()
}

/// "a.zip" -> "a (2).zip" until neither the file nor its partial file exists.
pub fn unique(folder: &Path, name: &str) -> String {
    if !exists(folder, name) {
        return name.to_string();
    }
    let p = Path::new(name);
    let ext = p.extension().map(|e| e.to_string_lossy().to_string()).unwrap_or_default();
    let base = if ext.is_empty() { name.to_string() } else { name[..name.len() - ext.len() - 1].to_string() };
    let mut n = 2;
    loop {
        let c = if ext.is_empty() { format!("{base} ({n})") } else { format!("{base} ({n}).{ext}") };
        if !exists(folder, &c) {
            return c;
        }
        n += 1;
    }
}
