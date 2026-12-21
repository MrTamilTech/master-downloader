//! Choosing files of a running torrent (the ticks in the main window). Offline: a hand-made torrent nobody shares.
use masterdl_lib::media::torrent;
use masterdl_lib::model::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

const PIECE: usize = 16384;

/// Three files of one piece each.
fn three_files() -> Vec<u8> {
    let mut t = b"d4:infod5:filesl".to_vec();
    for n in ["a.bin", "b.bin", "c.bin"] {
        t.extend(format!("d6:lengthi{PIECE}e4:pathl5:{n}ee").bytes());
    }
    t.extend(format!("e4:name5:three12:piece lengthi{PIECE}e6:pieces60:").bytes());
    t.extend([7u8; 60]);
    t.extend(b"ee");
    t
}

#[tokio::test(flavor = "multi_thread")]
async fn files_can_be_chosen_while_running() {
    let home = std::env::temp_dir().join(format!("mdl-select-{}", uuid::Uuid::new_v4().simple()));
    std::env::set_var("MASTERDL_HOME", &home);
    std::fs::create_dir_all(&home).unwrap();
    let file = home.join("three.torrent");
    std::fs::write(&file, three_files()).unwrap();

    let last = Arc::new(parking_lot::Mutex::new(Progress::default()));
    let l2 = last.clone();
    let url = file.to_string_lossy().to_string();
    let ctx = TaskCtx {
        job: Job { url, kind: JobKind::Torrent, folder: home.join("out").to_string_lossy().into(), ..Default::default() },
        cancel: Arc::new(AtomicBool::new(false)),
        pause: Arc::new(AtomicBool::new(false)),
        report: Arc::new(move |p| *l2.lock() = p),
        settings: Settings::default(),
        speed_limit: Arc::new(parking_lot::Mutex::new(0)),
    };
    let (id, cancel) = (ctx.job.id.clone(), ctx.cancel.clone());
    let run = tokio::spawn(torrent::run(ctx));

    let chosen = || last.lock().torrent.as_ref().map(|t| t.files.iter().filter(|f| f.selected).map(|f| f.index).collect::<Vec<_>>()).unwrap_or_default();
    let wait_for = |want: Vec<usize>| {
        let chosen = &chosen;
        async move {
            for _ in 0..150 {
                if chosen() == want {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
            panic!("wanted files {want:?}, the torrent reports {:?}", chosen());
        }
    };
    wait_for(vec![0, 1, 2]).await;
    // wait until it is past the first check of the files on disk
    for _ in 0..50 {
        if last.lock().phase.as_deref() == Some("Downloading") { break; }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
    torrent::select_files(&id, vec![1]);
    wait_for(vec![1]).await;
    torrent::select_files(&id, vec![0, 1]);
    wait_for(vec![0, 1]).await;

    cancel.store(true, Ordering::Relaxed);
    let r = tokio::time::timeout(Duration::from_secs(20), run).await.expect("stops when canceled").unwrap();
    assert_eq!(r, Err("Canceled".to_string()));
    // not running any more: choosing is ignored instead of failing
    torrent::select_files(&id, vec![2]);
    let _ = std::fs::remove_dir_all(&home);
}
