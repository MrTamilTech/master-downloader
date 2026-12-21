//! App restart: jobs.json is loaded, Active jobs go back to the queue (and resume), Paused ones stay paused.
#[path = "engine_support.rs"]
mod support;

use masterdl_lib::engine::manager;
use masterdl_lib::model::*;
use std::time::Duration;
use support::*;

#[test]
fn active_jobs_resume_after_restart() {
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap();
    rt.block_on(async {
        let srv = start().await;
        let home = temp_dir("restart");
        let dl = home.join("dl");
        std::fs::create_dir_all(&dl).unwrap();
        std::env::set_var("MASTERDL_HOME", &home);
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        std::env::set_var("MASTERDL_PORT", port.to_string());
        let mut s = Settings::default();
        s.download_folder = dl.to_string_lossy().to_string();
        std::fs::write(home.join("settings.json"), serde_json::to_vec(&s).unwrap()).unwrap();
        let url = srv.url("/file/200000/a.bin");
        let active = Job {
            url: url.clone(),
            status: JobStatus::Active,
            folder: dl.to_string_lossy().to_string(),
            request: AddRequest { urls: vec![url.clone()], ..Default::default() },
            ..Default::default()
        };
        let paused = Job { status: JobStatus::Paused, url: srv.url("/file/10/b.bin"), ..Default::default() };
        std::fs::write(home.join("jobs.json"), serde_json::to_vec(&vec![active.clone(), paused.clone()]).unwrap()).unwrap();

        let m = manager();
        assert_eq!(m.settings().download_folder, s.download_folder);
        assert_eq!(m.job(&paused.id).unwrap().status, JobStatus::Paused);
        for _ in 0..100 {
            if m.job(&active.id).map(|j| j.status == JobStatus::Completed).unwrap_or(false) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let j = m.job(&active.id).unwrap();
        assert_eq!(j.status, JobStatus::Completed, "{:?}", j.error);
        assert_eq!(std::fs::read(&j.output_paths[0]).unwrap(), content(200000));
        assert_eq!(m.job(&paused.id).unwrap().status, JobStatus::Paused);
    });
}
