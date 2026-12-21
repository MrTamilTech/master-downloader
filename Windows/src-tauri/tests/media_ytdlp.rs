//! yt-dlp: arguments, clip naming, output parsing. The real download test needs MASTERDL_NET_TESTS=1.
use masterdl_lib::media::ytdlp::*;
use masterdl_lib::model::*;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

fn tmp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("mdl-ytdlp-{name}-{}", uuid::Uuid::new_v4().simple()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn args_for(req: &AddRequest, kind: JobKind) -> Vec<String> {
    let s = Settings::default();
    arguments(&ArgsInput {
        url: "https://www.youtube.com/watch?v=x", req, kind, settings: &s, folder: "/dl", temp_dir: "/tmp/t",
        ffmpeg: Some(Path::new("/app/bin/ffmpeg")), deno: Some(Path::new("/app/bin/deno")), speed_limit: 0,
    })
}

fn has_pair(a: &[String], k: &str, v: &str) -> bool { a.windows(2).any(|w| w[0] == k && w[1] == v) }

#[test]
fn video_arguments() {
    let req = AddRequest { quality: Some("1080".into()), container: Some("mp4".into()), ..Default::default() };
    let a = args_for(&req, JobKind::Video);
    for f in ["--ignore-config", "--no-warnings", "--newline", "--no-playlist"] { assert!(a.contains(&f.to_string()), "{f}"); }
    assert!(has_pair(&a, "--js-runtimes", "deno:/app/bin/deno"));
    assert!(has_pair(&a, "--ffmpeg-location", "/app/bin"));
    assert!(has_pair(&a, "-S", "res:1080,fps,vcodec:h264,acodec:m4a"));
    assert!(has_pair(&a, "--merge-output-format", "mp4"));
    assert!(has_pair(&a, "--remux-video", "mp4"));
    assert!(has_pair(&a, "-f", "bv*+ba/b"));
    assert!(has_pair(&a, "-P", "/dl"));
    assert!(has_pair(&a, "-P", "temp:/tmp/t"));
    assert!(a.iter().any(|x| x.starts_with("after_move:[masterdl-file]")));
    assert!(a.iter().any(|x| x.starts_with("download:[masterdl] ")));
    assert_eq!(a.last().unwrap(), "https://www.youtube.com/watch?v=x");
    assert!(!a.contains(&"--force-keyframes-at-cuts".to_string()));

    let best = args_for(&AddRequest { container: Some("mkv".into()), ..Default::default() }, JobKind::Video);
    assert!(has_pair(&best, "-S", "res,fps"));
    assert!(has_pair(&best, "--merge-output-format", "mkv"));
    let any = args_for(&AddRequest { container: Some("any".into()), ..Default::default() }, JobKind::Video);
    assert!(!any.contains(&"--merge-output-format".to_string()));
}

#[test]
fn audio_playlist_subs_live_arguments() {
    let a = args_for(&AddRequest { audio_format: Some("mp3".into()), subtitles: Some(true), ..Default::default() }, JobKind::Video);
    assert!(has_pair(&a, "-f", "ba/b"));
    assert!(a.contains(&"-x".to_string()));
    assert!(has_pair(&a, "--audio-format", "mp3"));
    assert!(!a.contains(&"--embed-subs".to_string()), "no subtitles for audio");
    // Audio job without an explicit format uses the settings default.
    let a = args_for(&AddRequest::default(), JobKind::Audio);
    assert!(has_pair(&a, "--audio-format", "mp3"));

    let a = args_for(&AddRequest { playlist_items: Some("1-5,8".into()), subtitles: Some(true), live_from_start: Some(true), ..Default::default() }, JobKind::Video);
    assert!(has_pair(&a, "--playlist-items", "1-5,8"));
    assert!(a.contains(&"--yes-playlist".to_string()));
    assert!(!a.contains(&"--no-playlist".to_string()));
    assert!(a.contains(&"--embed-subs".to_string()));
    assert!(a.contains(&"--live-from-start".to_string()));

    let a = args_for(&AddRequest { format_id: Some("137+140".into()), filename: Some("My 100% video.mp4".into()), referrer: Some("https://r/".into()), ..Default::default() }, JobKind::Video);
    assert!(has_pair(&a, "-f", "137+140"));
    assert!(has_pair(&a, "-o", "My 100%% video.%(ext)s"));
    assert!(has_pair(&a, "--referer", "https://r/"));
}

#[test]
fn clip_arguments() {
    let one = AddRequest { clips: vec![ClipRange { start: 488.0, end: Some(500.0), name: None }], precise_cut: Some(true), ..Default::default() };
    let a = args_for(&one, JobKind::Video);
    assert!(has_pair(&a, "--download-sections", "*488.000-500.000"));
    assert!(a.contains(&"--force-keyframes-at-cuts".to_string()));
    assert!(has_pair(&a, "-o", "%(title).150B (clip 08m08s-08m20s).%(ext)s"));

    let two = AddRequest {
        clips: vec![ClipRange { start: 10.0, end: Some(20.0), name: None }, ClipRange { start: 30.5, end: None, name: None }, ClipRange { start: 50.0, end: Some(40.0), name: None }],
        precise_cut: Some(false),
        ..Default::default()
    };
    let a = args_for(&two, JobKind::Video);
    let sections: Vec<_> = a.windows(2).filter(|w| w[0] == "--download-sections").map(|w| w[1].clone()).collect();
    assert_eq!(sections, vec!["*10.000-20.000", "*30.500-inf"], "invalid clip dropped");
    assert!(!a.contains(&"--force-keyframes-at-cuts".to_string()));
    assert!(has_pair(&a, "-o", "%(title).150B (clip %(section_start)s-%(section_end)s).%(ext)s"));
}

#[test]
fn clip_tags_and_names() {
    assert_eq!(clip_tag(488.0), "08m08s");
    assert_eq!(clip_tag(520.9), "08m40s");
    assert_eq!(clip_tag(3725.0), "1h02m05s");
    assert_eq!(clip_tag(0.0), "00m00s");

    let d = tmp("names");
    let a = d.join("Talk (clip 488-520).mp4");
    let b = d.join("Talk (clip 600-610.5).mp4");
    std::fs::write(&a, b"a").unwrap();
    std::fs::write(&b, b"b").unwrap();
    let ranges = vec![ClipRange { start: 488.0, end: Some(520.0), name: None }, ClipRange { start: 600.0, end: Some(610.5), name: Some("Best: part".into()) }];
    let out = name_clips(&[a.to_string_lossy().into(), b.to_string_lossy().into()], &ranges);
    assert_eq!(Path::new(&out[0]).file_name().unwrap(), "Talk (clip 08m08s-08m40s).mp4");
    assert_eq!(Path::new(&out[1]).file_name().unwrap(), "Talk – Best_ part.mp4");
    assert!(Path::new(&out[0]).exists() && Path::new(&out[1]).exists());
    // A single unlabelled clip already has its final name.
    let single = vec![out[0].clone()];
    assert_eq!(name_clips(&single, &ranges[..1]), single);
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn output_lines() {
    match parse_line("[masterdl] downloading|1048576|4194304|NA|524288.5|6|NA|NA|2.0") {
        Line::Progress { status, downloaded, total, speed, eta, .. } => {
            assert_eq!(status, "downloading");
            assert_eq!(downloaded, Some(1048576));
            assert_eq!(total, Some(4194304));
            assert_eq!(speed, Some(524288.5));
            assert_eq!(eta, Some(6.0));
        }
        l => panic!("{l:?}"),
    }
    // total missing -> estimate
    match parse_line("[masterdl] downloading|100|NA|2000.0|NA|NA|3|10|1.0") {
        Line::Progress { total, speed, fragment, .. } => { assert_eq!(total, Some(2000)); assert_eq!(speed, None); assert_eq!(fragment, Some((3.0, 10.0))); }
        l => panic!("{l:?}"),
    }
    assert_eq!(parse_line("[masterdl-file] C:\\Videos\\a b.mp4"), Line::File("C:\\Videos\\a b.mp4".into()));
    assert_eq!(parse_line("[masterdl-info] True|https://i/x.jpg|A | B"),
        Line::Info { is_live: true, thumbnail: Some("https://i/x.jpg".into()), title: Some("A | B".into()) });
    assert_eq!(parse_line("[masterdl-info] False|NA|T"), Line::Info { is_live: false, thumbnail: None, title: Some("T".into()) });
    assert_eq!(parse_line("frame=  120 fps= 40 q=28.0 size=    1024KiB time=00:00:04.00 bitrate=2000kbits/s speed=1.3x"),
        Line::FfmpegTime { secs: 4.0, size: Some(1024 * 1024) });
    assert_eq!(parse_line("out_time=00:01:02.500000"), Line::FfmpegTime { secs: 62.5, size: None });
    assert_eq!(parse_line("[Merger] Merging formats into \"x.mp4\""), Line::Phase("Merging"));
    assert_eq!(parse_line("[ExtractAudio] Destination: x.mp3"), Line::Phase("Converting audio"));
    assert_eq!(parse_line("ERROR: [youtube] abc: Video unavailable"), Line::Error("[youtube] abc: Video unavailable".into()));
    assert_eq!(parse_line("[youtube] abc: Downloading webpage"), Line::Other);
    assert_eq!(last_error("x\nERROR: first\nmore\nERROR: Private video\n"), Some("Private video".into()));
    assert_eq!(parse_hms("01:02:03.5"), Some(3723.5));
}

#[test]
fn tracker_sums_streams_and_clips() {
    let mut t = Tracker::new(&[], false);
    t.feed(&parse_line("[masterdl] downloading|500|1000|NA|100|5|NA|NA|1"));
    assert_eq!((t.p.downloaded, t.p.total), (500, Some(1000)));
    assert_eq!(t.p.phase.as_deref(), Some("Downloading"));
    t.feed(&parse_line("[masterdl] finished|1000|1000|NA|NA|NA|NA|NA|2"));
    t.feed(&parse_line("[masterdl] downloading|50|200|NA|100|1|NA|NA|1"));
    assert_eq!((t.p.downloaded, t.p.total), (1050, Some(1200)));
    assert_eq!(t.p.phase.as_deref(), Some("Downloading audio"));
    t.feed(&parse_line("[masterdl-file] /dl/a.mp4"));
    assert_eq!(t.p.output_paths, Some(vec!["/dl/a.mp4".to_string()]));

    let clips = vec![ClipRange { start: 0.0, end: Some(10.0), name: None }, ClipRange { start: 20.0, end: Some(30.0), name: None }];
    let mut t = Tracker::new(&clips, false);
    t.feed(&parse_line("frame=1 size=     100KiB time=00:00:05.00 bitrate=1"));
    assert_eq!(t.p.phase.as_deref(), Some("Cutting clip 1 of 2"));
    assert_eq!(t.p.total, Some(100 * 1024 * 4)); // 25 % done
    t.feed(&parse_line("[masterdl] finished|204800|204800|NA|NA|NA|NA|NA|2"));
    t.feed(&parse_line("frame=1 size=     100KiB time=00:00:05.00 bitrate=1"));
    assert_eq!(t.p.phase.as_deref(), Some("Cutting clip 2 of 2"));
    assert_eq!(t.p.downloaded, 204800 + 102400);

    let mut live = Tracker::new(&[], false);
    live.feed(&parse_line("[masterdl-info] True|NA|Live now"));
    live.feed(&parse_line("[masterdl] downloading|5000|NA|NA|1000|NA|3|NA|9"));
    assert!(live.is_live);
    assert_eq!((live.p.downloaded, live.p.total, live.p.phase.as_deref()), (5000, None, Some("Recording")));
}

#[test]
fn probe_json() {
    let j: serde_json::Value = serde_json::from_str(r#"{"_type":"video","title":"T","extractor_key":"Youtube","thumbnail":"https://t","duration":2234.6,
        "is_live":false,"ext":"mp4","formats":[{"format_id":"sb0","format_note":"storyboard","height":90,"vcodec":"none"},
        {"format_id":"137","height":1080,"vcodec":"avc1"},{"format_id":"22","height":720,"vcodec":"avc1"},{"format_id":"136","height":720,"vcodec":"avc1"},{"format_id":"140","vcodec":"none","acodec":"mp4a"}]}"#).unwrap();
    let i = parse_probe(&j, "u");
    assert_eq!(i.title.as_deref(), Some("T"));
    assert_eq!(i.site.as_deref(), Some("Youtube"));
    assert_eq!(i.heights, vec![1080, 720]);
    assert_eq!(i.kind, Some(JobKind::Video));
    assert_eq!(i.filename.as_deref(), Some("T.mp4"));
    assert!(!i.is_playlist);

    let p: serde_json::Value = serde_json::from_str(r#"{"_type":"playlist","title":"PL","playlist_count":12,"entries":[{"thumbnails":[{"url":"a"},{"url":"b"}]}]}"#).unwrap();
    let i = parse_probe(&p, "u");
    assert!(i.is_playlist);
    assert_eq!(i.playlist_count, Some(12));
    assert_eq!(i.thumbnail.as_deref(), Some("b"));

    let a: serde_json::Value = serde_json::from_str(r#"{"title":"Song","formats":[{"format_id":"x","vcodec":"none","acodec":"opus"}]}"#).unwrap();
    assert_eq!(parse_probe(&a, "u").kind, Some(JobKind::Audio));

    assert!(is_playlist_url("https://www.youtube.com/playlist?list=PL1"));
    assert!(is_playlist_url("https://www.youtube.com/@chan/videos"));
    assert!(!is_playlist_url("https://www.youtube.com/watch?v=x&list=PL1"));
}

// ---------- real network test ----------

fn ctx(req: AddRequest, folder: &Path) -> (TaskCtx, Arc<parking_lot::Mutex<Vec<Progress>>>) {
    let seen = Arc::new(parking_lot::Mutex::new(vec![]));
    let s2 = seen.clone();
    let job = Job { url: req.urls[0].clone(), kind: JobKind::Video, folder: folder.to_string_lossy().into(), request: req, ..Default::default() };
    (TaskCtx {
        job,
        cancel: Arc::new(AtomicBool::new(false)),
        pause: Arc::new(AtomicBool::new(false)),
        report: Arc::new(move |p| s2.lock().push(p)),
        settings: Settings::default(),
        speed_limit: Arc::new(parking_lot::Mutex::new(0)),
    }, seen)
}

fn duration(path: &str) -> f64 {
    let ffprobe = masterdl_lib::media::tools::ffprobe().expect("ffprobe");
    let out = std::process::Command::new(ffprobe).args(["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).trim().parse().unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn net_real_clip() {
    if std::env::var("MASTERDL_NET_TESTS").ok().as_deref() != Some("1") { eprintln!("skipped (MASTERDL_NET_TESTS=1 to run)"); return; }
    let home = tmp("home");
    std::env::set_var("MASTERDL_HOME", &home);
    let folder = tmp("out");
    let url = "https://www.youtube.com/watch?v=ksaiXJ66jrA";

    let info = probe(url, &AddRequest::default()).await.expect("probe");
    eprintln!("probe: {:?} {:?} {:?} heights={:?}", info.title, info.site, info.duration, info.heights);
    assert!(info.title.is_some() && !info.heights.is_empty());

    let req = AddRequest { urls: vec![url.into()], clips: vec![ClipRange { start: 488.0, end: Some(500.0), name: None }], precise_cut: Some(true), ..Default::default() };
    let (c, seen) = ctx(req, &folder);
    let files = run(c).await.expect("clip download");
    eprintln!("files: {files:?}");
    assert_eq!(files.len(), 1);
    assert!(files[0].ends_with("(clip 08m08s-08m20s).mp4"), "{}", files[0]);
    let d = duration(&files[0]);
    eprintln!("duration: {d:.2}s, progress reports: {}", seen.lock().len());
    assert!((11.0..=13.0).contains(&d), "clip is {d}s");
    assert!(seen.lock().iter().any(|p| p.title.is_some()));

    // Two clips in one job -> two files with readable names.
    let req = AddRequest { urls: vec![url.into()], clips: vec![ClipRange { start: 488.0, end: Some(493.0), name: None }, ClipRange { start: 600.0, end: Some(604.0), name: None }], precise_cut: Some(true), ..Default::default() };
    let (c, _) = ctx(req, &folder);
    let files = run(c).await.expect("two clips");
    eprintln!("files: {files:?}");
    assert_eq!(files.len(), 2);
    assert!(files[0].ends_with("(clip 08m08s-08m13s).mp4"));
    assert!(files[1].ends_with("(clip 10m00s-10m04s).mp4"));
    let (d0, d1) = (duration(&files[0]), duration(&files[1]));
    eprintln!("durations: {d0:.2}s {d1:.2}s");
    assert!((4.0..=6.0).contains(&d0) && (3.0..=5.0).contains(&d1));
    let _ = std::fs::remove_dir_all(&folder);
    let _ = std::fs::remove_dir_all(&home);
}

#[tokio::test(flavor = "multi_thread")]
async fn net_cancel_kills_process() {
    if std::env::var("MASTERDL_NET_TESTS").ok().as_deref() != Some("1") { return; }
    let home = tmp("home2");
    std::env::set_var("MASTERDL_HOME", &home);
    let folder = tmp("out2");
    let req = AddRequest { urls: vec!["https://www.youtube.com/watch?v=ksaiXJ66jrA".into()], quality: Some("1080".into()), ..Default::default() };
    let (c, _) = ctx(req, &folder);
    let cancel = c.cancel.clone();
    let h = tokio::spawn(run(c));
    tokio::time::sleep(std::time::Duration::from_secs(12)).await;
    cancel.store(true, std::sync::atomic::Ordering::Relaxed);
    let r = tokio::time::timeout(std::time::Duration::from_secs(10), h).await.expect("stops quickly").unwrap();
    assert_eq!(r, Err("Canceled".to_string()));
    let _ = std::fs::remove_dir_all(&folder);
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn sound_language() {
    let f = |r: &AddRequest, k| { let a = args_for(r, k); a[a.iter().position(|x| x == "-f").unwrap() + 1].clone() };
    let mut r = AddRequest { audio_language: Some("hi".into()), ..Default::default() };
    assert_eq!(f(&r, JobKind::Video), "bv+ba[language=hi]/b[language=hi]/bv*+ba/b");
    assert_eq!(f(&r, JobKind::Audio), "ba[language=hi]/b[language=hi]/ba/b");
    assert!(has_pair(&args_for(&r, JobKind::Video), "-o", "%(title).150B (hi).%(ext)s"));
    r.audio_language = Some("hi]/b".into());
    assert_eq!(f(&r, JobKind::Video), "bv*+ba/b");

    let j = serde_json::json!({ "title": "t", "formats": [
        { "vcodec": "none", "acodec": "mp4a", "language": "hi", "language_preference": -1, "filesize": 10 },
        { "vcodec": "none", "acodec": "mp4a", "language": "en", "language_preference": 10, "filesize": 12 },
        { "vcodec": "avc1.64", "acodec": "none", "height": 1080, "filesize": 100 },
        { "vcodec": "av01", "acodec": "none", "height": 1080, "filesize_approx": 150.5 },
        { "vcodec": "vp9", "acodec": "none", "height": 2160, "filesize": 900 },
    ] });
    let i = parse_probe(&j, "https://e.com/v");
    assert_eq!(i.audio_languages, [AudioLanguage { code: "en".into(), original: true }, AudioLanguage { code: "hi".into(), original: false }]);
    assert_eq!(i.sizes, [VideoSize { height: 2160, any: 912, mp4: 912 }, VideoSize { height: 1080, any: 162, mp4: 112 }]);
    assert_eq!(i.audio_size, Some(12));
}
