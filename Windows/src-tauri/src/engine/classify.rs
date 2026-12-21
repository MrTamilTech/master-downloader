//! What a link is: media host lists, file extensions, batch patterns, type folders.
use crate::model::{JobKind, Settings};
use std::path::PathBuf;

/// Sites where the link is a page and the media must come from yt-dlp (same list as the Mac app, Links.mediaHosts).
pub const MEDIA_HOSTS: &[&str] = &[
    "youtube.com", "youtu.be", "music.youtube.com", "m.youtube.com", "youtube-nocookie.com",
    "instagram.com", "pinterest.com", "pin.it", "in.pinterest.com", "x.com", "twitter.com", "tiktok.com",
    "facebook.com", "fb.watch", "vimeo.com", "dailymotion.com", "reddit.com", "v.redd.it", "twitch.tv",
    "soundcloud.com", "bandcamp.com", "threads.net", "threads.com", "linkedin.com", "bilibili.com", "rumble.com",
    "streamable.com", "kick.com", "snapchat.com", "tumblr.com", "imgur.com", "9gag.com", "ted.com",
    "vk.com", "ok.ru", "mixcloud.com", "loom.com", "drive.google.com", "archive.org", "bsky.app",
    "hotstar.com", "jiocinema.com", "sharechat.com", "mxplayer.in", "zee5.com", "sonyliv.com",
];

const FILE_EXTENSIONS: &[&str] = &[
    "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "dmg", "pkg", "iso", "img", "exe", "msi", "apk", "ipa",
    "deb", "rpm", "pdf", "epub", "mp3", "flac", "wav", "m4a", "aac", "ogg", "mp4", "mkv", "mov", "avi", "webm", "m4v",
    "jpg", "jpeg", "png", "gif", "webp", "psd", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "bin", "torrent",
    "safetensors", "gguf", "ckpt", "pt", "onnx", "whl", "jar",
];

/// (folder name, extensions). Order matters: first match wins.
const CATEGORIES: &[(&str, &[&str])] = &[
    ("Videos", &["mp4", "mkv", "webm", "mov", "avi", "m4v", "flv", "wmv", "ts", "m3u8"]),
    ("Music", &["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "alac"]),
    ("Software", &["dmg", "pkg", "app", "exe", "msi", "iso", "img", "apk", "ipa", "deb", "rpm", "appx", "msix"]),
    ("Archives", &["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"]),
    ("Documents", &["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "epub", "csv", "md", "rtf", "odt"]),
    ("Images", &["jpg", "jpeg", "png", "gif", "webp", "heic", "svg", "tiff", "bmp", "raw", "psd"]),
];

pub fn host(url: &str) -> Option<String> {
    let u = reqwest::Url::parse(url).ok()?;
    let h = u.host_str()?.to_ascii_lowercase();
    Some(h.strip_prefix("www.").unwrap_or(&h).to_string())
}

pub fn is_magnet(s: &str) -> bool {
    s.len() >= 8 && s[..8].eq_ignore_ascii_case("magnet:?")
}

fn path_ext(url: &str) -> String {
    let path = match reqwest::Url::parse(url) {
        Ok(u) if u.scheme() == "http" || u.scheme() == "https" || u.scheme() == "ftp" => u.path().to_string(),
        _ => url.to_string(), // local path
    };
    let last = path.rsplit(['/', '\\']).next().unwrap_or("");
    match last.rfind('.') {
        Some(i) => last[i + 1..].to_ascii_lowercase(),
        None => String::new(),
    }
}

/// A file on this computer rather than a link ("C:\\a.torrent", "\\\\server\\a.torrent", "/a.torrent", "file:///a.torrent").
pub fn is_local_path(s: &str) -> bool {
    let b = s.as_bytes();
    s.starts_with('/') || s.starts_with('\\') || s.starts_with('~') || s.to_ascii_lowercase().starts_with("file:")
        || (b.len() > 2 && b[0].is_ascii_alphabetic() && b[1] == b':' && (b[2] == b'\\' || b[2] == b'/'))
}

/// magnet: links, .torrent URLs and local .torrent files.
pub fn is_torrent(s: &str) -> bool {
    is_magnet(s) || path_ext(s) == "torrent"
}

pub fn is_media_host(url: &str) -> bool {
    let Some(h) = host(url) else { return false };
    MEDIA_HOSTS.iter().any(|m| h == *m || h.ends_with(&format!(".{m}")))
}

pub fn looks_like_media_page(url: &str) -> bool {
    if is_media_host(url) {
        return true;
    }
    let l = url.to_ascii_lowercase();
    l.contains(".m3u8") || l.contains(".mpd")
}

pub fn looks_like_file(url: &str) -> bool {
    FILE_EXTENSIONS.contains(&path_ext(url).as_str())
}

/// Hosts that must never be pinned to a network interface (tests, LAN-local servers on this PC).
pub fn is_local_host(url: &str) -> bool {
    match host(url) {
        Some(h) => h == "localhost" || h.ends_with(".localhost") || h.starts_with("127.") || h == "[::1]" || h == "::1",
        None => true,
    }
}

/// Category folder for a file name and kind ("Other" when nothing matches).
pub fn category(name: &str, kind: JobKind) -> &'static str {
    match kind {
        JobKind::Torrent => return "Torrents",
        JobKind::Audio => return "Music",
        JobKind::Video => return "Videos",
        JobKind::File => {}
    }
    let ext = path_ext(name);
    CATEGORIES.iter().find(|(_, exts)| exts.contains(&ext.as_str())).map(|(n, _)| *n).unwrap_or("Other")
}

/// Download folder for a job: settings folder + type subfolder when auto folders is on.
pub fn folder_for(s: &Settings, name: &str, kind: JobKind) -> PathBuf {
    let base = PathBuf::from(&s.download_folder);
    if s.auto_folders { base.join(category(name, kind)) } else { base }
}

/// Expands "file[001-120].zip" and "img[a-f].png" batch patterns (several brackets multiply).
pub fn expand_pattern(s: &str) -> Vec<String> {
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'[' {
            if let Some(close) = s[i..].find(']').map(|c| c + i) {
                let inner = &s[i + 1..close];
                if let Some((lo, hi)) = inner.split_once('-') {
                    let values: Vec<String> = if !lo.is_empty()
                        && !hi.is_empty()
                        && lo.bytes().all(|c| c.is_ascii_digit())
                        && hi.bytes().all(|c| c.is_ascii_digit())
                    {
                        match (lo.parse::<u64>(), hi.parse::<u64>()) {
                            (Ok(a), Ok(z)) if z >= a && z - a < 10000 => {
                                let w = lo.len();
                                (a..=z).map(|n| format!("{n:0w$}")).collect()
                            }
                            _ => vec![],
                        }
                    } else if lo.len() == 1 && hi.len() == 1 {
                        let (a, z) = (lo.as_bytes()[0], hi.as_bytes()[0]);
                        if a.is_ascii_lowercase() && z.is_ascii_lowercase() && z >= a {
                            (a..=z).map(|c| (c as char).to_string()).collect()
                        } else {
                            vec![]
                        }
                    } else {
                        vec![]
                    };
                    if !values.is_empty() {
                        let (head, tail) = (&s[..i], &s[close + 1..]);
                        return values.iter().flat_map(|v| expand_pattern(&format!("{head}{v}{tail}"))).collect();
                    }
                }
            }
        }
        i += 1;
    }
    vec![s.to_string()]
}

/// Display name of a magnet (dn=).
pub fn magnet_name(s: &str) -> Option<String> {
    let q = s.split_once('?')?.1;
    q.split('&').find_map(|kv| {
        let (k, v) = kv.split_once('=')?;
        (k == "dn").then(|| percent_encoding::percent_decode_str(&v.replace('+', " ")).decode_utf8_lossy().into_owned())
    })
}
