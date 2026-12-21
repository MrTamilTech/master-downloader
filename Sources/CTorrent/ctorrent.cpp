// A small C interface over libtorrent-rasterbar 2.x for Master Downloader.
// JSON in, JSON out, so the Swift side stays free of C++.

#include "ctorrent.h"

#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/announce_entry.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/torrent_flags.hpp>

#include <algorithm>
#include <memory>

#include <chrono>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

namespace lt = libtorrent;

struct ct_session {
    lt::session ses;
    std::string state_path;
    std::mutex mu;
    explicit ct_session(lt::session_params &&p) : ses(std::move(p)) {}
};

// ---------- tiny JSON helpers (inputs come from Master Downloader itself) ----------

static size_t skip_ws(const std::string &s, size_t i) {
    while (i < s.size() && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++;
    return i;
}

static bool parse_string_at(const std::string &s, size_t &i, std::string &out) {
    if (i >= s.size() || s[i] != '"') return false;
    i++;
    out.clear();
    while (i < s.size() && s[i] != '"') {
        char c = s[i];
        if (c == '\\' && i + 1 < s.size()) {
            char n = s[++i];
            switch (n) {
                case 'n': out += '\n'; break;
                case 't': out += '\t'; break;
                case 'r': out += '\r'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'u': {
                    if (i + 4 < s.size()) {
                        unsigned cp = std::stoul(s.substr(i + 1, 4), nullptr, 16);
                        i += 4;
                        if (cp < 0x80) out += char(cp);
                        else if (cp < 0x800) { out += char(0xC0 | (cp >> 6)); out += char(0x80 | (cp & 0x3F)); }
                        else { out += char(0xE0 | (cp >> 12)); out += char(0x80 | ((cp >> 6) & 0x3F)); out += char(0x80 | (cp & 0x3F)); }
                    }
                    break;
                }
                default: out += n; break;
            }
        } else {
            out += c;
        }
        i++;
    }
    i++;  // closing quote
    return true;
}

// Finds the value position of a top-level-ish key. Good enough for our flat objects.
static bool find_key(const std::string &s, const char *key, size_t &pos) {
    std::string needle = std::string("\"") + key + "\"";
    size_t at = 0;
    while ((at = s.find(needle, at)) != std::string::npos) {
        size_t i = skip_ws(s, at + needle.size());
        if (i < s.size() && s[i] == ':') {
            pos = skip_ws(s, i + 1);
            return true;
        }
        at += needle.size();
    }
    return false;
}

static bool j_str(const std::string &s, const char *key, std::string &out) {
    size_t i;
    if (!find_key(s, key, i)) return false;
    return parse_string_at(s, i, out);
}

static bool j_int(const std::string &s, const char *key, long long &out) {
    size_t i;
    if (!find_key(s, key, i)) return false;
    if (i >= s.size() || !(s[i] == '-' || (s[i] >= '0' && s[i] <= '9'))) return false;
    out = std::strtoll(s.c_str() + i, nullptr, 10);
    return true;
}

static bool j_bool(const std::string &s, const char *key, bool &out) {
    size_t i;
    if (!find_key(s, key, i)) return false;
    if (s.compare(i, 4, "true") == 0) { out = true; return true; }
    if (s.compare(i, 5, "false") == 0) { out = false; return true; }
    return false;
}

static std::vector<int> parse_int_array(const std::string &s) {
    std::vector<int> v;
    size_t i = s.find('[');
    if (i == std::string::npos) return v;
    i++;
    while (i < s.size() && s[i] != ']') {
        i = skip_ws(s, i);
        if (s[i] == '-' || (s[i] >= '0' && s[i] <= '9')) {
            char *end = nullptr;
            v.push_back(int(std::strtol(s.c_str() + i, &end, 10)));
            i = size_t(end - s.c_str());
        } else {
            i++;
        }
    }
    return v;
}

static std::vector<std::string> parse_str_array(const std::string &s, const char *key) {
    std::vector<std::string> v;
    size_t i;
    if (!find_key(s, key, i) || i >= s.size() || s[i] != '[') return v;
    i++;
    while (i < s.size() && s[i] != ']') {
        i = skip_ws(s, i);
        if (i < s.size() && s[i] == '"') {
            std::string str;
            parse_string_at(s, i, str);
            v.push_back(str);
        } else {
            i++;
        }
    }
    return v;
}

static std::string esc(const std::string &in) {
    std::string o;
    o.reserve(in.size() + 2);
    o += '"';
    for (unsigned char c : in) {
        switch (c) {
            case '"': o += "\\\""; break;
            case '\\': o += "\\\\"; break;
            case '\n': o += "\\n"; break;
            case '\r': o += "\\r"; break;
            case '\t': o += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\u%04x", c);
                    o += buf;
                } else {
                    o += char(c);
                }
        }
    }
    o += '"';
    return o;
}

static char *dup(const std::string &s) {
    char *p = static_cast<char *>(std::malloc(s.size() + 1));
    std::memcpy(p, s.c_str(), s.size() + 1);
    return p;
}

static std::string hash_hex(const lt::torrent_handle &h) {
    std::stringstream ss;
    ss << h.info_hashes().get_best();
    return ss.str();
}

static bool find_handle(ct_session *s, const char *info_hash, lt::torrent_handle &out) {
    std::string want(info_hash ? info_hash : "");
    for (auto const &h : s->ses.get_torrents()) {
        if (hash_hex(h) == want) {
            out = h;
            return true;
        }
    }
    return false;
}

static std::vector<char> read_file(const std::string &path) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return {};
    return std::vector<char>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

static bool write_file(const std::string &path, const std::vector<char> &buf) {
    std::ofstream f(path, std::ios::binary | std::ios::trunc);
    if (!f) return false;
    f.write(buf.data(), std::streamsize(buf.size()));
    return bool(f);
}

static lt::settings_pack make_pack(const std::string &js, bool initial) {
    lt::settings_pack p;
    if (initial) {
        p.set_int(lt::settings_pack::alert_mask,
                  lt::alert_category::error | lt::alert_category::status | lt::alert_category::storage);
        p.set_str(lt::settings_pack::user_agent, "Master Downloader/3.0 libtorrent/2.1");
        p.set_str(lt::settings_pack::dht_bootstrap_nodes,
                  "dht.libtorrent.org:25401,router.bittorrent.com:6881,router.utorrent.com:6881,dht.transmissionbt.com:6881");
        p.set_int(lt::settings_pack::active_downloads, 8);
        p.set_int(lt::settings_pack::active_seeds, 8);
        p.set_int(lt::settings_pack::active_limit, 30);
    }
    long long port;
    if (j_int(js, "listen_port", port)) {
        std::string li = "0.0.0.0:" + std::to_string(port) + ",[::]:" + std::to_string(port);
        p.set_str(lt::settings_pack::listen_interfaces, li);
    }
    bool b;
    if (j_bool(js, "dht", b)) p.set_bool(lt::settings_pack::enable_dht, b);
    if (j_bool(js, "lsd", b)) p.set_bool(lt::settings_pack::enable_lsd, b);
    if (j_bool(js, "upnp", b)) p.set_bool(lt::settings_pack::enable_upnp, b);
    if (j_bool(js, "natpmp", b)) p.set_bool(lt::settings_pack::enable_natpmp, b);
    if (j_bool(js, "encryption", b)) {
        int pol = b ? lt::settings_pack::pe_enabled : lt::settings_pack::pe_disabled;
        p.set_int(lt::settings_pack::out_enc_policy, pol);
        p.set_int(lt::settings_pack::in_enc_policy, pol);
    }
    std::string str;
    // enc_mode (prefer | require | off) takes precedence over the old bool.
    if (j_str(js, "enc_mode", str)) {
        int pol = str == "require" ? lt::settings_pack::pe_forced
                : str == "off" ? lt::settings_pack::pe_disabled : lt::settings_pack::pe_enabled;
        p.set_int(lt::settings_pack::out_enc_policy, pol);
        p.set_int(lt::settings_pack::in_enc_policy, pol);
        p.set_int(lt::settings_pack::allowed_enc_level, lt::settings_pack::pe_both);
    }
    // Proxy: proxy_type none | socks4 | socks5 | socks5_pw | http | http_pw
    if (j_str(js, "proxy_type", str)) {
        int t = lt::settings_pack::none;
        if (str == "socks4") t = lt::settings_pack::socks4;
        else if (str == "socks5") t = lt::settings_pack::socks5;
        else if (str == "socks5_pw") t = lt::settings_pack::socks5_pw;
        else if (str == "http") t = lt::settings_pack::http;
        else if (str == "http_pw") t = lt::settings_pack::http_pw;
        p.set_int(lt::settings_pack::proxy_type, t);
        bool on = t != lt::settings_pack::none;
        std::string host, user, pass;
        long long pport = 0;
        j_str(js, "proxy_host", host);
        j_str(js, "proxy_user", user);
        j_str(js, "proxy_pass", pass);
        j_int(js, "proxy_port", pport);
        p.set_str(lt::settings_pack::proxy_hostname, host);
        p.set_int(lt::settings_pack::proxy_port, int(pport));
        p.set_str(lt::settings_pack::proxy_username, user);
        p.set_str(lt::settings_pack::proxy_password, pass);
        p.set_bool(lt::settings_pack::proxy_hostnames, on);
        p.set_bool(lt::settings_pack::proxy_peer_connections, on);
        p.set_bool(lt::settings_pack::proxy_tracker_connections, on);
    }
    // Several interfaces → libtorrent binds outgoing peer connections to them round-robin:
    // that is how torrents use Wi-Fi and Ethernet together.
    if (j_str(js, "outgoing_interfaces", str)) p.set_str(lt::settings_pack::outgoing_interfaces, str);
    if (j_bool(js, "outgoing_utp", b)) p.set_bool(lt::settings_pack::enable_outgoing_utp, b);
    long long n;
    if (j_int(js, "download_limit", n)) p.set_int(lt::settings_pack::download_rate_limit, int(n));
    if (j_int(js, "upload_limit", n)) p.set_int(lt::settings_pack::upload_rate_limit, int(n));
    if (j_int(js, "max_connections", n)) p.set_int(lt::settings_pack::connections_limit, int(n));
    if (j_int(js, "active_downloads", n)) p.set_int(lt::settings_pack::active_downloads, int(n));
    return p;
}

// ---------- API ----------

extern "C" ct_session *ct_session_new(const char *settings_json) {
    try {
        std::string js(settings_json ? settings_json : "{}");
        std::string state_path;
        j_str(js, "state_path", state_path);
        lt::session_params params;
        if (!state_path.empty()) {
            auto buf = read_file(state_path);
            if (!buf.empty()) {
                try {
                    params = lt::read_session_params(buf, lt::session_handle::save_dht_state);
                } catch (...) {
                }
            }
        }
        lt::settings_pack pack = make_pack(js, true);
        params.settings = pack;
        auto *s = new ct_session(std::move(params));
        s->ses.apply_settings(pack);
        s->state_path = state_path;
        return s;
    } catch (...) {
        return nullptr;
    }
}

extern "C" void ct_session_apply(ct_session *s, const char *settings_json) {
    if (!s) return;
    try {
        s->ses.apply_settings(make_pack(std::string(settings_json ? settings_json : "{}"), false));
    } catch (...) {
    }
}

extern "C" void ct_save_resume_all(ct_session *s, const char *dir) {
    if (!s || !dir) return;
    std::lock_guard<std::mutex> lock(s->mu);
    std::string d(dir);
    int outstanding = 0;
    for (auto const &h : s->ses.get_torrents()) {
        if (!h.is_valid()) continue;
        h.save_resume_data(lt::torrent_handle::save_info_dict | lt::torrent_handle::only_if_modified);
        outstanding++;
    }
    auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
    while (outstanding > 0 && std::chrono::steady_clock::now() < deadline) {
        if (!s->ses.wait_for_alert(std::chrono::milliseconds(500))) continue;
        std::vector<lt::alert *> alerts;
        s->ses.pop_alerts(&alerts);
        for (lt::alert *a : alerts) {
            if (auto *rd = lt::alert_cast<lt::save_resume_data_alert>(a)) {
                outstanding--;
                auto buf = lt::write_resume_data_buf(rd->params);
                std::stringstream ss;
                ss << rd->params.info_hashes.get_best();
                write_file(d + "/" + ss.str() + ".fastresume", buf);
            } else if (lt::alert_cast<lt::save_resume_data_failed_alert>(a)) {
                outstanding--;
            }
        }
    }
}

extern "C" void ct_session_free(ct_session *s, const char *resume_dir) {
    if (!s) return;
    try {
        if (resume_dir) ct_save_resume_all(s, resume_dir);
        if (!s->state_path.empty()) {
            auto buf = lt::write_session_params_buf(s->ses.session_state(lt::session_handle::save_dht_state));
            write_file(s->state_path, buf);
        }
    } catch (...) {
    }
    delete s;
}

extern "C" char *ct_add(ct_session *s, const char *add_json) {
    if (!s) return dup("{\"error\":\"no session\"}");
    try {
        std::string js(add_json ? add_json : "{}");
        lt::add_torrent_params p;
        lt::error_code ec;
        std::string resume, magnet, tpath, save;
        bool have_resume = false;
        if (j_str(js, "resume_path", resume)) {
            auto buf = read_file(resume);
            if (!buf.empty()) {
                p = lt::read_resume_data(buf, ec);
                have_resume = !ec;
                ec.clear();
            }
        }
        if (!have_resume) {
            if (j_str(js, "magnet", magnet)) {
                p = lt::parse_magnet_uri(magnet, ec);
                if (ec) return dup("{\"error\":" + esc("Invalid magnet link: " + ec.message()) + "}");
            } else if (j_str(js, "torrent_path", tpath)) {
                auto ti = std::make_shared<lt::torrent_info>(tpath, ec);
                if (ec) return dup("{\"error\":" + esc("Invalid .torrent file: " + ec.message()) + "}");
                p.ti = ti;
            } else {
                return dup("{\"error\":\"magnet or torrent_path required\"}");
            }
        }
        if (j_str(js, "save_path", save) && !save.empty()) p.save_path = save;
        bool paused = false, sequential = false;
        j_bool(js, "paused", paused);
        j_bool(js, "sequential", sequential);
        if (!have_resume) {
            p.flags &= ~lt::torrent_flags::auto_managed;
            if (paused) p.flags |= lt::torrent_flags::paused;
            else p.flags &= ~lt::torrent_flags::paused;
        }
        if (sequential) p.flags |= lt::torrent_flags::sequential_download;
        lt::torrent_handle h = s->ses.add_torrent(std::move(p), ec);
        if (ec) return dup("{\"error\":" + esc(ec.message()) + "}");
        return dup("{\"info_hash\":" + esc(hash_hex(h)) + "}");
    } catch (std::exception const &e) {
        return dup("{\"error\":" + esc(e.what()) + "}");
    }
}

static const char *state_name(lt::torrent_status::state_t st) {
    switch (st) {
        case lt::torrent_status::checking_files: return "checking";
        case lt::torrent_status::downloading_metadata: return "metadata";
        case lt::torrent_status::downloading: return "downloading";
        case lt::torrent_status::finished: return "finished";
        case lt::torrent_status::seeding: return "seeding";
        case lt::torrent_status::checking_resume_data: return "checking";
        default: return "unknown";
    }
}

extern "C" char *ct_status_all(ct_session *s) {
    if (!s) return dup("[]");
    std::string o = "[";
    bool first = true;
    try {
        for (auto const &h : s->ses.get_torrents()) {
            if (!h.is_valid()) continue;
            lt::torrent_status st = h.status();
            long long total_size = 0;
            if (st.has_metadata) {
                auto ti = h.torrent_file();
                if (ti) total_size = ti->total_size();
            }
            double ratio = st.all_time_download > 0 ? double(st.all_time_upload) / double(st.all_time_download) : 0.0;
            if (!first) o += ",";
            first = false;
            o += "{\"info_hash\":" + esc(hash_hex(h));
            o += ",\"name\":" + esc(st.name);
            o += ",\"state\":" + esc(state_name(st.state));
            o += ",\"progress\":" + std::to_string(st.progress);
            o += ",\"total_wanted\":" + std::to_string(st.total_wanted);
            o += ",\"total_wanted_done\":" + std::to_string(st.total_wanted_done);
            o += ",\"total_done\":" + std::to_string(st.total_done);
            o += ",\"total_size\":" + std::to_string(total_size);
            o += ",\"download_rate\":" + std::to_string(st.download_payload_rate);
            o += ",\"upload_rate\":" + std::to_string(st.upload_payload_rate);
            o += ",\"num_peers\":" + std::to_string(st.num_peers);
            o += ",\"num_seeds\":" + std::to_string(st.num_seeds);
            o += ",\"list_peers\":" + std::to_string(st.list_peers);
            o += ",\"has_metadata\":" + std::string(st.has_metadata ? "true" : "false");
            o += ",\"paused\":" + std::string((st.flags & lt::torrent_flags::paused) ? "true" : "false");
            o += ",\"finished\":" + std::string(st.is_finished ? "true" : "false");
            o += ",\"seeding\":" + std::string(st.is_seeding ? "true" : "false");
            o += ",\"save_path\":" + esc(st.save_path);
            o += ",\"total_upload\":" + std::to_string(st.all_time_upload);
            o += ",\"total_download\":" + std::to_string(st.all_time_download);
            o += ",\"ratio\":" + std::to_string(ratio);
            o += ",\"error\":" + esc(st.errc ? st.errc.message() : std::string());
            o += "}";
        }
    } catch (...) {
    }
    o += "]";
    return dup(o);
}

extern "C" char *ct_files(ct_session *s, const char *info_hash) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return dup("[]");
    try {
        auto ti = h.torrent_file();
        if (!ti) return dup("[]");
        lt::file_storage const &fs = ti->files();
        std::vector<std::int64_t> prog;
        h.file_progress(prog, lt::torrent_handle::piece_granularity);
        auto prios = h.get_file_priorities();
        std::string o = "[";
        bool first = true;
        for (lt::file_index_t i : fs.file_range()) {
            if (fs.pad_file_at(i)) continue;
            int idx = static_cast<int>(i);
            if (!first) o += ",";
            first = false;
            o += "{\"index\":" + std::to_string(idx);
            o += ",\"path\":" + esc(fs.file_path(i));
            o += ",\"size\":" + std::to_string(fs.file_size(i));
            o += ",\"progress_bytes\":" + std::to_string(idx < int(prog.size()) ? prog[size_t(idx)] : 0);
            int pr = idx < int(prios.size()) ? int(static_cast<std::uint8_t>(prios[size_t(idx)])) : 4;
            o += ",\"priority\":" + std::to_string(pr) + "}";
        }
        o += "]";
        return dup(o);
    } catch (...) {
        return dup("[]");
    }
}

extern "C" char *ct_peers(ct_session *s, const char *info_hash) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return dup("[]");
    try {
        std::vector<lt::peer_info> peers;
        h.get_peer_info(peers);
        std::string o = "[";
        bool first = true;
        for (auto const &p : peers) {
            if (!first) o += ",";
            first = false;
            o += "{\"ip\":" + esc(p.ip.address().to_string());
            o += ",\"port\":" + std::to_string(p.ip.port());
            o += ",\"client\":" + esc(p.client);
            o += ",\"down_rate\":" + std::to_string(p.payload_down_speed);
            o += ",\"up_rate\":" + std::to_string(p.payload_up_speed);
            o += ",\"local_ip\":" + esc(p.local_endpoint().address().to_string());
            o += ",\"progress\":" + std::to_string(p.progress);
            o += ",\"seed\":" + std::string((p.flags & lt::peer_info::seed) ? "true" : "false") + "}";
        }
        o += "]";
        return dup(o);
    } catch (...) {
        return dup("[]");
    }
}

extern "C" int ct_set_file_priorities(ct_session *s, const char *info_hash, const char *priorities_json) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    auto ints = parse_int_array(std::string(priorities_json ? priorities_json : "[]"));
    std::vector<lt::download_priority_t> v;
    v.reserve(ints.size());
    for (int x : ints) v.push_back(lt::download_priority_t{static_cast<std::uint8_t>(x < 0 ? 0 : (x > 7 ? 7 : x))});
    h.prioritize_files(v);
    return 1;
}

extern "C" int ct_pause(ct_session *s, const char *info_hash) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    h.unset_flags(lt::torrent_flags::auto_managed);
    h.pause(lt::torrent_handle::graceful_pause);
    return 1;
}

extern "C" int ct_resume(ct_session *s, const char *info_hash) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    h.unset_flags(lt::torrent_flags::auto_managed);
    h.resume();
    return 1;
}

extern "C" int ct_set_sequential(ct_session *s, const char *info_hash, int on) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    if (on) h.set_flags(lt::torrent_flags::sequential_download);
    else h.unset_flags(lt::torrent_flags::sequential_download);
    return 1;
}

extern "C" int ct_set_limits(ct_session *s, const char *info_hash, int download_limit, int upload_limit) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    h.set_download_limit(download_limit);
    h.set_upload_limit(upload_limit);
    return 1;
}

extern "C" int ct_remove(ct_session *s, const char *info_hash, int delete_files) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    s->ses.remove_torrent(h, delete_files ? lt::session_handle::delete_files : lt::remove_flags_t{});
    return 1;
}

extern "C" int ct_save_torrent_file(ct_session *s, const char *info_hash, const char *path) {
    lt::torrent_handle h;
    if (!s || !path || !find_handle(s, info_hash, h)) return 0;
    try {
        auto ti = h.torrent_file();
        if (!ti) return 0;
        lt::create_torrent ct(*ti);
        std::vector<char> buf;
        lt::bencode(std::back_inserter(buf), ct.generate());
        return write_file(path, buf) ? 1 : 0;
    } catch (...) {
        return 0;
    }
}

extern "C" char *ct_pop_events(ct_session *s) {
    if (!s) return dup("[]");
    std::unique_lock<std::mutex> lock(s->mu, std::try_to_lock);
    if (!lock.owns_lock()) return dup("[]");
    std::vector<lt::alert *> alerts;
    s->ses.pop_alerts(&alerts);
    std::string o = "[";
    bool first = true;
    auto push = [&](const char *type, std::string const &msg, std::string const &ih) {
        if (!first) o += ",";
        first = false;
        o += "{\"type\":" + esc(type) + ",\"message\":" + esc(msg) + ",\"info_hash\":" + esc(ih) + "}";
    };
    for (lt::alert *a : alerts) {
        if (auto *t = lt::alert_cast<lt::torrent_finished_alert>(a)) push("finished", a->message(), hash_hex(t->handle));
        else if (auto *m = lt::alert_cast<lt::metadata_received_alert>(a)) push("metadata", a->message(), hash_hex(m->handle));
        else if (auto *e = lt::alert_cast<lt::torrent_error_alert>(a)) push("error", a->message(), hash_hex(e->handle));
        else if (auto *f = lt::alert_cast<lt::file_error_alert>(a)) push("error", a->message(), hash_hex(f->handle));
        else if (lt::alert_cast<lt::listen_failed_alert>(a)) push("listen_failed", a->message(), "");
    }
    o += "]";
    return dup(o);
}

extern "C" char *ct_inspect_torrent(const char *torrent_path) {
    try {
        lt::error_code ec;
        lt::torrent_info ti(std::string(torrent_path ? torrent_path : ""), ec);
        if (ec) return dup("{\"error\":" + esc(ec.message()) + "}");
        std::stringstream ss;
        ss << ti.info_hashes().get_best();
        std::string o = "{\"name\":" + esc(ti.name()) + ",\"info_hash\":" + esc(ss.str()) +
                        ",\"total_size\":" + std::to_string(ti.total_size()) + ",\"files\":[";
        lt::file_storage const &fs = ti.files();
        bool first = true;
        for (lt::file_index_t i : fs.file_range()) {
            if (fs.pad_file_at(i)) continue;
            if (!first) o += ",";
            first = false;
            o += "{\"index\":" + std::to_string(static_cast<int>(i)) + ",\"path\":" + esc(fs.file_path(i)) +
                 ",\"size\":" + std::to_string(fs.file_size(i)) + "}";
        }
        o += "]}";
        return dup(o);
    } catch (std::exception const &e) {
        return dup("{\"error\":" + esc(e.what()) + "}");
    }
}


// ======================= torrent additions =======================

/// Pieces as ~`buckets` cells: {"pieces":N,"have":M,"map":[0..100,...],"active":[0|1,...]}.
extern "C" char *ct_piece_states(ct_session *s, const char *info_hash, int buckets) {
    static const char *empty = "{\"pieces\":0,\"have\":0,\"map\":[],\"active\":[]}";
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return dup(empty);
    try {
        lt::torrent_status st = h.status(lt::torrent_handle::query_pieces);
        int n = int(st.pieces.size());
        if (n == 0 || buckets <= 0) return dup(empty);
        int b = std::min(n, buckets);
        std::vector<int> pct(size_t(b), 0), act(size_t(b), 0);
        int have = 0;
        for (int i = 0; i < b; i++) {
            int lo = int(std::int64_t(i) * n / b), hi = int(std::int64_t(i + 1) * n / b);
            int c = 0;
            for (int p = lo; p < hi; p++) if (st.pieces.get_bit(lt::piece_index_t{p})) c++;
            have += c;
            pct[size_t(i)] = hi > lo ? c * 100 / (hi - lo) : 0;
        }
        std::vector<lt::partial_piece_info> q;
        h.get_download_queue(q);
        for (auto const &pp : q) {
            int p = static_cast<int>(pp.piece_index);
            int bi = int(std::int64_t(p) * b / n);
            if (bi >= 0 && bi < b) act[size_t(bi)] = 1;
        }
        std::string o = "{\"pieces\":" + std::to_string(n) + ",\"have\":" + std::to_string(have) + ",\"map\":[";
        for (int i = 0; i < b; i++) o += (i ? "," : "") + std::to_string(pct[size_t(i)]);
        o += "],\"active\":[";
        for (int i = 0; i < b; i++) o += (i ? "," : "") + std::to_string(act[size_t(i)]);
        o += "]}";
        return dup(o);
    } catch (...) {
        return dup(empty);
    }
}

/// [{url,tier,status,message,seeds,peers,fails}]
extern "C" char *ct_trackers(ct_session *s, const char *info_hash) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return dup("[]");
    try {
        std::string o = "[";
        bool first = true;
        for (auto const &t : h.trackers()) {
            std::string status = "Not contacted", msg;
            int seeds = -1, peers = -1, fails = 0;
            bool working = false, updating = false, tried = false;
            for (auto const &ep : t.endpoints) {
                auto const &ih = ep.info_hashes[lt::protocol_version::V1];
                if (ih.is_working()) working = true;
                if (ih.updating) updating = true;
                if (ih.start_sent || ih.fails > 0) tried = true;
                fails = std::max(fails, int(ih.fails));
                if (ih.scrape_complete >= 0) seeds = std::max(seeds, ih.scrape_complete);
                if (ih.scrape_incomplete >= 0) peers = std::max(peers, ih.scrape_incomplete);
                if (msg.empty() && !ih.message.empty()) msg = ih.message;
                if (msg.empty() && ih.last_error) msg = ih.last_error.message();
            }
            if (working) status = "Working";
            else if (updating) status = "Updating";
            else if (fails > 0 || (tried && !msg.empty())) status = "Error";
            else if (tried) status = "Contacting";
            if (!first) o += ",";
            first = false;
            o += "{\"url\":" + esc(t.url) + ",\"tier\":" + std::to_string(int(t.tier)) + ",\"status\":" + esc(status) +
                 ",\"message\":" + esc(msg) + ",\"seeds\":" + std::to_string(seeds) + ",\"peers\":" + std::to_string(peers) +
                 ",\"fails\":" + std::to_string(fails) + "}";
        }
        o += "]";
        return dup(o);
    } catch (...) {
        return dup("[]");
    }
}

/// trackers_json: {"urls":["...","..."]} (one tier each, in order).
extern "C" int ct_replace_trackers(ct_session *s, const char *info_hash, const char *trackers_json) {
    lt::torrent_handle h;
    if (!s || !find_handle(s, info_hash, h)) return 0;
    try {
        auto urls = parse_str_array(std::string(trackers_json ? trackers_json : "{}"), "urls");
        std::vector<lt::announce_entry> v;
        int tier = 0;
        for (auto const &u : urls) {
            lt::announce_entry e(u);
            e.tier = std::uint8_t(tier++);
            v.push_back(e);
        }
        h.replace_trackers(v);
        h.force_reannounce();
        return 1;
    } catch (...) {
        return 0;
    }
}

static bool stream_file(ct_session *s, const char *info_hash, int file_index, lt::torrent_handle &h,
                        std::shared_ptr<const lt::torrent_info> &ti) {
    if (!s || !find_handle(s, info_hash, h)) return false;
    ti = h.torrent_file();
    if (!ti) return false;
    return file_index >= 0 && file_index < ti->files().num_files();
}

/// {"abs_path","size","piece_length","first_piece","last_piece","file_offset","num_pieces"} or {"error"}
extern "C" char *ct_stream_info(ct_session *s, const char *info_hash, int file_index) {
    lt::torrent_handle h;
    std::shared_ptr<const lt::torrent_info> ti;
    if (!stream_file(s, info_hash, file_index, h, ti)) return dup("{\"error\":\"no such file (metadata missing?)\"}");
    try {
        lt::file_storage const &fs = ti->files();
        lt::file_index_t fi{file_index};
        std::int64_t off = fs.file_offset(fi), size = fs.file_size(fi);
        std::int64_t pl = ti->piece_length();
        std::string abs = h.status(lt::torrent_handle::query_save_path).save_path + "/" + fs.file_path(fi);
        std::string o = "{\"abs_path\":" + esc(abs) + ",\"size\":" + std::to_string(size) + ",\"piece_length\":" + std::to_string(pl) +
                        ",\"first_piece\":" + std::to_string(off / pl) + ",\"last_piece\":" + std::to_string(size > 0 ? (off + size - 1) / pl : off / pl) +
                        ",\"file_offset\":" + std::to_string(off) + ",\"num_pieces\":" + std::to_string(ti->num_pieces()) + "}";
        return dup(o);
    } catch (...) {
        return dup("{\"error\":\"stream info failed\"}");
    }
}

/// Sequential on, the file at top priority. 1 on success.
extern "C" int ct_stream_prepare(ct_session *s, const char *info_hash, int file_index) {
    lt::torrent_handle h;
    std::shared_ptr<const lt::torrent_info> ti;
    if (!stream_file(s, info_hash, file_index, h, ti)) return 0;
    h.set_flags(lt::torrent_flags::sequential_download);
    h.file_priority(lt::file_index_t{file_index}, lt::download_priority_t{7});
    return 1;
}

/// 1 when every piece covering [offset, offset+length) of the file is on disk, 0 if not, -1 on error.
extern "C" int ct_have_range(ct_session *s, const char *info_hash, int file_index, long long offset, long long length) {
    lt::torrent_handle h;
    std::shared_ptr<const lt::torrent_info> ti;
    if (!stream_file(s, info_hash, file_index, h, ti)) return -1;
    try {
        lt::file_storage const &fs = ti->files();
        std::int64_t base = fs.file_offset(lt::file_index_t{file_index});
        std::int64_t size = fs.file_size(lt::file_index_t{file_index});
        std::int64_t pl = ti->piece_length();
        if (length <= 0 || offset >= size) return 1;
        std::int64_t end = std::min<std::int64_t>(offset + length, size);
        for (std::int64_t p = (base + offset) / pl; p <= (base + end - 1) / pl; p++)
            if (!h.have_piece(lt::piece_index_t{int(p)})) return 0;
        return 1;
    } catch (...) {
        return -1;
    }
}

/// Moves the playback window: pieces from `offset` get ascending deadlines; the last two pieces of the
/// file (mp4 moov atom) get a later one. clear != 0 drops the previous deadlines first (a seek).
extern "C" int ct_stream_seek(ct_session *s, const char *info_hash, int file_index, long long offset, int window_pieces, int clear) {
    lt::torrent_handle h;
    std::shared_ptr<const lt::torrent_info> ti;
    if (!stream_file(s, info_hash, file_index, h, ti)) return 0;
    try {
        lt::file_storage const &fs = ti->files();
        std::int64_t base = fs.file_offset(lt::file_index_t{file_index});
        std::int64_t size = fs.file_size(lt::file_index_t{file_index});
        std::int64_t pl = ti->piece_length();
        if (offset < 0) offset = 0;
        if (offset >= size) offset = size > 0 ? size - 1 : 0;
        std::int64_t first = (base + offset) / pl;
        std::int64_t last = size > 0 ? (base + size - 1) / pl : first;
        if (clear) h.clear_piece_deadlines();
        if (window_pieces < 1) window_pieces = 1;
        for (int k = 0; k < window_pieces && first + k <= last; k++) {
            lt::piece_index_t p{int(first + k)};
            if (!h.have_piece(p)) h.set_piece_deadline(p, 100 + k * 150);
        }
        for (int k = 0; k < 2 && last - k >= first + window_pieces; k++) {
            lt::piece_index_t p{int(last - k)};
            if (!h.have_piece(p)) h.set_piece_deadline(p, 4000 + k * 500);
        }
        return 1;
    } catch (...) {
        return 0;
    }
}

// ---------- IP blocklist (eMule .dat, PeerGuardian P2P text, plain "a-b") ----------

static bool parse_v4(const std::string &in, std::uint32_t &out) {
    unsigned parts[4];
    int n = 0;
    size_t i = 0;
    while (i < in.size() && n < 4) {
        while (i < in.size() && in[i] == ' ') i++;
        if (i >= in.size() || in[i] < '0' || in[i] > '9') return false;
        unsigned v = 0;
        int digits = 0;
        while (i < in.size() && in[i] >= '0' && in[i] <= '9') { v = v * 10 + unsigned(in[i] - '0'); i++; digits++; if (digits > 3) return false; }
        if (v > 255) return false;
        parts[n++] = v;
        while (i < in.size() && in[i] == ' ') i++;
        if (n < 4) { if (i >= in.size() || in[i] != '.') return false; i++; }
    }
    if (n != 4) return false;
    out = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3];
    return true;
}

static bool parse_range(const std::string &line, std::uint32_t &a, std::uint32_t &b, bool &allowed) {
    allowed = false;
    std::string range;
    if (line.empty() || line[0] == '#' || line.compare(0, 2, "//") == 0) return false;
    size_t comma = line.find(',');
    if (comma != std::string::npos && line[0] >= '0' && line[0] <= '9') {
        // eMule: "a - b , level , name"
        range = line.substr(0, comma);
        size_t c2 = line.find(',', comma + 1);
        if (c2 != std::string::npos) {
            int level = std::atoi(line.c_str() + comma + 1);
            if (level >= 128) allowed = true;
        }
    } else if (line[0] >= '0' && line[0] <= '9') {
        range = line;
    } else {
        // P2P: "Name:a-b"
        size_t colon = line.rfind(':');
        if (colon == std::string::npos) return false;
        range = line.substr(colon + 1);
    }
    size_t dash = range.find('-');
    if (dash == std::string::npos) return false;
    std::string l = range.substr(0, dash), r = range.substr(dash + 1);
    while (!r.empty() && (r.back() == '\r' || r.back() == ' ')) r.pop_back();
    return parse_v4(l, a) && parse_v4(r, b);
}

struct ct_blocklist {
    lt::ip_filter f;
    int count = 0;
};

/// Parses a blocklist file (empty path = empty list) without touching any session. nullptr on error.
extern "C" ct_blocklist *ct_blocklist_parse(const char *path) {
    try {
        auto *b = new ct_blocklist();
        if (path && *path) {
            std::ifstream in(path);
            if (!in) { delete b; return nullptr; }
            std::string line;
            while (std::getline(in, line)) {
                std::uint32_t a, c;
                bool allowed;
                if (!parse_range(line, a, c, allowed) || allowed || c < a) continue;
                b->f.add_rule(lt::address_v4(a), lt::address_v4(c), lt::ip_filter::blocked);
                b->count++;
            }
        }
        return b;
    } catch (...) {
        return nullptr;
    }
}

/// Swaps the parsed filter into the session (s may be null: nothing to apply). Returns the rule count.
extern "C" int ct_blocklist_apply(ct_session *s, const ct_blocklist *b) {
    try {
        if (!b) return -1;
        if (s) s->ses.set_ip_filter(b->f);
        return b->count;
    } catch (...) {
        return -1;
    }
}

extern "C" void ct_blocklist_free(ct_blocklist *b) { delete b; }

/// Replaces the session IP filter with the rules in the file (empty path clears it). Returns the rule count, -1 on error.
extern "C" int ct_set_blocklist(ct_session *s, const char *path) {
    ct_blocklist *b = ct_blocklist_parse(path);
    int n = ct_blocklist_apply(s, b);
    ct_blocklist_free(b);
    return n;
}

// ---------- create torrent ----------

/// create_json: {"source":path,"output":path,"trackers":[...],"piece_size":0,"private":bool,"comment":"","web_seeds":[...]}
/// Returns {"path","info_hash","total_size","files"} or {"error"}. Blocking (hashes the data).
extern "C" char *ct_create_torrent(const char *create_json) {
    try {
        std::string js(create_json ? create_json : "{}");
        std::string src, out, comment;
        long long piece = 0;
        bool priv = false;
        j_str(js, "source", src);
        j_str(js, "output", out);
        j_str(js, "comment", comment);
        j_int(js, "piece_size", piece);
        j_bool(js, "private", priv);
        auto trackers = parse_str_array(js, "trackers");
        auto seeds = parse_str_array(js, "web_seeds");
        while (src.size() > 1 && src.back() == '/') src.pop_back();
        if (src.empty() || out.empty()) return dup("{\"error\":\"source and output required\"}");
        lt::file_storage fs;
        lt::add_files(fs, src);
        if (fs.num_files() == 0) return dup("{\"error\":\"Nothing to share: the folder has no files\"}");
        lt::create_torrent ct(fs, int(piece), lt::create_torrent::v1_only);
        int tier = 0;
        for (auto const &t : trackers) if (!t.empty()) ct.add_tracker(t, tier++);
        for (auto const &w : seeds) if (!w.empty()) ct.add_url_seed(w);
        ct.set_priv(priv);
        if (!comment.empty()) ct.set_comment(comment.c_str());
        ct.set_creator("Master Downloader");
        size_t slash = src.rfind('/');
        std::string parent = slash == std::string::npos ? "." : (slash == 0 ? "/" : src.substr(0, slash));
        lt::error_code ec;
        lt::set_piece_hashes(ct, parent, ec);
        if (ec) return dup("{\"error\":" + esc("Hashing failed: " + ec.message()) + "}");
        std::vector<char> buf;
        lt::bencode(std::back_inserter(buf), ct.generate());
        if (!write_file(out, buf)) return dup("{\"error\":\"Could not write the .torrent file\"}");
        lt::torrent_info ti(out, ec);
        if (ec) return dup("{\"error\":" + esc(ec.message()) + "}");
        std::stringstream ss;
        ss << ti.info_hashes().get_best();
        return dup("{\"path\":" + esc(out) + ",\"info_hash\":" + esc(ss.str()) + ",\"total_size\":" + std::to_string(ti.total_size()) +
                   ",\"files\":" + std::to_string(ti.num_files()) + "}");
    } catch (std::exception const &e) {
        return dup("{\"error\":" + esc(e.what()) + "}");
    }
}

extern "C" void ct_free(char *p) { std::free(p); }
