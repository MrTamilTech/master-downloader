//! Multi-network torrents.
//!
//! When 2+ networks are enabled (the same list HTTP downloads split over, `engine::net::routes`), every
//! outgoing peer connection is dialed over TCP only (no uTP) with its socket bound to one network's IPv4:
//! the network with the fewest live + pending peers. A network that keeps failing while another one works is
//! skipped for a while. With 0-1 networks the hook returns None and librqbit connects exactly as before.
//! The hook lives in our patched librqbit (vendor/librqbit/src/stream_connect.rs).
use crate::engine::net;
use parking_lot::Mutex;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// How often the list of networks is read again (cables, phones and settings change).
const REFRESH: Duration = Duration::from_secs(3);
/// Failed connects in a row before a network is skipped (only while it has no recent success and another network has).
const MAX_FAILS: u32 = 8;
/// How long a skipped network is left out.
const SKIP: Duration = Duration::from_secs(60);
/// "Another network works" = it connected to a peer this recently.
const RECENT_OK: Duration = Duration::from_secs(30);

struct Net {
    ip: Ipv4Addr,
    /// live connections + dials in progress
    peers: Arc<AtomicUsize>,
    fails: u32,
    last_ok: Option<Instant>,
    skip_until: Option<Instant>,
}

struct State {
    checked: Option<Instant>,
    nets: Vec<Net>,
}

static STATE: Mutex<State> = Mutex::new(State { checked: None, nets: Vec::new() });
/// Settings of the last torrent job, used when there is no running manager (tests).
static SETTINGS: Mutex<Option<crate::model::Settings>> = Mutex::new(None);

/// Remember the job's settings (the live manager's settings win when it runs).
pub fn set_settings(s: &crate::model::Settings) {
    *SETTINGS.lock() = Some(s.clone());
}

/// Install the hook into librqbit (once; later calls do nothing).
pub fn install() {
    let _ = librqbit::set_tcp_connect_hook(hook);
}

fn refresh(st: &mut State, now: Instant) {
    if st.checked.is_some_and(|t| now.duration_since(t) < REFRESH) {
        return;
    }
    st.checked = Some(now);
    let settings = crate::engine::manager::existing().map(|m| m.settings()).or_else(|| SETTINGS.lock().clone());
    let routes = settings.map(|s| net::routes(&s)).unwrap_or_default();
    let mut old = std::mem::take(&mut st.nets);
    // keep the counters of networks that are still there
    st.nets = routes
        .into_iter()
        .map(|r| match old.iter().position(|n| n.ip == r.ip) {
            Some(i) => old.swap_remove(i),
            None => Net { ip: r.ip, peers: Arc::new(AtomicUsize::new(0)), fails: 0, last_ok: None, skip_until: None },
        })
        .collect();
}

/// Index of the network for the next peer: fewest peers among the ones not skipped (all if every one is).
fn pick(nets: &[Net], now: Instant) -> Option<usize> {
    let load = |i: &usize| nets[*i].peers.load(Ordering::Relaxed);
    let usable: Vec<usize> = (0..nets.len()).filter(|i| nets[*i].skip_until.map_or(true, |t| now >= t)).collect();
    if usable.is_empty() { (0..nets.len()).min_by_key(load) } else { usable.into_iter().min_by_key(load) }
}

fn record(ip: Ipv4Addr, ok: bool) {
    let now = Instant::now();
    let mut st = STATE.lock();
    let other_ok = st.nets.iter().any(|n| n.ip != ip && n.last_ok.is_some_and(|t| now.duration_since(t) < RECENT_OK));
    let Some(n) = st.nets.iter_mut().find(|n| n.ip == ip) else { return };
    if ok {
        n.fails = 0;
        n.last_ok = Some(now);
        n.skip_until = None;
    } else {
        n.fails += 1;
        // peers often fail anyway: skip only a network that has stopped working while another one works
        let self_ok = n.last_ok.is_some_and(|t| now.duration_since(t) < RECENT_OK);
        if n.fails >= MAX_FAILS && other_ok && !self_ok {
            n.fails = 0;
            n.skip_until = Some(now + SKIP);
        }
    }
}

/// One peer on a network: counted while alive (pending dial or open connection).
struct PeerSlot(Arc<AtomicUsize>);
impl Drop for PeerSlot {
    fn drop(&mut self) { self.0.fetch_sub(1, Ordering::Relaxed); }
}

/// A dial in progress. If librqbit drops it (its connect timeout), that counts as a failure.
struct Dial { ip: Ipv4Addr, done: bool }
impl Drop for Dial {
    fn drop(&mut self) { if !self.done { record(self.ip, false); } }
}

fn hook(addr: SocketAddr) -> Option<librqbit::TcpConnectFuture> {
    // IPv6 peers: networks are chosen by IPv4 address, so those keep librqbit's own path.
    let SocketAddr::V4(_) = addr else { return None };
    let now = Instant::now();
    let (ip, peers) = {
        let mut st = STATE.lock();
        refresh(&mut st, now);
        if st.nets.len() < 2 {
            return None;
        }
        let i = pick(&st.nets, now)?;
        (st.nets[i].ip, st.nets[i].peers.clone())
    };
    peers.fetch_add(1, Ordering::Relaxed);
    let slot = PeerSlot(peers);
    Some(Box::pin(async move {
        let mut dial = Dial { ip, done: false };
        let res = async {
            let sock = tokio::net::TcpSocket::new_v4()?;
            sock.bind(SocketAddr::from((ip, 0)))?;
            sock.connect(addr).await
        }
        .await;
        dial.done = true;
        record(ip, res.is_ok());
        res.map(|s| (s, Box::new(slot) as librqbit::TcpConnectGuard))
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn net(ip: u8, peers: usize, skip: Option<Instant>) -> Net {
        Net { ip: Ipv4Addr::new(10, 0, 0, ip), peers: Arc::new(AtomicUsize::new(peers)), fails: 0, last_ok: None, skip_until: skip }
    }

    #[test]
    fn picks_fewest_peers_and_skips_failing() {
        let now = Instant::now();
        assert_eq!(pick(&[net(1, 5, None), net(2, 2, None), net(3, 9, None)], now), Some(1));
        let later = now + Duration::from_secs(10);
        assert_eq!(pick(&[net(1, 5, None), net(2, 2, Some(later))], now), Some(0));
        // all skipped: still connect, on the least loaded
        assert_eq!(pick(&[net(1, 5, Some(later)), net(2, 2, Some(later))], now), Some(1));
        assert_eq!(pick(&[], now), None);
    }
}
