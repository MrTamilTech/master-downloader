//! Live: gets the pinned Windows ffmpeg (about 160 MB). Run with: cargo test --test ffmpeg_fetch -- --ignored
use masterdl_lib::media::tools;

#[tokio::test]
#[ignore]
async fn fetches_and_unpacks_ffmpeg() {
    let bin = std::env::temp_dir().join(format!("mdl-ffmpeg-{}", std::process::id()));
    let last = std::sync::Arc::new(std::sync::atomic::AtomicU64::new(0));
    let l = last.clone();
    tools::fetch_ffmpeg(&bin, move |p| l.store(p, std::sync::atomic::Ordering::Relaxed)).await.unwrap();
    assert_eq!(last.load(std::sync::atomic::Ordering::Relaxed), 100);
    for n in ["ffmpeg.exe", "ffprobe.exe"] {
        assert!(std::fs::metadata(bin.join(n)).unwrap().len() > 50_000_000, "{n}");
    }
    assert!(!bin.join("ffmpeg-download").exists());
    let _ = std::fs::remove_dir_all(&bin);
}
