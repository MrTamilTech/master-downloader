//! settings.json / jobs.json in data_dir(), written atomically.
use crate::model::{data_dir, Job, Settings};
use std::path::Path;

fn write_atomic(path: &Path, data: &[u8]) {
    let tmp = path.with_extension("json.tmp");
    if std::fs::write(&tmp, data).is_ok() {
        let _ = std::fs::rename(&tmp, path);
    }
}

pub fn load_settings() -> Settings {
    std::fs::read(data_dir().join("settings.json"))
        .ok()
        .and_then(|d| serde_json::from_slice(&d).ok())
        .unwrap_or_default()
}

pub fn save_settings(s: &Settings) {
    if let Ok(d) = serde_json::to_vec_pretty(s) {
        write_atomic(&data_dir().join("settings.json"), &d);
    }
}

pub fn load_jobs() -> Vec<Job> {
    std::fs::read(data_dir().join("jobs.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
}

pub fn save_jobs(jobs: &[Job]) {
    if let Ok(d) = serde_json::to_vec(jobs) {
        write_atomic(&data_dir().join("jobs.json"), &d);
    }
}
