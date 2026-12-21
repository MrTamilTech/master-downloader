//! The public functions here are what the platform layer (UI commands, tray) calls.
use super::{classify, http, names, net, store};
use crate::model::*;
use once_cell::sync::OnceCell;
use parking_lot::Mutex;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::broadcast;

pub struct Manager {
    events: broadcast::Sender<Event>,
    inner: Mutex<Inner>,
    dirty: AtomicBool,
    rt: tokio::runtime::Handle,
}

struct Inner {
    /// newest first
    jobs: Vec<Job>,
    settings: Settings,
    running: HashMap<String, Running>,
}

struct Running {
    cancel: Arc<AtomicBool>,
    pause: Arc<AtomicBool>,
    speed_limit: Arc<Mutex<u64>>,
}

/// Why an add failed (the API turns Duplicate into 409 with the existing job).
pub enum AddError {
    Duplicate(Job),
    Message(String),
}

impl AddError {
    pub fn message(&self) -> String {
        match self {
            AddError::Duplicate(j) => format!("Already in your downloads: {}", j.title),
            AddError::Message(m) => m.clone(),
        }
    }
}

static MANAGER: OnceCell<Arc<Manager>> = OnceCell::new();

/// The manager if it was already started (never starts it).
pub fn existing() -> Option<Arc<Manager>> { MANAGER.get().cloned() }

/// The single manager. First call loads settings + jobs from data_dir() and starts the queue + API server
/// (must be called inside a tokio runtime; platform calls it from Tauri's async runtime at startup).
pub fn manager() -> Arc<Manager> {
    crate::engine::http::ensure_tls();
    if let Some(m) = MANAGER.get() {
        return m.clone();
    }
    let mut fresh = false;
    let m = MANAGER
        .get_or_init(|| {
            fresh = true;
            Arc::new(Manager::load())
        })
        .clone();
    if fresh {
        m.start_background();
    }
    m
}

/// A runtime handle: the current one, or (no runtime around) a private one that lives for the whole process.
fn runtime_handle() -> tokio::runtime::Handle {
    if let Ok(h) = tokio::runtime::Handle::try_current() {
        return h;
    }
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().expect("tokio runtime");
        let _ = tx.send(rt.handle().clone());
        rt.block_on(std::future::pending::<()>());
    });
    rx.recv().expect("tokio runtime")
}

impl Manager {
    fn load() -> Manager {
        let (tx, _) = broadcast::channel(1024);
        let settings = store::load_settings();
        let mut jobs = store::load_jobs();
        for j in jobs.iter_mut() {
            if j.status == JobStatus::Active {
                j.status = JobStatus::Queued;
            }
            j.speed = 0.0;
            j.eta = None;
        }
        Manager {
            events: tx,
            inner: Mutex::new(Inner { jobs, settings, running: HashMap::new() }),
            dirty: AtomicBool::new(false),
            rt: runtime_handle(),
        }
    }

    fn start_background(self: &Arc<Self>) {
        // debounced saver
        let me = self.clone();
        self.rt.spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_millis(1000)).await;
                if me.dirty.swap(false, Ordering::Relaxed) {
                    me.save_now();
                }
            }
        });
        let me = self.clone();
        self.rt.spawn(async move { super::api::serve(me).await });
        self.schedule();
    }

    /// Writes jobs.json now (the manager also saves by itself about once a second after changes).
    pub fn save_now(&self) {
        let jobs = self.inner.lock().jobs.clone();
        store::save_jobs(&jobs);
    }

    fn mark_dirty(&self) {
        self.dirty.store(true, Ordering::Relaxed);
    }

    fn emit(&self, e: Event) {
        let _ = self.events.send(e);
    }

    pub fn subscribe(&self) -> broadcast::Receiver<Event> { self.events.subscribe() }

    pub fn jobs(&self) -> Vec<Job> { self.inner.lock().jobs.clone() }

    pub fn job(&self, id: &str) -> Option<Job> { self.inner.lock().jobs.iter().find(|j| j.id == id).cloned() }

    /// Adds one job per URL (expands batch patterns like part[01-20].zip). Starts them unless req.start == Some(false).
    pub async fn add(&self, req: AddRequest) -> Result<Vec<Job>, String> {
        self.add_checked(req).await.map_err(|e| e.message())
    }

    /// Like add(), but tells duplicates apart (used by the API for its 409 answer).
    pub async fn add_checked(&self, req: AddRequest) -> Result<Vec<Job>, AddError> {
        let mut urls: Vec<String> = vec![];
        for u in &req.urls {
            let u = u.trim();
            if u.is_empty() {
                continue;
            }
            if classify::is_magnet(u) || classify::is_local_path(u) { urls.push(u.to_string()) } else { urls.extend(classify::expand_pattern(u)) }
        }
        if urls.is_empty() {
            return Err(AddError::Message("No link to download".into()));
        }
        let single = urls.len() == 1;
        let settings = self.settings();
        let mut added = vec![];
        let mut last_dup = None;
        for url in urls {
            if let Some(d) = self.duplicate_of(&url, &req) {
                last_dup = Some(d);
                continue;
            }
            let kind = match req.kind {
                Some(k) => k,
                None => classify_kind(&url, &req, single).await,
            };
            let mut r = req.clone();
            r.urls = vec![url.clone()];
            r.kind = Some(kind);
            if kind == JobKind::Audio && r.audio_format.is_none() {
                r.audio_format = Some(settings.audio_format.clone());
            }
            let name_guess = r
                .filename
                .clone()
                .or_else(|| if kind == JobKind::File { names::from_url(&url) } else { None })
                .unwrap_or_default();
            let folder = match &r.folder {
                Some(f) if !f.trim().is_empty() => PathBuf::from(expand_home(f)),
                _ => classify::folder_for(&settings, &name_guess, kind),
            };
            if let Some(f) = &r.folder {
                r.folder = Some(expand_home(f));
            }
            let title = if kind == JobKind::Torrent {
                classify::magnet_name(&url).or_else(|| names::from_url(&url)).unwrap_or_else(|| "Torrent".into())
            } else if !name_guess.is_empty() {
                name_guess.clone()
            } else {
                url.clone()
            };
            let job = Job {
                url: url.clone(),
                kind,
                status: if req.start == Some(false) { JobStatus::Paused } else { JobStatus::Queued },
                title,
                site: classify::host(&url),
                folder: folder.to_string_lossy().to_string(),
                request: r,
                ..Default::default()
            };
            {
                let mut g = self.inner.lock();
                g.jobs.insert(0, job.clone());
            }
            self.emit(Event::Job { job: job.clone() });
            added.push(job);
        }
        if added.is_empty() {
            if let (true, Some(d)) = (single, last_dup) {
                return Err(AddError::Duplicate(d));
            }
            return Err(AddError::Message("These links are already in your downloads".into()));
        }
        self.mark_dirty();
        self.schedule();
        Ok(added)
    }

    fn duplicate_of(&self, url: &str, req: &AddRequest) -> Option<Job> {
        let g = self.inner.lock();
        g.jobs
            .iter()
            .find(|j| {
                j.url == url
                    && !matches!(j.status, JobStatus::Failed | JobStatus::Canceled)
                    && j.request.clips == req.clips
                    && j.request.audio_format.is_some() == req.audio_format.is_some()
                    && j.request.audio_language == req.audio_language
            })
            .cloned()
    }

    /// What a link is (fast; may run yt-dlp). Used by the Add window preview.
    pub async fn probe(&self, url: &str) -> Result<LinkInfo, String> { self.probe_as(url, &AddRequest::default()).await }

    /// probe() with the sign-in and referrer the browser sent along.
    pub async fn probe_as(&self, url: &str, req: &AddRequest) -> Result<LinkInfo, String> {
        let url = url.trim();
        if url.is_empty() {
            return Err("No link".into());
        }
        if classify::is_torrent(url) {
            return Ok(LinkInfo {
                url: url.into(),
                kind: Some(JobKind::Torrent),
                title: classify::magnet_name(url).or_else(|| names::from_url(url)),
                ..Default::default()
            });
        }
        if classify::looks_like_media_page(url) {
            return crate::media::ytdlp::probe(url, req).await;
        }
        match http::quick_head(url, req).await {
            Ok(h) if h.is_html() => match crate::media::ytdlp::probe(url, req).await {
                Ok(i) if i.error.is_none() => Ok(i),
                _ => Ok(file_info(url, &h)),
            },
            Ok(h) => Ok(file_info(url, &h)),
            Err(e) => {
                // maybe a site yt-dlp knows that blocks plain requests
                match crate::media::ytdlp::probe(url, req).await {
                    Ok(i) if i.error.is_none() => Ok(i),
                    _ => Err(e),
                }
            }
        }
    }

    pub fn pause(&self, id: &str) {
        let job = {
            let mut g = self.inner.lock();
            if let Some(r) = g.running.get(id) {
                r.pause.store(true, Ordering::Relaxed);
            }
            let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { return };
            if !matches!(j.status, JobStatus::Active | JobStatus::Queued) {
                return;
            }
            j.status = JobStatus::Paused;
            j.speed = 0.0;
            j.eta = None;
            j.clone()
        };
        self.emit(Event::Job { job });
        self.mark_dirty();
        self.schedule();
    }

    pub fn resume(&self, id: &str) {
        let job = {
            let mut g = self.inner.lock();
            let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { return };
            if j.status != JobStatus::Paused {
                return;
            }
            j.status = JobStatus::Queued;
            j.error = None;
            j.clone()
        };
        self.emit(Event::Job { job });
        self.mark_dirty();
        self.schedule();
    }

    pub fn retry(&self, id: &str) {
        let job = {
            let mut g = self.inner.lock();
            if g.running.contains_key(id) {
                return;
            }
            let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { return };
            if !matches!(j.status, JobStatus::Failed | JobStatus::Canceled | JobStatus::Paused | JobStatus::Completed) {
                return;
            }
            if j.status == JobStatus::Completed {
                // download again into a new file
                j.output_paths.clear();
                j.downloaded = 0;
            }
            j.status = JobStatus::Queued;
            j.error = None;
            j.finished_at = None;
            j.clone()
        };
        self.emit(Event::Job { job });
        self.mark_dirty();
        self.schedule();
    }

    /// delete_files = move the job's files to the Recycle Bin.
    pub fn remove(&self, id: &str, delete_files: bool) {
        let job = {
            let mut g = self.inner.lock();
            if let Some(r) = g.running.remove(id) {
                r.cancel.store(true, Ordering::Relaxed);
            }
            let Some(i) = g.jobs.iter().position(|j| j.id == id) else { return };
            g.jobs.remove(i)
        };
        self.emit(Event::Removed { ids: vec![id.to_string()] });
        self.mark_dirty();
        if let Some(h) = job.torrent.as_ref().map(|t| t.info_hash.clone()).filter(|h| !h.is_empty()) {
            // a finished torrent may still be seeding in the session
            self.rt.spawn(async move { crate::media::torrent::stop_seeding(&h).await; });
        }
        cleanup_files(&job, delete_files);
        self.schedule();
    }

    /// Removes finished jobs from the list; returns them (for undo).
    pub fn clear_finished(&self, completed: bool, failed: bool) -> Vec<Job> {
        let removed: Vec<Job> = {
            let mut g = self.inner.lock();
            let (gone, keep): (Vec<Job>, Vec<Job>) = g.jobs.drain(..).partition(|j| {
                (completed && j.status == JobStatus::Completed)
                    || (failed && matches!(j.status, JobStatus::Failed | JobStatus::Canceled))
            });
            g.jobs = keep;
            gone
        };
        if !removed.is_empty() {
            self.emit(Event::Removed { ids: removed.iter().map(|j| j.id.clone()).collect() });
            self.mark_dirty();
        }
        removed
    }

    pub fn restore(&self, jobs: Vec<Job>) {
        let mut back = vec![];
        {
            let mut g = self.inner.lock();
            for j in jobs {
                if g.jobs.iter().any(|x| x.id == j.id) {
                    continue;
                }
                g.jobs.push(j.clone());
                back.push(j);
            }
            g.jobs.sort_by(|a, b| b.created_at.cmp(&a.created_at));
        }
        for job in back {
            self.emit(Event::Job { job });
        }
        self.mark_dirty();
        self.schedule();
    }

    pub(super) fn is_running(&self, id: &str) -> bool { self.inner.lock().running.contains_key(id) }

    /// Changes one job and lets the queue go on; `f` gets the job and whether it runs. An error leaves it as it was.
    pub(super) fn change(&self, id: &str, f: impl FnOnce(&mut Job, bool) -> Result<(), String>) -> Result<Job, String> {
        let job = {
            let mut g = self.inner.lock();
            let running = g.running.contains_key(id);
            let j = g.jobs.iter_mut().find(|j| j.id == id).ok_or("This download is no longer in the list.")?;
            f(j, running)?;
            j.clone()
        };
        self.emit(Event::Job { job: job.clone() });
        self.mark_dirty();
        self.schedule();
        Ok(job)
    }

    /// New places in the queue; `f` sees the list and gives back (id, place).
    pub(super) fn reorder(&self, f: impl FnOnce(&[Job]) -> Vec<(String, f64)>) {
        let mut moved = vec![];
        {
            let mut g = self.inner.lock();
            for (id, place) in f(&g.jobs) {
                if let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) {
                    j.queue_order = Some(place);
                    moved.push(j.clone());
                }
            }
        }
        for job in moved {
            self.emit(Event::Job { job });
        }
        self.mark_dirty();
    }

    pub fn pause_all(&self) {
        let ids: Vec<String> = self
            .inner
            .lock()
            .jobs
            .iter()
            .filter(|j| matches!(j.status, JobStatus::Active | JobStatus::Queued))
            .map(|j| j.id.clone())
            .collect();
        for id in ids {
            self.pause(&id);
        }
    }

    pub fn resume_all(&self) {
        let ids: Vec<String> =
            self.inner.lock().jobs.iter().filter(|j| j.status == JobStatus::Paused).map(|j| j.id.clone()).collect();
        for id in ids {
            self.resume(&id);
        }
    }

    pub fn settings(&self) -> Settings { self.inner.lock().settings.clone() }

    pub fn set_settings(&self, s: Settings) {
        self.inner.lock().settings = s.clone();
        store::save_settings(&s);
        self.emit(Event::Settings { settings: s });
        self.schedule();
    }

    pub fn networks(&self) -> Vec<NetworkIface> { net::list(&self.settings()) }

    /// Ask the UI to show the Add window (used by the API "open" route; platform listens for Event::Open).
    pub fn request_open(&self, request: OpenRequest) { let _ = self.events.send(Event::Open { request }); }

    // ---------- queue ----------

    /// Starts queued jobs (in the order of engine::queue) while fewer than max_active run; spreads the speed limit.
    fn schedule(&self) {
        let mut start: Vec<TaskCtx> = vec![];
        {
            let mut g = self.inner.lock();
            let max = g.settings.max_active.max(1) as usize;
            let mut active = g.running.len();
            let settings = g.settings.clone();
            let mut new_running = vec![];
            let running_ids: Vec<String> = g.running.keys().cloned().collect();
            for id in super::queue::waiting(&g.jobs) {
                if active >= max {
                    break;
                }
                if g_running_has(&running_ids, &id) {
                    continue;
                }
                let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { continue };
                j.status = JobStatus::Active;
                j.error = None;
                j.phase = Some("Starting".into());
                let id = j.id.clone();
                let cancel = Arc::new(AtomicBool::new(false));
                let pause = Arc::new(AtomicBool::new(false));
                let speed_limit = Arc::new(Mutex::new(0u64));
                new_running.push((id.clone(), Running { cancel: cancel.clone(), pause: pause.clone(), speed_limit: speed_limit.clone() }));
                let report: Arc<dyn Fn(Progress) + Send + Sync> = Arc::new(move |p: Progress| {
                    if let Some(m) = MANAGER.get() {
                        m.apply_progress(&id, p);
                    }
                });
                start.push(TaskCtx { job: j.clone(), cancel, pause, report, settings: settings.clone(), speed_limit });
                active += 1;
            }
            for (id, r) in new_running {
                g.running.insert(id, r);
            }
            // live speed limit shared between running jobs
            let total = g.settings.speed_limit_kbps.saturating_mul(1024);
            let n = g.running.len().max(1) as u64;
            for r in g.running.values() {
                *r.speed_limit.lock() = if total == 0 { 0 } else { (total / n).max(1024) };
            }
        }
        for ctx in start {
            self.emit(Event::Job { job: self.job(&ctx.job.id).unwrap_or_else(|| ctx.job.clone()) });
            let id = ctx.job.id.clone();
            self.rt.spawn(async move {
                let c2 = ctx.clone();
                let res = match ctx.job.kind {
                    JobKind::File => http::download(ctx).await,
                    JobKind::Video | JobKind::Audio => crate::media::ytdlp::run(ctx).await,
                    JobKind::Torrent => crate::media::torrent::run(ctx).await,
                };
                if let Some(m) = MANAGER.get() {
                    m.finish(&id, res, &c2);
                }
            });
        }
        self.mark_dirty();
    }

    fn apply_progress(&self, id: &str, p: Progress) {
        let job = {
            let mut g = self.inner.lock();
            if !g.running.contains_key(id) {
                return;
            }
            let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { return };
            if p.downloaded > 0 || p.total.is_some() {
                j.downloaded = p.downloaded;
            }
            if p.total.is_some() {
                j.total = p.total;
            }
            if j.status == JobStatus::Active {
                j.speed = p.speed;
                j.eta = p.eta;
            }
            if p.phase.is_some() {
                j.phase = p.phase;
            }
            if let Some(t) = p.title.filter(|t| !t.is_empty()) {
                j.title = t;
            }
            if p.thumbnail.is_some() {
                j.thumbnail = p.thumbnail;
            }
            if let Some(paths) = p.output_paths {
                if let Some(parent) = paths.first().and_then(|f| PathBuf::from(f).parent().map(|x| x.to_path_buf())) {
                    j.folder = parent.to_string_lossy().to_string();
                }
                j.output_paths = paths;
            }
            if p.torrent.is_some() {
                j.torrent = p.torrent;
            }
            if let Some(n) = p.per_network {
                j.per_network = n;
            }
            if let Some(n) = p.networks {
                j.networks = n;
            }
            j.clone()
        };
        self.emit(Event::Job { job });
        self.mark_dirty();
    }

    fn finish(&self, id: &str, res: TaskResult, ctx: &TaskCtx) {
        let (job, ok) = {
            let mut g = self.inner.lock();
            // removed (cancel) => nothing to update; a newer run may own the id already
            match g.running.get(id) {
                Some(r) if Arc::ptr_eq(&r.cancel, &ctx.cancel) => {
                    g.running.remove(id);
                }
                _ => return,
            }
            let Some(j) = g.jobs.iter_mut().find(|j| j.id == id) else { return };
            j.speed = 0.0;
            j.eta = None;
            let mut ok = false;
            // A paused live recording is finalized by yt-dlp and comes back Ok: that one counts as done.
            if ctx.pause.load(Ordering::Relaxed) && res.is_err() {
                // the user may have resumed already (status Queued): keep that
                if j.status != JobStatus::Queued {
                    j.status = JobStatus::Paused;
                }
                j.phase = None;
            } else {
                match res {
                    Ok(paths) => {
                        j.status = JobStatus::Completed;
                        if !paths.is_empty() {
                            j.output_paths = paths;
                        }
                        if let Some(parent) = j.output_paths.first().and_then(|f| PathBuf::from(f).parent().map(|x| x.to_path_buf())) {
                            j.folder = parent.to_string_lossy().to_string();
                        }
                        if let Some(t) = j.total {
                            j.downloaded = j.downloaded.max(t);
                        } else {
                            j.total = Some(j.downloaded);
                        }
                        j.phase = None;
                        j.error = None;
                        j.finished_at = Some(now_ms());
                        ok = true;
                    }
                    Err(e) => {
                        j.status = JobStatus::Failed;
                        j.error = Some(e);
                        j.phase = None;
                        j.finished_at = Some(now_ms());
                    }
                }
            }
            (j.clone(), ok)
        };
        self.emit(Event::Job { job: job.clone() });
        if ok {
            self.emit(Event::Finished { job });
        }
        self.mark_dirty();
        self.schedule();
    }
}

fn g_running_has(ids: &[String], id: &str) -> bool {
    ids.iter().any(|x| x == id)
}

/// Classification for add(): torrent / audio / media host / file extension, else a quick look at the server.
pub async fn classify_kind(url: &str, req: &AddRequest, may_probe: bool) -> JobKind {
    if classify::is_torrent(url) {
        return JobKind::Torrent;
    }
    if req.audio_format.as_deref().map(|a| !a.is_empty()).unwrap_or(false) {
        return JobKind::Audio;
    }
    if classify::looks_like_media_page(url) {
        return JobKind::Video;
    }
    if classify::looks_like_file(url) || !may_probe || !(url.starts_with("http://") || url.starts_with("https://")) {
        return JobKind::File;
    }
    match http::quick_head(url, req).await {
        Ok(h) if h.is_html() => match crate::media::ytdlp::probe(url, req).await {
            Ok(i) if i.error.is_none() && i.kind != Some(JobKind::File) => JobKind::Video,
            _ => JobKind::File,
        },
        _ => JobKind::File,
    }
}

fn file_info(url: &str, h: &http::Head) -> LinkInfo {
    let filename = h.filename.clone().or_else(|| names::from_url(&h.final_url)).or_else(|| names::from_url(url));
    LinkInfo {
        url: url.into(),
        kind: Some(JobKind::File),
        title: filename.clone(),
        site: classify::host(url),
        filesize: h.total,
        filename,
        ..Default::default()
    }
}

fn expand_home(p: &str) -> String {
    if let Some(rest) = p.strip_prefix("~/").or_else(|| p.strip_prefix("~\\")) {
        if let Some(h) = dirs::home_dir() {
            return h.join(rest).to_string_lossy().to_string();
        }
    }
    p.to_string()
}

/// After remove: partial files always go; finished files go to the Recycle Bin when asked.
fn cleanup_files(job: &Job, delete_files: bool) {
    let paths: Vec<PathBuf> = job.output_paths.iter().map(PathBuf::from).collect();
    let kind = job.kind;
    let status = job.status;
    std::thread::spawn(move || {
        // give a cancelled task a moment to close its files
        std::thread::sleep(Duration::from_millis(300));
        for p in &paths {
            if kind == JobKind::File {
                http::delete_partial(p);
            }
            if delete_files && p.exists() && (status == JobStatus::Completed || status == JobStatus::Seeding || kind != JobKind::File) {
                if trash::delete(p).is_err() {
                    // no Recycle Bin (network drive...): leave the file rather than delete it for good
                }
            }
        }
    });
}
