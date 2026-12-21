//! Tool lookup order (bundled vs data_dir vs PATH).
use masterdl_lib::media::tools::{self, candidates, exe, Tool};
use std::path::{Path, PathBuf};

fn tmp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("mdl-tools-{name}-{}", uuid::Uuid::new_v4().simple()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn fake(dir: &Path, name: &str) -> PathBuf {
    std::fs::create_dir_all(dir).unwrap();
    let p = dir.join(name);
    std::fs::write(&p, b"#!/bin/sh\n").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    p
}

#[test]
fn candidate_order() {
    let bundled = Path::new("/app/bin");
    let data = Path::new("/data/bin");
    let path_env = std::env::join_paths([Path::new("/usr/bin"), Path::new("/x/bin")]).unwrap();

    let y = candidates(Tool::YtDlp, Some(bundled), data, Some(path_env.clone()));
    assert_eq!(y[0], data.join(exe("yt-dlp")), "yt-dlp: data_dir copy (self-updating) first");
    let first_bundled = y.iter().position(|p| p.starts_with(bundled)).unwrap();
    let first_path = y.iter().position(|p| p.starts_with("/usr/bin")).unwrap();
    assert!(first_bundled < first_path);
    if cfg!(target_os = "macos") {
        assert!(y.contains(&data.join("yt-dlp_macos")));
        assert!(y.contains(&PathBuf::from("/opt/homebrew/bin/yt-dlp")));
    }

    for t in [Tool::Ffmpeg, Tool::Ffprobe, Tool::Deno] {
        let c = candidates(t, Some(bundled), data, Some(path_env.clone()));
        assert!(c[0].starts_with(bundled), "{t:?}: bundled copy must win");
        assert!(c[1].starts_with(data));
        assert!(c.last().unwrap().starts_with("/x/bin"));
    }
    if cfg!(windows) { assert_eq!(exe("ffmpeg"), "ffmpeg.exe"); } else { assert_eq!(exe("ffmpeg"), "ffmpeg"); }
}

#[test]
fn real_lookup_prefers_bundled_ffmpeg_and_data_ytdlp() {
    let home = tmp("home");
    let res = tmp("res");
    std::env::set_var("MASTERDL_HOME", &home);
    let bundled_ff = fake(&res.join("bin"), &exe("ffmpeg"));
    let _bundled_probe = fake(&res.join("bin"), &exe("ffprobe"));
    let bundled_y = fake(&res.join("bin"), &exe("yt-dlp"));
    let data_ff = fake(&home.join("bin"), &exe("ffmpeg"));
    tools::set_resource_dir(res.clone());

    assert_eq!(tools::ffmpeg().unwrap(), bundled_ff, "bundled ffmpeg beats data_dir/PATH");
    assert_eq!(tools::ffprobe().unwrap(), res.join("bin").join(exe("ffprobe")), "ffprobe next to ffmpeg");
    assert_eq!(tools::ytdlp().unwrap(), bundled_y, "no data_dir yt-dlp yet -> bundled");
    let data_y = fake(&home.join("bin"), &exe("yt-dlp"));
    assert_eq!(tools::ytdlp().unwrap(), data_y, "data_dir yt-dlp (self-updated) wins");

    std::fs::remove_file(&bundled_ff).unwrap();
    assert_eq!(tools::ffmpeg().unwrap(), data_ff);
    let _ = std::fs::remove_dir_all(&home);
    let _ = std::fs::remove_dir_all(&res);
}
