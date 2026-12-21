//! 3.2: a new link for a stopped download, the order of the queue, the new-version answer, free space.
#[path = "engine_support.rs"]
mod support;

use masterdl_lib::engine::{disk, fresh, http::Seg, manager, queue, queue::Move, update};
use masterdl_lib::model::*;
use std::time::Duration;
use support::*;

#[test]
fn same_file_rules() {
    let now = Some("Mon, 21 Dec 2026 10:00:00 GMT");
    assert!(fresh::real_date(Some("Mon, 21 Dec 2026 09:00:00 GMT"), now).is_some());
    for made_up in ["Mon, 21 Dec 2026 09:59:30 GMT", "Tue, 22 Dec 2026 09:00:00 GMT", "yesterday"] {
        assert_eq!(fresh::real_date(Some(made_up), now), None, "{made_up}");
    }
    let s = |x: &str| (!x.is_empty()).then(|| x.to_string());
    let c = |a, b, t: (&str, &str), d: (&str, &str)| fresh::changed((a, b), (&s(t.0), &s(t.1)), (&s(d.0), &s(d.1)));
    assert!(c(Some(10), Some(11), ("a", "a"), ("", "")));
    assert!(c(Some(10), Some(10), ("a", "b"), ("x", "x")));
    assert!(!c(Some(10), Some(10), ("a", "a"), ("x", "y")));
    assert!(c(Some(10), Some(10), ("", "b"), ("x", "y")));
    assert!(!c(None, Some(10), ("", "b"), ("", "y")));
    assert_eq!(fresh::sizes(41_943_035, 41_943_040), "41943035 bytes instead of 41943040");
    assert_eq!(fresh::sizes(12 << 20, 341 << 20), "12.0 MB instead of 341.0 MB");
}

#[test]
fn samples_stay_on_disk() {
    let seg = |start, end, pos| Seg { start, end, pos, busy: false };
    let segs = [seg(0, 999_999, 300_000), seg(1_000_000, 1_999_999, 1_000_000), seg(2_000_000, 2_999_999, 2_000_010)];
    let r = fresh::samples(&segs, 65536);
    assert_eq!(r.len(), 3);
    assert!(r.iter().all(|x| segs.iter().any(|s| x.0 >= s.start && x.1 < s.pos)), "{r:?}");
    assert!(fresh::samples(&[seg(0, 99, 0)], 65536).is_empty());
    assert_eq!(fresh::samples(&[seg(0, 99, 1)], 65536), [(0, 0)]);
}

#[test]
fn queue_moves() {
    let q = || "abcde".chars().map(String::from).collect::<Vec<_>>();
    let m = |ids: &str, to| queue::moved(q(), &ids.chars().map(String::from).collect::<Vec<_>>(), to).concat();
    assert_eq!(m("c", Move::Up), "acbde");
    assert_eq!(m("c", Move::Down), "abdce");
    assert_eq!(m("d", Move::Next), "dabce");
    assert_eq!(m("bc", Move::Up), "bcade");
    assert_eq!(m("bc", Move::Down), "adbce");
    assert_eq!(m("ec", Move::Next), "ceabd");
    assert_eq!(m("ab", Move::Up), "abcde");
    assert_eq!(m("e", Move::Down), "abcde");
    // newest first, added in the same moment: the order of adding counts
    let jobs: Vec<Job> = ["c", "b", "a"].iter().map(|i| Job { id: i.to_string(), created_at: 5, ..Default::default() }).collect();
    assert_eq!(queue::waiting(&jobs).concat(), "abc");
}

#[test]
fn update_answer() {
    assert!(update::is_newer("3.10.0", "3.9.2"));
    assert!(!update::is_newer("3.2.0", "3.2.0") && !update::is_newer("3.2", "3.2.0") && !update::is_newer("nightly", "3.2.0"));
    let r = |tag: &str, file: &str, host: &str, pre: bool| serde_json::json!({ "tag_name": tag, "html_url": format!("https://{host}/MrTamilTech/master-downloader/releases/tag/{tag}"), "prerelease": pre, "assets": [{ "name": file }] });
    let g = "github.com";
    let list = serde_json::json!([r("v3.4.0", "x-mac.zip", g, false), r("v4.0.0", "x-windows-setup.exe", g, true), r("v3.2.9", "x-windows-setup.exe", g, false), r("v3.3.0", "x-windows-setup.exe", g, false)]);
    assert_eq!(update::parse(&list).unwrap().version, "3.3.0");
    assert_eq!(update::parse(&serde_json::json!([r("v9.0.0", "x-windows-setup.exe", "evil.example", false)])).unwrap().page, "https://github.com/MrTamilTech/master-downloader/releases");
    assert_eq!(update::parse(&serde_json::json!({ "message": "rate limit" })), None);
}

#[test]
fn free_space() {
    assert!(disk::free(&std::env::temp_dir().join("not-there").join("deeper").to_string_lossy()).unwrap() > 0);
}

#[test]
fn new_link_and_order_end_to_end() {
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap();
    rt.block_on(async {
        let srv = start().await;
        let home = temp_dir("fresh");
        std::env::set_var("MASTERDL_HOME", &home);
        std::env::set_var("MASTERDL_PORT", std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port().to_string());
        let s = Settings { download_folder: home.to_string_lossy().into(), auto_folders: false, max_active: 1, connections: 4, ..Default::default() };
        std::fs::write(home.join("settings.json"), serde_json::to_vec(&s).unwrap()).unwrap();
        let (size, have) = (6u64 << 20, 2u64 << 20);
        // a third of a file whose link ran out
        let file = home.join("f.bin");
        let mut half = content(have);
        half.resize(size as usize, 0);
        std::fs::write(home.join("f.bin.mdlpart"), half).unwrap();
        let state = serde_json::json!({ "url": "http://old.example/f.bin", "total": size, "etag": "\"old\"", "segments": [{ "start": 0, "end": size - 1, "pos": have }] });
        std::fs::write(home.join("f.bin").to_string_lossy().to_string() + masterdl_lib::engine::names::STATE_EXT, state.to_string()).unwrap();
        let old = Job { id: "OLD".into(), url: "http://old.example/f.bin".into(), title: "f.bin".into(), status: JobStatus::Failed, error: Some("403".into()), total: Some(size), downloaded: have,
            folder: home.to_string_lossy().into(), output_paths: vec![file.to_string_lossy().into()],
            request: AddRequest { cookies: Some("secret=1".into()), ..Default::default() }, ..Default::default() };
        std::fs::write(home.join("jobs.json"), serde_json::to_vec(&vec![old.clone()]).unwrap()).unwrap();
        let m = manager();

        for (path, word) in [(format!("/other/{size}"), "different file"), ("/file/500000".into(), "different file"), ("/page".into(), "web page"), ("/gone".into(), "404"), (format!("/norange/{size}"), "carry on")] {
            let e = m.refresh_link("OLD", &srv.url(&path)).await.unwrap_err();
            assert!(e.contains(word), "{path}: {e}");
            let j = m.job("OLD").unwrap();
            assert_eq!((j.status, j.url.as_str()), (JobStatus::Failed, old.url.as_str()));
        }
        assert!(m.refresh_link("OLD", "ftp://e.com/x").await.is_err());

        srv.clear();
        let path = format!("/file/{size}/f.bin");
        let j = m.refresh_link("OLD", &srv.url(&path)).await.unwrap();
        assert_eq!(j.request.cookies, None, "the old site's sign-in stays with the old site");
        let done = |id: String| async move {
            for _ in 0..200 {
                if manager().job(&id).unwrap().status.is_finished() { break }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            manager().job(&id).unwrap()
        };
        let j = done("OLD".into()).await;
        assert_eq!(j.status, JobStatus::Completed, "{:?}", j.error);
        assert_eq!(std::fs::read(&j.output_paths[0]).unwrap(), content(size));
        for r in srv.ranges_for(&path).into_iter().flatten() {
            let n: Vec<u64> = r.trim_start_matches("bytes=").split('-').map(|x| x.parse().unwrap()).collect();
            assert!(n[0] >= have || n[1] - n[0] < 65536, "started over: {r}");
        }

        // one runs, three wait: the last one is moved to the front
        let slow = m.add(AddRequest { urls: vec![srv.url("/file/3000000/slow.bin?slow=60")], ..Default::default() }).await.unwrap()[0].id.clone();
        let mut ids = vec![];
        for n in ["a", "b", "c"] {
            ids.push(m.add(AddRequest { urls: vec![srv.url(&format!("/file/1000/{n}.bin"))], ..Default::default() }).await.unwrap()[0].id.clone());
        }
        m.move_in_queue(&[ids[2].clone()], Move::Next);
        assert_eq!(queue::waiting(&m.jobs()), [ids[2].clone(), ids[0].clone(), ids[1].clone()]);
        done(slow).await;
        for i in &ids { done(i.clone()).await; }
        let at = |i: usize| srv.log.requests.lock().unwrap().iter().position(|r| r.0.ends_with(["/a.bin", "/b.bin", "/c.bin"][i])).unwrap();
        assert!(at(2) < at(0) && at(0) < at(1));
    });
}
