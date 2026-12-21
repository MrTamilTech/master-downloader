//! Called by engine::manager.
//!
//! Port of the Mac app's VideoEngine: everything video goes through yt-dlp (+ ffmpeg for merging, clips and
//! audio, + deno for YouTube's JS challenges).
use super::tools;
use crate::model::*;
use serde_json::Value;
use std::path::Path;
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncReadExt};

const FILE_TAG: &str = "[masterdl-file] ";
const INFO_TAG: &str = "[masterdl-info] ";
const PROGRESS_TAG: &str = "[masterdl] ";

fn missing() -> String { "yt-dlp is not installed. Open Settings and update yt-dlp.".into() }

/// Flags every yt-dlp call gets.
pub fn base_args(ffmpeg: Option<&Path>, deno: Option<&Path>) -> Vec<String> {
    let mut a: Vec<String> = ["--ignore-config", "--no-warnings", "--no-colors", "--encoding", "utf-8"].map(String::from).to_vec();
    if let Some(d) = deno { a.push("--js-runtimes".into()); a.push(format!("deno:{}", d.display())); }
    if let Some(dir) = ffmpeg.and_then(|f| f.parent()) { a.push("--ffmpeg-location".into()); a.push(dir.display().to_string()); }
    a
}

pub fn is_playlist_url(url: &str) -> bool {
    let lower = url.to_lowercase();
    let path = lower.split("://").nth(1).unwrap_or(&lower);
    let path = path.find('/').map(|i| &path[i..]).unwrap_or("");
    let path = path.split(['?', '#']).next().unwrap_or("");
    if path.starts_with("/playlist") { return true; }
    if path.contains("/@") && (path.ends_with("/videos") || path.ends_with("/shorts") || path.ends_with("/streams")) { return true; }
    path.starts_with("/channel/") || path.starts_with("/c/")
}

// ---------- probe ----------

/// Probe a video/page link with yt-dlp (title, thumbnail, duration, heights, playlist, live).
pub async fn probe(url: &str, req: &AddRequest) -> Result<LinkInfo, String> {
    let ytdlp = tools::ytdlp().ok_or_else(missing)?;
    let mut args = base_args(tools::ffmpeg().as_deref(), tools::deno().as_deref());
    args.extend(["-J".into(), "--flat-playlist".into()]);
    if !is_playlist_url(url) { args.push("--no-playlist".into()); }
    request_headers(&mut args, req);
    args.push("--".into());
    args.push(url.into());
    let mut cmd = tools::command(&ytdlp);
    cmd.args(&args);
    let out = tokio::time::timeout(Duration::from_secs(90), cmd.output()).await
        .map_err(|_| "yt-dlp took too long to read this link".to_string())?
        .map_err(|e| format!("Couldn't start yt-dlp: {e}"))?;
    let stdout = String::from_utf8_lossy(&out.stdout);
    match serde_json::from_str::<Value>(stdout.trim()) {
        Ok(j) if out.status.success() => Ok(parse_probe(&j, url)),
        _ => {
            let err = String::from_utf8_lossy(&out.stderr);
            Err(last_error(&err).unwrap_or_else(|| "No video found at this link".into()))
        }
    }
}

/// The readable part of yt-dlp's last ERROR line.
pub fn last_error(text: &str) -> Option<String> {
    text.lines().rev().find(|l| l.contains("ERROR")).map(clean_error)
}

pub fn clean_error(line: &str) -> String {
    let s = line.trim();
    let s = s.find("ERROR: ").map(|i| &s[i + 7..]).unwrap_or(s);
    s.trim().to_string()
}

/// yt-dlp `-J --flat-playlist` JSON -> LinkInfo.
pub fn parse_probe(j: &Value, url: &str) -> LinkInfo {
    let s = |k: &str| j.get(k).and_then(Value::as_str).filter(|v| !v.is_empty()).map(String::from);
    let mut info = LinkInfo { url: url.into(), ..Default::default() };
    info.title = s("title");
    info.site = s("extractor_key").or_else(|| s("extractor"));
    info.thumbnail = s("thumbnail").or_else(|| last_thumb(j));
    info.duration = j.get("duration").and_then(Value::as_f64);
    info.is_live = j.get("is_live").and_then(Value::as_bool).unwrap_or(false);
    if j.get("_type").and_then(Value::as_str) == Some("playlist") {
        let entries = j.get("entries").and_then(Value::as_array);
        info.is_playlist = true;
        info.kind = Some(JobKind::Video);
        info.playlist_count = j.get("playlist_count").and_then(Value::as_u64).map(|n| n as u32)
            .or_else(|| entries.map(|e| e.len() as u32));
        if info.thumbnail.is_none() {
            info.thumbnail = entries.and_then(|e| e.first()).and_then(|e| e.get("thumbnail").and_then(Value::as_str).map(String::from).or_else(|| last_thumb(e)));
        }
        return info;
    }
    let formats = j.get("formats").and_then(Value::as_array).cloned().unwrap_or_default();
    let has_video = |f: &Value| {
        let vc = f.get("vcodec").and_then(Value::as_str);
        vc.map(|v| v != "none").unwrap_or(f.get("height").and_then(Value::as_u64).unwrap_or(0) > 0)
    };
    let mut heights: Vec<u32> = formats.iter()
        .filter(|f| !f.get("format_note").and_then(Value::as_str).unwrap_or("").to_lowercase().contains("storyboard"))
        .filter(|f| has_video(f))
        .filter_map(|f| f.get("height").and_then(Value::as_u64)).filter(|h| *h > 0).map(|h| h as u32).collect();
    heights.sort_unstable_by(|a, b| b.cmp(a));
    heights.dedup();
    info.heights = heights;
    info.audio_languages = languages(&formats);
    (info.sizes, info.audio_size) = sizes(&formats, has_video);
    let any_video = formats.iter().any(|f| has_video(f) && !f.get("format_note").and_then(Value::as_str).unwrap_or("").to_lowercase().contains("storyboard"))
        || (formats.is_empty() && j.get("vcodec").and_then(Value::as_str).map(|v| v != "none").unwrap_or(true));
    info.kind = Some(if any_video { JobKind::Video } else { JobKind::Audio });
    info.filesize = j.get("filesize").and_then(Value::as_u64).or_else(|| j.get("filesize_approx").and_then(Value::as_u64));
    let ext = s("ext").unwrap_or_else(|| "mp4".into());
    info.filename = Some(sanitize(&format!("{}.{}", info.title.clone().unwrap_or_else(|| "video".into()), ext)));
    info
}

/// A language code as yt-dlp names it. It becomes part of a format filter and a file name, so nothing else passes.
pub fn is_language(s: &str) -> bool {
    (2..=20).contains(&s.len()) && s != "und" && !s.starts_with('-') && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

fn has_sound(f: &Value) -> bool { f.get("acodec").and_then(Value::as_str).is_some_and(|a| a != "none") }

/// Every language the video has sound in, the original first, then by code.
fn languages(formats: &[Value]) -> Vec<AudioLanguage> {
    let mut best: std::collections::BTreeMap<&str, i64> = Default::default();
    for f in formats.iter().filter(|f| has_sound(f)) {
        let Some(l) = f.get("language").and_then(Value::as_str).filter(|l| is_language(l)) else { continue };
        let note = f.get("format_note").and_then(Value::as_str).unwrap_or("").to_lowercase();
        let marked = if note.contains("original") { 10 } else { f.get("language_preference").and_then(Value::as_i64).unwrap_or(0) };
        let b = best.entry(l).or_insert(i64::MIN);
        *b = (*b).max(marked);
    }
    let original = best.iter().filter(|(_, m)| **m > 0).max_by_key(|(_, m)| **m).map(|(l, _)| *l);
    let mut out: Vec<AudioLanguage> = best.keys().map(|l| AudioLanguage { code: l.to_string(), original: Some(*l) == original }).collect();
    out.sort_by_key(|l| !l.original);
    out
}

/// What each height takes, and the sound alone. Only formats with a known size count.
fn sizes(formats: &[Value], has_video: impl Fn(&Value) -> bool) -> (Vec<VideoSize>, Option<u64>) {
    let size = |f: &Value| f.get("filesize").and_then(Value::as_u64).or_else(|| f.get("filesize_approx").and_then(Value::as_f64).map(|n| n as u64));
    let sound = formats.iter().filter(|f| has_sound(f) && !has_video(f)).filter_map(size).max();
    // height -> (biggest, biggest H.264)
    let mut by: std::collections::BTreeMap<u32, (u64, u64)> = Default::default();
    for f in formats.iter().filter(|f| has_video(f)) {
        let (Some(n), Some(h)) = (size(f), f.get("height").and_then(Value::as_u64)) else { continue };
        let n = n + if has_sound(f) { 0 } else { sound.unwrap_or(0) };
        let e = by.entry(h as u32).or_default();
        e.0 = e.0.max(n);
        if f.get("vcodec").and_then(Value::as_str).is_some_and(|v| v.starts_with("avc")) { e.1 = e.1.max(n); }
    }
    (by.into_iter().rev().map(|(height, (any, avc))| VideoSize { height, any, mp4: if avc > 0 { avc } else { any } }).collect(), sound)
}

fn last_thumb(j: &Value) -> Option<String> {
    j.get("thumbnails").and_then(Value::as_array).and_then(|t| t.last()).and_then(|t| t.get("url")).and_then(Value::as_str).map(String::from)
}

/// Windows-safe file name.
pub fn sanitize(name: &str) -> String {
    let s: String = name.chars().map(|c| match c {
        '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
        c if (c as u32) < 32 => '_',
        c => c,
    }).collect();
    let s = s.trim().trim_end_matches(['.', ' ']).to_string();
    if s.is_empty() { "download".into() } else { s }
}

// ---------- arguments ----------

/// Referrer, user agent and sign-in cookies from the request.
fn request_headers(a: &mut Vec<String>, req: &AddRequest) {
    if let Some(r) = req.referrer.as_deref().filter(|s| !s.is_empty()) { a.extend(["--referer".into(), r.into()]); }
    if let Some(ua) = req.user_agent.as_deref().filter(|s| !s.is_empty()) { a.extend(["--user-agent".into(), ua.into()]); }
    if let Some(c) = req.cookies.as_deref().filter(|s| !s.is_empty()) { a.push("--add-headers".into()); a.push(format!("Cookie:{c}")); }
}

/// Everything `arguments` needs, so it is testable without tools or a job.
pub struct ArgsInput<'a> {
    pub url: &'a str,
    pub req: &'a AddRequest,
    pub kind: JobKind,
    pub settings: &'a Settings,
    pub folder: &'a str,
    pub temp_dir: &'a str,
    pub ffmpeg: Option<&'a Path>,
    pub deno: Option<&'a Path>,
    /// bytes/s, 0 = none
    pub speed_limit: u64,
}

/// Clips that make sense (end after start, or open-ended).
pub fn valid_clips(req: &AddRequest) -> Vec<ClipRange> {
    req.clips.iter().filter(|c| c.start >= 0.0 && c.end.map(|e| e > c.start).unwrap_or(true)).cloned().collect()
}

/// The audio format when this is an audio job, else None.
pub fn audio_format(req: &AddRequest, kind: JobKind, settings: &Settings) -> Option<String> {
    req.audio_format.clone().filter(|a| !a.is_empty())
        .or_else(|| (kind == JobKind::Audio).then(|| settings.audio_format.clone()))
}

pub fn arguments(i: &ArgsInput) -> Vec<String> {
    let mut a = base_args(i.ffmpeg, i.deno);
    let push = |a: &mut Vec<String>, xs: &[&str]| a.extend(xs.iter().map(|s| s.to_string()));
    push(&mut a, &["--newline", "--progress", "--no-quiet", "--continue", "--no-mtime", "--windows-filenames", "-N", "4"]);
    push(&mut a, &["--progress-template",
        "download:[masterdl] %(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(progress.fragment_index)s|%(progress.fragment_count)s|%(progress.elapsed)s"]);
    push(&mut a, &["--print", "before_dl:[masterdl-info] %(is_live)s|%(thumbnail)s|%(title)s"]);
    push(&mut a, &["--print", "after_move:[masterdl-file] %(filepath)s"]);
    push(&mut a, &["-P", i.folder]);
    a.push("-P".into());
    a.push(format!("temp:{}", i.temp_dir));

    let lang = i.req.audio_language.as_deref().filter(|l| is_language(l));
    let base = match i.req.filename.as_deref().map(str::trim).filter(|f| !f.is_empty()) {
        Some(f) => {
            let stem = Path::new(f).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| f.to_string());
            sanitize(&stem).replace('%', "%%")
        }
        // The same video with another sound is another file, so the name says which one it is.
        None => match lang { Some(l) => format!("%(title).150B ({l})"), None => "%(title).150B".to_string() },
    };
    let clips = valid_clips(i.req);
    let template = match clips.len() {
        0 => format!("{base}.%(ext)s"),
        1 => format!("{base} (clip {}-{}).%(ext)s", clip_tag(clips[0].start), clips[0].end.map(clip_tag).unwrap_or_else(|| "end".into())),
        // yt-dlp fills these in per section, so every clip gets its own file; name_clips tidies the names.
        _ => format!("{base} (clip %(section_start)s-%(section_end)s).%(ext)s"),
    };
    push(&mut a, &["-o", &template]);

    request_headers(&mut a, i.req);
    if i.speed_limit > 0 { a.push("-r".into()); a.push(i.speed_limit.to_string()); }

    let audio = audio_format(i.req, i.kind, i.settings);
    if let Some(fmt) = &audio {
        let f = lang.map(|l| format!("ba[language={l}]/b[language={l}]/ba/b")).unwrap_or_else(|| "ba/b".into());
        push(&mut a, &["-f", &f, "-x", "--audio-format", fmt, "--audio-quality", "0"]);
    } else if let Some(fid) = i.req.format_id.as_deref().filter(|s| !s.is_empty()) {
        push(&mut a, &["-f", fid]);
    } else {
        let quality = i.req.quality.clone().unwrap_or_else(|| i.settings.quality.clone());
        let container = i.req.container.clone().unwrap_or_else(|| i.settings.container.clone());
        let f = lang.map(|l| format!("bv+ba[language={l}]/b[language={l}]/bv*+ba/b")).unwrap_or_else(|| "bv*+ba/b".into());
        push(&mut a, &["-f", &f]);
        let mut sort = vec![match quality.trim_end_matches('p').parse::<u32>() { Ok(h) => format!("res:{h}"), Err(_) => "res".into() }, "fps".into()];
        if container == "mp4" { sort.push("vcodec:h264".into()); sort.push("acodec:m4a".into()); }
        a.push("-S".into());
        a.push(sort.join(","));
        if container != "any" && !container.is_empty() {
            push(&mut a, &["--merge-output-format", &container, "--remux-video", &container]);
        }
    }
    for c in &clips {
        a.push("--download-sections".into());
        a.push(format!("*{}-{}", secs(c.start), c.end.map(secs).unwrap_or_else(|| "inf".into())));
    }
    if !clips.is_empty() && i.req.precise_cut.unwrap_or(i.settings.precise_cut) { a.push("--force-keyframes-at-cuts".into()); }
    if i.req.subtitles == Some(true) && audio.is_none() {
        push(&mut a, &["--write-subs", "--write-auto-subs", "--sub-langs", "en.*,-live_chat", "--embed-subs"]);
    }
    if i.req.live_from_start == Some(true) { a.push("--live-from-start".into()); }
    match i.req.playlist_items.as_deref().filter(|s| !s.is_empty()) {
        Some(items) => push(&mut a, &["--yes-playlist", "--playlist-items", items]),
        None => a.push("--no-playlist".into()),
    }
    a.push("--".into());
    a.push(i.url.into());
    a
}

pub fn secs(d: f64) -> String { format!("{d:.3}") }

/// 488 -> "08m08s", 3725 -> "1h02m05s".
pub fn clip_tag(d: f64) -> String {
    let t = d.max(0.0) as u64;
    if t >= 3600 { format!("{}h{:02}m{:02}s", t / 3600, (t % 3600) / 60, t % 60) } else { format!("{:02}m{:02}s", t / 60, t % 60) }
}

/// Several clips (or a labelled one) get readable names: "<title> – <label>.mp4" or "<title> (clip 01m20s-02m05s).mp4".
/// Renames on disk; returns the new paths.
pub fn name_clips(files: &[String], ranges: &[ClipRange]) -> Vec<String> {
    let labelled = ranges.first().and_then(|r| r.name.as_deref()).map(|n| !n.trim().is_empty()).unwrap_or(false);
    if files.len() != ranges.len() || !(files.len() > 1 || labelled) { return files.to_vec(); }
    files.iter().zip(ranges).map(|(path, r)| {
        let p = Path::new(path);
        let ext = p.extension().map(|e| e.to_string_lossy().into_owned()).unwrap_or_default();
        let mut stem = p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
        if let Some(i) = stem.rfind(" (clip ") { stem.truncate(i); }
        let label = r.name.as_deref().map(|n| sanitize(n.trim())).filter(|n| !n.is_empty() && n != "download");
        let suffix = match label {
            Some(l) => format!(" – {l}"),
            None => format!(" (clip {}-{})", clip_tag(r.start), r.end.map(clip_tag).unwrap_or_else(|| "end".into())),
        };
        let dir = p.parent().unwrap_or(Path::new(""));
        let dot = if ext.is_empty() { String::new() } else { format!(".{ext}") };
        let mut cand = dir.join(format!("{stem}{suffix}{dot}"));
        let mut n = 2;
        while cand.exists() && cand != p {
            cand = dir.join(format!("{stem}{suffix} {n}{dot}"));
            n += 1;
        }
        if cand != p && std::fs::rename(p, &cand).is_ok() { cand.to_string_lossy().into_owned() } else { path.clone() }
    }).collect()
}

// ---------- output parsing ----------

#[derive(Debug, Clone, PartialEq)]
pub enum Line {
    Progress { status: String, downloaded: Option<u64>, total: Option<u64>, speed: Option<f64>, eta: Option<f64>, fragment: Option<(f64, f64)>, elapsed: Option<f64> },
    File(String),
    Info { is_live: bool, thumbnail: Option<String>, title: Option<String> },
    /// ffmpeg stats: seconds written, bytes written.
    FfmpegTime { secs: f64, size: Option<u64> },
    Phase(&'static str),
    Error(String),
    Other,
}

fn num(s: &str) -> Option<f64> {
    let s = s.trim();
    if s == "NA" || s == "None" || s.is_empty() { None } else { s.parse().ok() }
}

/// "00:01:02.50" -> 62.5
pub fn parse_hms(t: &str) -> Option<f64> {
    let t = t.trim().trim_start_matches('-');
    let parts: Vec<f64> = t.split(':').map(|p| p.parse::<f64>()).collect::<Result<_, _>>().ok()?;
    match parts.as_slice() { [h, m, s] => Some(h * 3600.0 + m * 60.0 + s), [m, s] => Some(m * 60.0 + s), _ => None }
}

/// ffmpeg "size=    1024KiB" / "1024kB" / "12MiB" -> bytes.
fn parse_size(s: &str) -> Option<u64> {
    let s = s.trim();
    let idx = s.find(|c: char| !c.is_ascii_digit() && c != '.').unwrap_or(s.len());
    let n: f64 = s[..idx].parse().ok()?;
    let unit = s[idx..].to_lowercase();
    let mult = if unit.starts_with('k') { 1024.0 } else if unit.starts_with('m') { 1024.0 * 1024.0 } else if unit.starts_with('g') { 1024.0 * 1024.0 * 1024.0 } else { 1.0 };
    Some((n * mult) as u64)
}

/// One output line of yt-dlp (stdout or stderr) -> what it means.
pub fn parse_line(line: &str) -> Line {
    let line = line.trim();
    if let Some(p) = line.strip_prefix(FILE_TAG) { return Line::File(p.trim().to_string()); }
    if let Some(p) = line.strip_prefix(INFO_TAG) {
        let mut it = p.splitn(3, '|');
        let live = it.next().unwrap_or("") == "True";
        let opt = |s: Option<&str>| s.map(str::trim).filter(|s| !s.is_empty() && *s != "NA").map(String::from);
        let thumb = opt(it.next());
        let title = opt(it.next());
        return Line::Info { is_live: live, thumbnail: thumb, title };
    }
    if let Some(p) = line.strip_prefix(PROGRESS_TAG) {
        let f: Vec<&str> = p.split('|').collect();
        if f.len() < 6 { return Line::Other; }
        let frag = if f.len() >= 8 { num(f[6]).zip(num(f[7])) } else { None };
        return Line::Progress {
            status: f[0].to_string(),
            downloaded: num(f[1]).map(|v| v as u64),
            total: num(f[2]).or_else(|| num(f[3])).map(|v| v as u64),
            speed: num(f[4]),
            eta: num(f[5]),
            fragment: frag,
            elapsed: f.get(8).and_then(|v| num(v)),
        };
    }
    if let Some(t) = line.strip_prefix("out_time=") {
        return parse_hms(t).map(|secs| Line::FfmpegTime { secs, size: None }).unwrap_or(Line::Other);
    }
    if let Some(i) = line.find("time=") {
        if line.contains("size=") || line.contains("frame=") || line.contains("bitrate=") {
            let t = line[i + 5..].split_whitespace().next().unwrap_or("");
            if let Some(secs) = parse_hms(t) {
                let size = line.find("size=").and_then(|j| parse_size(line[j + 5..].trim_start().split_whitespace().next().unwrap_or("")));
                return Line::FfmpegTime { secs, size };
            }
        }
    }
    if line.contains("ERROR") { return Line::Error(clean_error(line)); }
    let phase = if line.starts_with("[Merger]") { Some("Merging") }
        else if line.starts_with("[ExtractAudio]") { Some("Converting audio") }
        else if line.starts_with("[VideoRemuxer]") || line.starts_with("[VideoConvertor]") { Some("Converting") }
        else if line.starts_with("[EmbedSubtitle]") || line.starts_with("[Metadata]") || line.starts_with("[EmbedThumbnail]") || line.starts_with("[FixupM3u8]") || line.starts_with("[Fixup") { Some("Finishing") }
        else { None };
    phase.map(Line::Phase).unwrap_or(Line::Other)
}

/// Turns parsed lines into job progress (bytes across several streams, clip cutting, live recording).
#[derive(Default)]
pub struct Tracker {
    pub p: Progress,
    pub is_live: bool,
    pub files: Vec<String>,
    pub errors: Vec<String>,
    finished_bytes: u64,
    streams_done: u32,
    clip_lengths: Vec<f64>,
    clip_bytes_before: u64,
}

impl Tracker {
    pub fn new(clips: &[ClipRange], is_live: bool) -> Self {
        let mut t = Tracker { is_live, ..Default::default() };
        t.clip_lengths = clips.iter().map(|c| c.end.map(|e| e - c.start).unwrap_or(0.0)).collect();
        t.p.phase = Some(if is_live { "Recording" } else { "Starting" }.into());
        t
    }

    /// Returns true when something worth reporting changed.
    pub fn feed(&mut self, line: &Line) -> bool {
        match line {
            Line::File(f) => {
                if !self.files.contains(f) { self.files.push(f.clone()); }
                self.p.output_paths = Some(self.files.clone());
                true
            }
            Line::Info { is_live, thumbnail, title } => {
                if *is_live { self.is_live = true; self.p.phase = Some("Recording".into()); }
                if title.is_some() { self.p.title = title.clone(); }
                if thumbnail.is_some() { self.p.thumbnail = thumbnail.clone(); }
                true
            }
            Line::Progress { status, downloaded, total, speed, eta, .. } => {
                if self.is_live {
                    self.p.downloaded = downloaded.unwrap_or(self.p.downloaded);
                    self.p.total = None;
                    self.p.speed = speed.unwrap_or(0.0);
                    self.p.eta = None;
                    self.p.phase = Some("Recording".into());
                    return true;
                }
                let cur = downloaded.unwrap_or(0);
                self.p.downloaded = self.finished_bytes + cur;
                self.p.total = total.map(|t| self.finished_bytes + t.max(cur));
                self.p.speed = speed.unwrap_or(0.0);
                self.p.eta = *eta;
                if self.clip_lengths.is_empty() {
                    self.p.phase = Some(if self.streams_done == 0 { "Downloading" } else { "Downloading audio" }.into());
                }
                if status == "finished" {
                    self.finished_bytes += total.unwrap_or(cur).max(cur);
                    self.streams_done += 1;
                    if !self.clip_lengths.is_empty() { self.clip_bytes_before = self.finished_bytes; }
                    self.p.speed = 0.0;
                    self.p.eta = None;
                }
                true
            }
            Line::FfmpegTime { secs, size } => {
                if self.is_live || self.clip_lengths.is_empty() {
                    if self.is_live {
                        if let Some(s) = size { self.p.downloaded = *s; }
                        self.p.phase = Some("Recording".into());
                        return true;
                    }
                    return false;
                }
                // Clip: work out how far through all clips we are.
                let idx = self.streams_done as usize;
                let total_len: f64 = self.clip_lengths.iter().sum();
                let frac = if self.clip_lengths.iter().all(|l| *l > 0.0) && total_len > 0.0 {
                    let before: f64 = self.clip_lengths.iter().take(idx).sum();
                    ((before + secs) / total_len).min(1.0)
                } else if let Some(l) = self.clip_lengths.get(idx).filter(|l| **l > 0.0) {
                    (secs / l).min(1.0)
                } else { return false };
                let done = self.clip_bytes_before + size.unwrap_or(0);
                self.p.downloaded = done;
                self.p.total = (frac > 0.02 && done > 0).then(|| (done as f64 / frac) as u64);
                self.p.phase = Some(if self.clip_lengths.len() > 1 { format!("Cutting clip {} of {}", (idx + 1).min(self.clip_lengths.len()), self.clip_lengths.len()) } else { "Cutting clip".into() });
                true
            }
            Line::Phase(name) => {
                self.p.phase = Some((*name).into());
                self.p.speed = 0.0;
                self.p.eta = None;
                true
            }
            Line::Error(e) => { self.errors.push(e.clone()); false }
            Line::Other => false,
        }
    }
}

// ---------- run ----------

/// Reads a pipe and sends every line (split on \n and \r: ffmpeg redraws with \r).
fn pump<R: AsyncRead + Unpin + Send + 'static>(mut r: R, tx: tokio::sync::mpsc::UnboundedSender<String>) {
    tokio::spawn(async move {
        let mut buf = vec![0u8; 16 * 1024];
        let mut pending: Vec<u8> = vec![];
        loop {
            let n = match r.read(&mut buf).await { Ok(0) | Err(_) => break, Ok(n) => n };
            pending.extend_from_slice(&buf[..n]);
            while let Some(i) = pending.iter().position(|b| *b == b'\n' || *b == b'\r') {
                let line: Vec<u8> = pending.drain(..=i).collect();
                let s = String::from_utf8_lossy(&line[..line.len() - 1]).trim().to_string();
                if !s.is_empty() && tx.send(s).is_err() { return; }
            }
        }
        let s = String::from_utf8_lossy(&pending).trim().to_string();
        if !s.is_empty() { let _ = tx.send(s); }
    });
}

/// A live recording that was stopped gracefully but never reached "after_move": keep the partial file.
fn rescue_parts(folder: &Path, since: std::time::SystemTime) -> Vec<String> {
    let mut out = vec![];
    if let Ok(rd) = std::fs::read_dir(folder) {
        for e in rd.flatten() {
            let p = e.path();
            let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            let recent = e.metadata().and_then(|m| m.modified()).map(|m| m >= since).unwrap_or(false);
            // "x.f137.mp4.part" is one stream of a merge, not a playable file.
            let stream_part = name.split('.').any(|seg| seg.len() > 1 && seg.starts_with('f') && seg[1..].chars().all(|c| c.is_ascii_digit()));
            if recent && name.ends_with(".part") && !stream_part {
                let dest = p.with_file_name(name.trim_end_matches(".part"));
                if !dest.exists() && std::fs::rename(&p, &dest).is_ok() { out.push(dest.to_string_lossy().into_owned()); }
            }
        }
    }
    out
}

/// Run a Video/Audio job to the end. Report progress through ctx.report; stop when ctx.stopped().
pub async fn run(ctx: TaskCtx) -> TaskResult {
    let ytdlp = match tools::ytdlp() {
        Some(p) => p,
        None => {
            (ctx.report)(Progress { phase: Some("Installing yt-dlp".into()), ..Default::default() });
            tools::update_ytdlp().await.map_err(|e| format!("yt-dlp is not installed ({e})"))?;
            tools::ytdlp().ok_or_else(missing)?
        }
    };
    let say = ctx.report.clone();
    tools::ensure_ffmpeg(move |p| say(Progress { phase: Some(format!("Getting ffmpeg, {p}%")), ..Default::default() })).await?;
    let job = &ctx.job;
    let folder = if job.folder.is_empty() { ctx.settings.download_folder.clone() } else { job.folder.clone() };
    std::fs::create_dir_all(&folder).map_err(|e| format!("Couldn't create the folder {folder}: {e}"))?;
    let temp = data_dir().join("tmp");
    let _ = std::fs::create_dir_all(&temp);
    let url = if job.url.is_empty() { job.request.urls.first().cloned().unwrap_or_default() } else { job.url.clone() };
    let ffmpeg = tools::ffmpeg();
    let deno = tools::deno();
    let speed_limit = *ctx.speed_limit.lock();
    let args = arguments(&ArgsInput {
        url: &url, req: &job.request, kind: job.kind, settings: &ctx.settings, folder: &folder,
        temp_dir: &temp.to_string_lossy(), ffmpeg: ffmpeg.as_deref(), deno: deno.as_deref(), speed_limit,
    });
    let clips = valid_clips(&job.request);
    let mut tracker = Tracker::new(&clips, job.request.live_from_start == Some(true));

    let started_at = std::time::SystemTime::now() - Duration::from_secs(2);
    let mut cmd = tools::command(&ytdlp);
    cmd.args(&args).current_dir(&folder);
    let mut child = cmd.spawn().map_err(|e| format!("Couldn't start yt-dlp: {e}"))?;
    let pid = child.id().unwrap_or(0);
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    if let Some(o) = child.stdout.take() { pump(o, tx.clone()); }
    if let Some(e) = child.stderr.take() { pump(e, tx.clone()); }
    drop(tx);

    (ctx.report)(tracker.p.clone());
    let mut last_report = Instant::now() - Duration::from_secs(1);
    let mut tick = tokio::time::interval(Duration::from_millis(250));
    let mut graceful: Option<Instant> = None; // live recording being stopped cleanly
    let mut killed = false;
    let mut lines_open = true;
    let status = loop {
        tokio::select! {
            line = rx.recv(), if lines_open => match line {
                Some(l) => {
                    let parsed = parse_line(&l);
                    let important = matches!(parsed, Line::File(_) | Line::Info { .. } | Line::Phase(_));
                    if tracker.feed(&parsed) && (important || last_report.elapsed() >= Duration::from_millis(300)) {
                        (ctx.report)(tracker.p.clone());
                        last_report = Instant::now();
                    }
                }
                None => lines_open = false,
            },
            st = child.wait() => break st,
            _ = tick.tick() => {
                if ctx.stopped() && !killed {
                    let pause = ctx.pause.load(std::sync::atomic::Ordering::Relaxed);
                    let cancel = ctx.cancel.load(std::sync::atomic::Ordering::Relaxed);
                    if tracker.is_live && pause && !cancel {
                        match graceful {
                            None => {
                                graceful = Some(Instant::now());
                                (ctx.report)(Progress { phase: Some("Finishing recording".into()), ..tracker.p.clone() });
                                tools::interrupt(pid);
                            }
                            Some(t) if t.elapsed() > Duration::from_secs(30) => { tools::kill_tree(pid); killed = true; }
                            _ => {}
                        }
                    } else {
                        tools::kill_tree(pid);
                        let _ = child.start_kill();
                        killed = true;
                    }
                }
            }
        }
    };
    // Drain what is left in the pipes (final file lines come right before exit).
    let drain_until = Instant::now() + Duration::from_millis(1500);
    while lines_open {
        match tokio::time::timeout_at(drain_until.into(), rx.recv()).await {
            Ok(Some(l)) => { tracker.feed(&parse_line(&l)); }
            _ => break,
        }
    }

    let code = status.as_ref().ok().and_then(|s| s.code());
    let ok = status.as_ref().map(|s| s.success()).unwrap_or(false);
    let mut files: Vec<String> = tracker.files.iter().filter(|f| Path::new(f).exists()).cloned().collect();
    if graceful.is_some() {
        if files.is_empty() { files = rescue_parts(Path::new(&folder), started_at); }
        if !files.is_empty() {
            (ctx.report)(Progress { phase: Some("Done".into()), output_paths: Some(files.clone()), ..tracker.p.clone() });
            return Ok(files);
        }
        return Err("The recording stopped before anything was saved".into());
    }
    if ctx.stopped() || killed {
        return Err(if ctx.cancel.load(std::sync::atomic::Ordering::Relaxed) { "Canceled".into() } else { "Paused".into() });
    }
    if !ok {
        return Err(tracker.errors.last().cloned().unwrap_or_else(|| match code {
            Some(c) => format!("yt-dlp exited with code {c}"),
            None => "yt-dlp stopped unexpectedly".into(),
        }));
    }
    if files.is_empty() { return Err("yt-dlp finished but reported no file".into()); }
    if !clips.is_empty() { files = name_clips(&files, &clips); }
    let mut p = tracker.p.clone();
    p.output_paths = Some(files.clone());
    p.phase = Some("Done".into());
    p.speed = 0.0;
    p.eta = None;
    if let Some(t) = p.total { p.downloaded = t.max(p.downloaded); }
    (ctx.report)(p);
    Ok(files)
}
