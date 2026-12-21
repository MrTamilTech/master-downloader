//! Engine events -> windows. A hidden or minimized window is sent nothing at all: it gets one "wake" when it comes
//! back and reloads the list then. Status changes go out at once, progress is gathered and sent at most once a second.
//! There is no timer here: nothing runs while nothing is downloading.
use super::plat;
use crate::model::*;
use parking_lot::Mutex;
use serde_json::json;
use std::collections::{HashMap, HashSet};
use std::time::Duration;
use tauri::{AppHandle, Emitter};

const EVERY: Duration = Duration::from_secs(1);

#[derive(Default)]
pub struct Push(Mutex<Gather>);

#[derive(Default)]
struct Gather {
    /// Windows that are on screen and want job updates ("main", "panel").
    awake: HashSet<&'static str>,
    status: HashMap<String, JobStatus>,
    pending: HashMap<String, Job>,
    scheduled: bool,
}

#[derive(Debug, PartialEq)]
enum Next {
    Nothing,
    Now,
    Later,
}

impl Gather {
    fn job(&mut self, job: &Job) -> Next {
        let changed = self.status.insert(job.id.clone(), job.status) != Some(job.status);
        if self.awake.is_empty() {
            return Next::Nothing;
        }
        self.pending.insert(job.id.clone(), job.clone());
        if changed {
            Next::Now
        } else if !self.scheduled {
            self.scheduled = true;
            Next::Later
        } else {
            Next::Nothing
        }
    }
    fn removed(&mut self, ids: &[String]) {
        for id in ids {
            self.status.remove(id);
            self.pending.remove(id);
        }
    }
    fn set_awake(&mut self, label: &'static str, on: bool) -> bool {
        if on {
            return self.awake.insert(label);
        }
        let was = self.awake.remove(label);
        if self.awake.is_empty() {
            self.pending.clear();
        }
        was
    }
}

pub fn job(app: &AppHandle, job: &Job) {
    let Some(p) = plat(app) else { return };
    let next = p.push.0.lock().job(job);
    match next {
        Next::Nothing => {}
        Next::Now => flush(app),
        Next::Later => {
            let app = app.clone();
            tauri::async_runtime::spawn(async move {
                tokio::time::sleep(EVERY).await;
                if let Some(p) = plat(&app) {
                    p.push.0.lock().scheduled = false;
                }
                flush(&app);
            });
        }
    }
}

pub fn removed(app: &AppHandle, ids: &[String]) {
    let Some(p) = plat(app) else { return };
    let awake: Vec<&'static str> = {
        let mut g = p.push.0.lock();
        g.removed(ids);
        g.awake.iter().copied().collect()
    };
    for label in awake {
        let _ = app.emit_to(label, "md-event", json!({ "type": "removed", "ids": ids }));
    }
}

fn flush(app: &AppHandle) {
    let Some(p) = plat(app) else { return };
    let (jobs, awake): (Vec<Job>, Vec<&'static str>) = {
        let mut g = p.push.0.lock();
        (g.pending.drain().map(|(_, j)| j).collect(), g.awake.iter().copied().collect())
    };
    if jobs.is_empty() {
        return;
    }
    let payload = json!({ "type": "jobs", "jobs": jobs });
    for label in awake {
        let _ = app.emit_to(label, "md-event", payload.clone());
    }
}

/// The window is on screen: send it updates; if it was asleep it reloads first.
pub fn wake(app: &AppHandle, label: &'static str) {
    let Some(p) = plat(app) else { return };
    let was_asleep = p.push.0.lock().set_awake(label, true);
    if was_asleep {
        let _ = app.emit_to(label, "wake", ());
    }
}

pub fn sleep(app: &AppHandle, label: &'static str) {
    if let Some(p) = plat(app) {
        p.push.0.lock().set_awake(label, false);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn j(id: &str, status: JobStatus) -> Job {
        Job { id: id.into(), status, ..Default::default() }
    }

    #[test]
    fn hidden_windows_get_nothing() {
        let mut g = Gather::default();
        assert_eq!(g.job(&j("A", JobStatus::Active)), Next::Nothing);
        assert_eq!(g.job(&j("A", JobStatus::Completed)), Next::Nothing);
        assert!(g.pending.is_empty());
    }

    #[test]
    fn status_now_progress_gathered() {
        let mut g = Gather::default();
        assert!(g.set_awake("main", true));
        assert!(!g.set_awake("main", true), "already awake: no second reload");
        assert_eq!(g.job(&j("A", JobStatus::Active)), Next::Now);
        g.pending.clear();
        assert_eq!(g.job(&j("A", JobStatus::Active)), Next::Later);
        assert_eq!(g.job(&j("A", JobStatus::Active)), Next::Nothing, "one timer at a time");
        assert_eq!(g.job(&j("A", JobStatus::Paused)), Next::Now);
        assert_eq!(g.pending.len(), 1);
    }

    #[test]
    fn removed_and_sleep_drop_pending() {
        let mut g = Gather::default();
        g.set_awake("main", true);
        g.job(&j("A", JobStatus::Active));
        g.job(&j("B", JobStatus::Active));
        g.removed(&["A".into()]);
        assert_eq!(g.pending.keys().collect::<Vec<_>>(), ["B"]);
        g.set_awake("main", false);
        assert!(g.pending.is_empty());
    }
}
