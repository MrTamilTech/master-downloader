//! Network interfaces usable for multi-network downloads.
use crate::model::{NetworkIface, Settings};
use std::net::{IpAddr, Ipv4Addr};

/// Adapter names that are never a real way to the internet.
const VIRTUAL: &[&str] = &[
    "loopback", "vethernet", "virtualbox", "vmware", "hyper-v", "vmnet", "vboxnet", "docker", "wsl", "tap-", "tun",
    "utun", "awdl", "llw", "bridge", "anpi", "gif", "stf", "ap1", "npcap", "teredo", "isatap", "bluetooth", "pseudo",
];

pub fn kind_of(name: &str) -> &'static str {
    let l = name.to_ascii_lowercase();
    if l.contains("wi-fi") || l.contains("wifi") || l.contains("wlan") || l.contains("wireless") || l.starts_with("wl") {
        "wifi"
    } else if l.contains("ethernet") || l.starts_with("eth") || l.starts_with("enp") || l.starts_with("eno") {
        "ethernet"
    } else if cfg!(target_os = "macos") && l == "en0" {
        "wifi"
    } else if cfg!(target_os = "macos") && l.starts_with("en") {
        "ethernet"
    } else {
        "other"
    }
}

fn is_virtual(name: &str) -> bool {
    let l = name.to_ascii_lowercase();
    // "lo0" can carry a normal-looking alias address (VPNs, sandboxes): never a real network.
    let loopback_name = l.strip_prefix("lo").map_or(false, |r| r.chars().all(|c| c.is_ascii_digit()));
    loopback_name || ["awdl", "llw", "bridge", "anpi", "gif", "stf"].iter().any(|p| l.starts_with(p)) || VIRTUAL.iter().any(|v| l.contains(v))
}

/// One usable network: name + the IPv4 address its sockets bind to.
#[derive(Clone, Debug)]
pub struct Route {
    pub name: String,
    pub ip: Ipv4Addr,
}

/// All up networks with an IPv4 (no loopback / link-local / virtual adapters), enabled flags from settings.
pub fn list(s: &Settings) -> Vec<NetworkIface> {
    let mut out: Vec<NetworkIface> = vec![];
    let Ok(addrs) = if_addrs::get_if_addrs() else { return out };
    // only names that have a usable IPv4
    for a in addrs.iter() {
        if a.is_loopback() || a.is_link_local() || is_virtual(&a.name) {
            continue;
        }
        let IpAddr::V4(v4) = a.ip() else { continue };
        if v4.is_unspecified() {
            continue;
        }
        if let Some(n) = out.iter_mut().find(|n| n.name == a.name) {
            n.addresses.push(v4.to_string());
        } else {
            out.push(NetworkIface {
                name: a.name.clone(),
                display_name: display_name(&a.name),
                kind: kind_of(&a.name).into(),
                addresses: vec![v4.to_string()],
                enabled: !s.disabled_networks.iter().any(|d| d == &a.name),
            });
        }
    }
    // global IPv6 addresses for display
    for a in addrs.iter() {
        if let IpAddr::V6(v6) = a.ip() {
            if a.is_loopback() || a.is_link_local() || (v6.segments()[0] & 0xffc0) == 0xfe80 {
                continue;
            }
            if let Some(n) = out.iter_mut().find(|n| n.name == a.name) {
                n.addresses.push(v6.to_string());
            }
        }
    }
    out
}

fn display_name(name: &str) -> String {
    if cfg!(target_os = "macos") {
        match kind_of(name) {
            "wifi" => return format!("Wi-Fi ({name})"),
            "ethernet" => return format!("Ethernet ({name})"),
            _ => {}
        }
    }
    name.to_string()
}

/// Networks to spread a download over: enabled ones, only when the user wants all networks and there are 2+.
pub fn routes(s: &Settings) -> Vec<Route> {
    if !s.use_all_networks {
        return vec![];
    }
    let r: Vec<Route> = list(s)
        .into_iter()
        .filter(|n| n.enabled)
        .filter_map(|n| n.addresses.iter().find_map(|a| a.parse::<Ipv4Addr>().ok()).map(|ip| Route { name: n.name, ip }))
        .collect();
    if r.len() >= 2 { r } else { vec![] }
}
