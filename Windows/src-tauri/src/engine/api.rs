//! Local JSON API on 127.0.0.1 (same routes and rules as the Mac app's APIServer.swift, so the Chrome extension,
//! the CLI and the MCP server work unchanged). Token in data_dir()/api.json, header X-MasterDL-Token.
//! Requests with an extension Origin need no token; any other Origin is refused; no Origin = token required.
use super::manager::{AddError, Manager};
use super::{classify, net};
use crate::model::*;
use axum::body::{Body, Bytes};
use axum::extract::{Path, Query, Request, State};
use axum::http::{header, HeaderValue, Method, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::Router;
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

struct ApiState {
    m: Arc<Manager>,
    token: String,
}

type St = State<Arc<ApiState>>;
type Q = Query<HashMap<String, String>>;

pub fn api_file() -> std::path::PathBuf {
    data_dir().join("api.json")
}

/// The token from api.json, or a new random 64-hex one.
pub fn load_or_create_token() -> String {
    if let Some(t) = std::fs::read(api_file())
        .ok()
        .and_then(|d| serde_json::from_slice::<Value>(&d).ok())
        .and_then(|v| v.get("token").and_then(|t| t.as_str()).map(String::from))
        .filter(|t| t.len() >= 32)
    {
        return t;
    }
    format!("{}{}", uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple())
}

pub async fn serve(m: Arc<Manager>) {
    let token = load_or_create_token();
    let base = api_port();
    let mut listener = None;
    for p in [base, base.wrapping_add(1), base.wrapping_add(2), base.wrapping_add(3)] {
        if let Ok(l) = tokio::net::TcpListener::bind(("127.0.0.1", p)).await {
            listener = Some((l, p));
            break;
        }
    }
    let Some((listener, port)) = listener else {
        eprintln!("Master Downloader: API port {base} is busy");
        return;
    };
    let info = json!({ "port": port, "token": token, "version": VERSION, "pid": std::process::id() });
    let _ = std::fs::write(api_file(), serde_json::to_vec_pretty(&info).unwrap_or_default());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(api_file(), std::fs::Permissions::from_mode(0o600));
    }
    let st = Arc::new(ApiState { m, token });
    let app = router(st);
    let _ = axum::serve(listener, app).await;
}

fn router(st: Arc<ApiState>) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/sites", get(sites))
        .route("/networks", get(networks))
        .route("/probe", post(probe))
        .route("/add", post(add))
        .route("/open", post(open))
        .route("/jobs", get(jobs))
        .route("/jobs/{id}", get(job).delete(delete_job))
        .route("/jobs/{id}/wait", get(wait))
        .route("/jobs/{id}/{action}", post(job_action))
        .fallback(|req: Request| async move {
            err(StatusCode::NOT_FOUND, &format!("Unknown endpoint {} {}", req.method(), req.uri().path()))
        })
        .layer(middleware::from_fn_with_state(st.clone(), guard))
        .with_state(st)
}

pub fn is_extension_origin(o: &str) -> bool {
    o.starts_with("chrome-extension://") || o.starts_with("moz-extension://") || o.starts_with("safari-web-extension://")
}

fn reply(status: StatusCode, v: Value) -> Response {
    let mut r = (status, axum::Json(v)).into_response();
    r.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    r
}

fn err(status: StatusCode, msg: &str) -> Response {
    reply(status, json!({ "error": msg }))
}

async fn guard(State(st): St, req: Request, next: Next) -> Response {
    let origin = req.headers().get(header::ORIGIN).and_then(|v| v.to_str().ok()).map(String::from);
    if let Some(o) = &origin {
        if !is_extension_origin(o) {
            return err(StatusCode::FORBIDDEN, "Origin not allowed");
        }
    }
    let mut resp = if req.method() == Method::OPTIONS {
        Response::builder().status(StatusCode::NO_CONTENT).body(Body::empty()).unwrap()
    } else {
        let needs_token = origin.is_none() && req.uri().path() != "/health";
        let given = req.headers().get("x-masterdl-token").and_then(|v| v.to_str().ok()).unwrap_or("");
        if needs_token && given != st.token {
            return err(
                StatusCode::UNAUTHORIZED,
                &format!("Missing or wrong X-MasterDL-Token (see {})", api_file().display()),
            );
        }
        next.run(req).await
    };
    if let Some(o) = origin {
        let h = resp.headers_mut();
        if let Ok(v) = HeaderValue::from_str(&o) {
            h.insert(header::ACCESS_CONTROL_ALLOW_ORIGIN, v);
        }
        h.insert(header::ACCESS_CONTROL_ALLOW_HEADERS, HeaderValue::from_static("Content-Type, X-MasterDL-Token"));
        h.insert(header::ACCESS_CONTROL_ALLOW_METHODS, HeaderValue::from_static("GET, POST, DELETE, OPTIONS"));
        h.insert("access-control-allow-private-network", HeaderValue::from_static("true"));
    }
    resp
}

fn body_json(b: &Bytes) -> Map<String, Value> {
    serde_json::from_slice::<Value>(b).ok().and_then(|v| v.as_object().cloned()).unwrap_or_default()
}

// ---------- encoding (Mac-compatible job shape) ----------

/// Status names the Mac API uses (the extension shows them).
pub fn mac_status(s: JobStatus) -> &'static str {
    match s {
        JobStatus::Queued => "queued",
        JobStatus::Active => "downloading",
        JobStatus::Paused => "paused",
        JobStatus::Completed => "completed",
        JobStatus::Failed => "failed",
        JobStatus::Canceled => "canceled",
        JobStatus::Seeding => "seeding",
    }
}

/// unix ms -> "2026-11-28T10:20:30Z"
pub fn iso8601(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let (days, rem) = (secs.div_euclid(86400), secs.rem_euclid(86400));
    // civil from days (Howard Hinnant)
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z", rem / 3600, rem % 3600 / 60, rem % 60)
}

pub fn encode_job(j: &Job) -> Value {
    let mut v = serde_json::to_value(j).unwrap_or(json!({}));
    let o = v.as_object_mut().unwrap();
    o.remove("request"); // holds cookies
    // jobs saved by older versions only have the bytes; speeds only mean something while it runs
    let mut nets = j.networks.clone();
    if nets.is_empty() {
        nets = j.per_network.iter().map(|(n, b)| (n.clone(), NetworkShare { bytes: *b, ..Default::default() })).collect();
    }
    if !j.status.is_active() {
        nets.values_mut().for_each(|n| (n.speed, n.streams) = (0.0, 0));
    }
    o.insert("networks".into(), json!(nets));
    let progress = match j.total {
        Some(t) if t > 0 => (j.downloaded as f64 / t as f64).min(1.0),
        _ => if j.status == JobStatus::Completed { 1.0 } else { 0.0 },
    };
    let first = j.output_paths.first().cloned();
    let filename = first.as_ref().and_then(|p| std::path::Path::new(p).file_name().map(|n| n.to_string_lossy().to_string()));
    o.insert("status".into(), json!(mac_status(j.status)));
    o.insert("progress".into(), json!(progress));
    o.insert("totalBytes".into(), json!(j.total));
    o.insert("downloadedBytes".into(), json!(j.downloaded));
    o.insert("filename".into(), json!(filename));
    o.insert("outputPath".into(), json!(first));
    o.insert("outputPaths".into(), json!(j.output_paths));
    o.insert("createdAt".into(), json!(iso8601(j.created_at)));
    o.insert("completedAt".into(), json!(j.finished_at.map(iso8601)));
    let name = filename.clone().unwrap_or_else(|| j.title.clone());
    o.insert("category".into(), json!(classify::category(&name, j.kind)));
    if let Some(t) = &j.torrent {
        o.insert("peers".into(), json!(t.peers));
        o.insert("infoHash".into(), json!(t.info_hash));
        o.insert("uploadSpeed".into(), json!(t.upload_speed));
        o.insert("uploaded".into(), json!(t.uploaded));
    }
    if let Some(a) = &j.request.audio_format {
        o.insert("audio_format".into(), json!(a));
    }
    v
}

fn encode_info(i: &LinkInfo) -> Value {
    let mut v = serde_json::to_value(i).unwrap_or(json!({}));
    let o = v.as_object_mut().unwrap();
    o.insert("size".into(), json!(i.filesize));
    o.insert("qualities".into(), json!(i.heights));
    o.insert("audioLanguages".into(), json!(i.audio_languages));
    v
}

// ---------- routes ----------

async fn health(State(st): St) -> Response {
    let nets = net::list(&st.m.settings()).len();
    reply(
        StatusCode::OK,
        json!({
            "ok": true, "app": APP_NAME, "version": VERSION, "networks": nets, "platform": "windows",
            "tools": { "ytdlp": crate::media::tools::ytdlp().is_some(), "ffmpeg": crate::media::tools::ffmpeg().is_some() }
        }),
    )
}

async fn sites() -> Response {
    reply(StatusCode::OK, json!({ "media_hosts": classify::MEDIA_HOSTS }))
}

async fn networks(State(st): St) -> Response {
    let list: Vec<Value> = st
        .m
        .networks()
        .iter()
        .map(|n| json!({ "name": n.name, "displayName": n.display_name, "type": n.kind, "addresses": n.addresses, "enabled": n.enabled }))
        .collect();
    reply(StatusCode::OK, json!({ "networks": list }))
}

async fn probe(State(st): St, b: Bytes) -> Response {
    let j = body_json(&b);
    let Some(url) = j.get("url").and_then(|u| u.as_str()) else { return err(StatusCode::BAD_REQUEST, "url required") };
    match st.m.probe(url).await {
        Ok(i) => reply(StatusCode::OK, encode_info(&i)),
        Err(e) => err(StatusCode::BAD_REQUEST, &e),
    }
}

/// "83.5", 83, "1:23", "1:02:03" -> seconds
pub fn seconds(v: Option<&Value>) -> Option<f64> {
    match v? {
        Value::Number(n) => n.as_f64(),
        Value::String(s) if !s.trim().is_empty() => {
            let mut t = 0.0;
            for p in s.trim().split(':') {
                t = t * 60.0 + p.trim().parse::<f64>().ok()?;
            }
            Some(t)
        }
        _ => None,
    }
}

/// The Mac /add JSON -> AddRequest.
pub fn parse_add(j: &Map<String, Value>) -> Result<AddRequest, String> {
    let s = |k: &str| j.get(k).and_then(|v| v.as_str()).map(String::from).filter(|x| !x.is_empty());
    let b = |k: &str| j.get(k).and_then(|v| v.as_bool());
    let mut urls: Vec<String> = vec![];
    if let Some(u) = s("url") {
        urls.push(u);
    }
    if let Some(list) = j.get("urls").and_then(|v| v.as_array()) {
        urls.extend(list.iter().filter_map(|u| u.as_str().map(String::from)));
    }
    if urls.is_empty() {
        return Err("url required".into());
    }
    let mut r = AddRequest { urls, ..Default::default() };
    r.kind = match s("kind").as_deref() {
        Some("file") => Some(JobKind::File),
        Some("video") => Some(JobKind::Video),
        Some("audio") => Some(JobKind::Audio),
        Some("torrent") => Some(JobKind::Torrent),
        _ => None,
    };
    r.quality = s("quality").or_else(|| j.get("quality").and_then(|v| v.as_i64()).map(|q| q.to_string()));
    r.container = s("container");
    r.precise_cut = b("precise").or(b("precise_cut"));
    r.subtitles = b("subtitles");
    r.audio_format = s("audio_format");
    if r.kind == Some(JobKind::Audio) && r.audio_format.is_none() {
        r.audio_format = None; // manager fills the default format
    }
    r.audio_language = s("audio_language");
    if r.audio_language.as_deref().is_some_and(|l| !crate::media::ytdlp::is_language(l)) {
        return Err("audio_language must be a language code such as en, hi or es-419".into());
    }
    r.format_id = s("format_id");
    r.live_from_start = b("live_from_start");
    let (cs, ce) = (seconds(j.get("clip_start")), seconds(j.get("clip_end")));
    if cs.is_some() || ce.is_some() {
        r.clips = vec![ClipRange { start: cs.unwrap_or(0.0), end: ce, name: None }];
    }
    if let Some(list) = j.get("clips").and_then(|v| v.as_array()) {
        let mut clips = vec![];
        for c in list {
            let Some(start) = seconds(c.get("start")) else { return Err("Every clip needs a start before its end (seconds or m:ss)".into()) };
            let end = seconds(c.get("end"));
            if matches!(end, Some(e) if e <= start) {
                return Err("Every clip needs a start before its end (seconds or m:ss)".into());
            }
            let name = c.get("label").or(c.get("name")).and_then(|l| l.as_str()).filter(|l| !l.is_empty()).map(String::from);
            clips.push(ClipRange { start, end, name });
        }
        r.clips = clips;
    }
    r.playlist_items = match j.get("playlist_items") {
        Some(Value::Array(a)) => {
            Some(a.iter().filter_map(|x| x.as_i64()).map(|x| x.to_string()).collect::<Vec<_>>().join(",")).filter(|s| !s.is_empty())
        }
        Some(Value::String(x)) if !x.is_empty() => Some(x.clone()),
        _ => None,
    };
    r.torrent_files = j
        .get("torrent_files")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().filter_map(|x| x.as_u64()).map(|x| x as usize).collect());
    r.folder = s("folder");
    r.filename = s("filename");
    r.start = Some(b("start").unwrap_or(true));
    r.cookies = s("cookies");
    r.referrer = s("referrer");
    if let Some(h) = j.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in h {
            let Some(v) = v.as_str() else { continue };
            match k.to_ascii_lowercase().as_str() {
                "user-agent" => r.user_agent = Some(v.into()),
                "referer" if r.referrer.is_none() => r.referrer = Some(v.into()),
                "cookie" if r.cookies.is_none() => r.cookies = Some(v.into()),
                _ => {}
            }
        }
    }
    if r.user_agent.is_none() {
        r.user_agent = s("user_agent");
    }
    Ok(r)
}

async fn add(State(st): St, b: Bytes) -> Response {
    let req = match parse_add(&body_json(&b)) {
        Ok(r) => r,
        Err(e) => return err(StatusCode::BAD_REQUEST, &e),
    };
    match st.m.add_checked(req).await {
        Ok(jobs) => {
            let list: Vec<Value> = jobs.iter().map(encode_job).collect();
            reply(StatusCode::OK, json!({ "job": list.first(), "jobs": list, "count": list.len() }))
        }
        Err(AddError::Duplicate(j)) => reply(
            StatusCode::CONFLICT,
            json!({ "error": AddError::Duplicate(j.clone()).message(), "job": encode_job(&j) }),
        ),
        Err(e) => err(StatusCode::BAD_REQUEST, &e.message()),
    }
}

async fn open(State(st): St, b: Bytes) -> Response {
    let j = body_json(&b);
    let Some(url) = j.get("url").and_then(|u| u.as_str()) else { return err(StatusCode::BAD_REQUEST, "url required") };
    let s = |k: &str| j.get(k).and_then(|v| v.as_str()).filter(|x| !x.is_empty()).map(String::from);
    st.m.request_open(OpenRequest {
        url: url.to_string(),
        action: s("action").unwrap_or_else(|| "add".into()),
        title: s("title"),
        start_at: seconds(j.get("start_at")).filter(|t| t.is_finite() && *t > 0.0),
        referrer: s("referrer"),
        cookies: s("cookies"),
    });
    reply(StatusCode::OK, json!({ "ok": true }))
}

async fn jobs(State(st): St, Query(q): Q) -> Response {
    let limit = q.get("limit").and_then(|l| l.parse::<usize>().ok()).unwrap_or(200);
    let mut list = st.m.jobs();
    if let Some(s) = q.get("status").filter(|s| !s.is_empty()) {
        list.retain(|j| mac_status(j.status) == s || serde_json::to_value(j.status).ok().and_then(|v| v.as_str().map(|x| x == s)).unwrap_or(false));
    }
    let out: Vec<Value> = list.iter().take(limit).map(encode_job).collect();
    reply(StatusCode::OK, json!({ "jobs": out }))
}

/// A full id or a unique prefix (the CLI shows 8 characters).
fn resolve(m: &Manager, s: &str) -> Result<String, Response> {
    let ids: Vec<String> = m.jobs().into_iter().map(|j| j.id).collect();
    if ids.iter().any(|i| i == s) {
        return Ok(s.to_string());
    }
    let l = s.to_ascii_lowercase();
    let matches: Vec<&String> = ids.iter().filter(|i| i.to_ascii_lowercase().starts_with(&l)).collect();
    match matches.len() {
        1 => Ok(matches[0].clone()),
        0 => Err(err(StatusCode::BAD_REQUEST, "No such job")),
        _ => Err(err(StatusCode::BAD_REQUEST, "Ambiguous id")),
    }
}

async fn job(State(st): St, Path(id): Path<String>) -> Response {
    let id = match resolve(&st.m, &id) {
        Ok(i) => i,
        Err(r) => return r,
    };
    match st.m.job(&id) {
        Some(j) => reply(StatusCode::OK, json!({ "job": encode_job(&j) })),
        None => err(StatusCode::BAD_REQUEST, "No such job"),
    }
}

async fn wait(State(st): St, Path(id): Path<String>, Query(q): Q) -> Response {
    let id = match resolve(&st.m, &id) {
        Ok(i) => i,
        Err(r) => return r,
    };
    let timeout = q.get("timeout").and_then(|t| t.parse::<f64>().ok()).unwrap_or(600.0).clamp(0.0, 3600.0);
    let deadline = Instant::now() + Duration::from_secs_f64(timeout);
    loop {
        let Some(j) = st.m.job(&id) else { return err(StatusCode::BAD_REQUEST, "No such job") };
        if j.status.is_finished() {
            return reply(StatusCode::OK, json!({ "job": encode_job(&j), "timed_out": false }));
        }
        if Instant::now() >= deadline {
            return reply(StatusCode::OK, json!({ "job": encode_job(&j), "timed_out": true }));
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

async fn job_action(State(st): St, Path((id, action)): Path<(String, String)>, b: Bytes) -> Response {
    let id = match resolve(&st.m, &id) {
        Ok(i) => i,
        Err(r) => return r,
    };
    match action.as_str() {
        "pause" => st.m.pause(&id),
        "resume" => st.m.resume(&id),
        "retry" => st.m.retry(&id),
        "link" => {
            let j = body_json(&b);
            let Some(url) = j.get("url").and_then(|u| u.as_str()).filter(|u| !u.is_empty()) else { return err(StatusCode::BAD_REQUEST, "url required") };
            if let Err(e) = st.m.refresh_link(&id, url).await {
                return err(StatusCode::BAD_REQUEST, &e);
            }
        }
        "move" => {
            let to = match body_json(&b).get("to").and_then(|t| t.as_str()).unwrap_or("").parse() {
                Ok(t) => t,
                Err(e) => { let e: String = e; return err(StatusCode::BAD_REQUEST, &e) }
            };
            if st.m.job(&id).map(|j| j.status) != Some(JobStatus::Queued) {
                return err(StatusCode::BAD_REQUEST, "Only downloads that wait in line can be moved");
            }
            st.m.move_in_queue(&[id.clone()], to);
        }
        _ => return err(StatusCode::NOT_FOUND, &format!("Unknown endpoint POST /jobs/{id}/{action}")),
    }
    match st.m.job(&id) {
        Some(j) => reply(StatusCode::OK, json!({ "job": encode_job(&j) })),
        None => reply(StatusCode::OK, json!({ "ok": true })),
    }
}

async fn delete_job(State(st): St, Path(id): Path<String>, Query(q): Q) -> Response {
    let id = match resolve(&st.m, &id) {
        Ok(i) => i,
        Err(r) => return r,
    };
    let del = matches!(q.get("delete_files").map(|s| s.as_str()), Some("1") | Some("true"));
    st.m.remove(&id, del);
    reply(StatusCode::OK, json!({ "ok": true }))
}
