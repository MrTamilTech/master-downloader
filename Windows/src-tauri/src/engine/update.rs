//! Asks GitHub for the newest release of this app. Nothing is sent along and nothing is installed.
use serde::Serialize;
use serde_json::Value;
use std::time::Duration;

const REPO: &str = "MrTamilTech/master-downloader";

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Release { pub version: String, pub page: String }

/// "3.10.0" -> [3, 10, 0]; None when it is not a version.
fn numbers(v: &str) -> Option<Vec<u32>> { v.split('-').next()?.split('.').map(|p| p.parse().ok()).collect() }

pub fn is_newer(a: &str, than: &str) -> bool {
    let (Some(mut x), Some(mut y)) = (numbers(a), numbers(than)) else { return false };
    let n = x.len().max(y.len());
    x.resize(n, 0);
    y.resize(n, 0);
    x > y
}

/// The newest finished release that has a Windows app in it: a release may be for the Mac only.
pub fn parse(list: &Value) -> Option<Release> {
    let mut best: Option<Release> = None;
    for r in list.as_array()? {
        if r["draft"] == true || r["prerelease"] == true { continue }
        let app = r["assets"].as_array().is_some_and(|a| a.iter().any(|f| f["name"].as_str().is_some_and(|n| n.ends_with("-windows-setup.exe"))));
        let Some(tag) = r["tag_name"].as_str().filter(|_| app) else { continue };
        let version = tag.strip_prefix('v').unwrap_or(tag).to_string();
        if numbers(&version).is_none() || best.as_ref().is_some_and(|b| !is_newer(&version, &b.version)) { continue }
        // Only ever a page of this repository, whatever the answer says.
        let page = r["html_url"].as_str().filter(|p| p.starts_with(&format!("https://github.com/{REPO}/"))).map(String::from)
            .unwrap_or_else(|| format!("https://github.com/{REPO}/releases"));
        best = Some(Release { version, page });
    }
    best
}

pub async fn latest() -> Result<Release, String> {
    let ask = async {
        let r = super::http::shared_client().get(format!("https://api.github.com/repos/{REPO}/releases?per_page=20"))
            .header("Accept", "application/vnd.github+json").header("User-Agent", crate::model::APP_NAME).send().await.ok()?;
        if !r.status().is_success() { return None }
        parse(&serde_json::from_slice(&r.bytes().await.ok()?).ok()?)
    };
    tokio::time::timeout(Duration::from_secs(20), ask).await.ok().flatten()
        .ok_or_else(|| "GitHub could not be asked. Check the internet connection and try again.".into())
}
