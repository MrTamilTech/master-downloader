#ifndef CTORRENT_H
#define CTORRENT_H

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque libtorrent session.
typedef struct ct_session ct_session;

/// Every function returning char* returns a malloc'd UTF-8 JSON string; free it with ct_free.

/// settings_json: {"listen_port":int,"dht":bool,"lsd":bool,"upnp":bool,"natpmp":bool,
///  "outgoing_interfaces":"en0,en9","download_limit":int,"upload_limit":int,
///  "max_connections":int,"state_path":"/path/session.state","encryption":bool}
ct_session *ct_session_new(const char *settings_json);
void ct_session_apply(ct_session *s, const char *settings_json);
/// Saves resume data for every torrent into resume_dir, then saves DHT state and frees the session.
void ct_session_free(ct_session *s, const char *resume_dir);

/// add_json: {"magnet":"..."} or {"torrent_path":"..."}, plus "save_path", "paused":bool,
///  "sequential":bool, "resume_path":"file.fastresume" (optional), "upload_mode":bool
/// Returns {"info_hash":"hex"} or {"error":"..."}.
char *ct_add(ct_session *s, const char *add_json);

/// Status of every torrent: [{info_hash,name,state,progress,total_wanted,total_wanted_done,
///  total_done,total_size,download_rate,upload_rate,num_peers,num_seeds,has_metadata,paused,
///  finished,seeding,save_path,total_upload,total_download,ratio,error}]
char *ct_status_all(ct_session *s);
/// [{index,path,size,progress_bytes,priority}]
char *ct_files(ct_session *s, const char *info_hash);
/// [{ip,port,client,down_rate,up_rate,local_ip,progress,seed}]
char *ct_peers(ct_session *s, const char *info_hash);
/// priorities_json: [int,...] 0 = skip, 1..7 = priority
int ct_set_file_priorities(ct_session *s, const char *info_hash, const char *priorities_json);
int ct_pause(ct_session *s, const char *info_hash);
int ct_resume(ct_session *s, const char *info_hash);
int ct_set_sequential(ct_session *s, const char *info_hash, int on);
int ct_set_limits(ct_session *s, const char *info_hash, int download_limit, int upload_limit);
int ct_remove(ct_session *s, const char *info_hash, int delete_files);
/// Writes the torrent's .torrent file (once metadata exists) to path. 1 on success.
int ct_save_torrent_file(ct_session *s, const char *info_hash, const char *path);
/// Asks every torrent for resume data and writes <info_hash>.fastresume files into dir (blocking, bounded).
void ct_save_resume_all(ct_session *s, const char *dir);
/// Drains alerts; returns [{type,message,info_hash}] for important events (errors, finished, metadata).
char *ct_pop_events(ct_session *s);
/// Parses a .torrent file without adding it: {name,info_hash,total_size,files:[{index,path,size}]} or {error}.
char *ct_inspect_torrent(const char *torrent_path);

/// Additions ---------------------------------------------------------------------------------
/// settings_json may also carry "enc_mode":"prefer|require|off" and
///  "proxy_type":"none|socks4|socks5|socks5_pw|http|http_pw","proxy_host","proxy_port","proxy_user","proxy_pass".
/// {"pieces":N,"have":M,"map":[0..100 per bucket],"active":[0|1 per bucket]}, downsampled to <= buckets cells.
char *ct_piece_states(ct_session *s, const char *info_hash, int buckets);
/// [{url,tier,status,message,seeds,peers,fails}]
char *ct_trackers(ct_session *s, const char *info_hash);
/// trackers_json: {"urls":["...",...]} replaces the whole tracker list. 1 on success.
int ct_replace_trackers(ct_session *s, const char *info_hash, const char *trackers_json);
/// {"abs_path","size","piece_length","first_piece","last_piece","file_offset","num_pieces"} or {"error"}.
char *ct_stream_info(ct_session *s, const char *info_hash, int file_index);
/// Sequential download on and the file's priority raised to 7. 1 on success.
int ct_stream_prepare(ct_session *s, const char *info_hash, int file_index);
/// 1 if all pieces covering the byte range of the file are on disk, 0 if not, -1 on error.
int ct_have_range(ct_session *s, const char *info_hash, int file_index, long long offset, long long length);
/// Sets ascending piece deadlines from `offset` (plus the file's last two pieces); clear != 0 drops older deadlines.
int ct_stream_seek(ct_session *s, const char *info_hash, int file_index, long long offset, int window_pieces, int clear);
/// Loads an IP blocklist file (eMule .dat / P2P text) into the session ip_filter; "" clears. Returns rule count or -1.
int ct_set_blocklist(ct_session *s, const char *path);
/// Two-step form: parse (slow, no session needed) then apply (cheap swap). Free the handle when done.
typedef struct ct_blocklist ct_blocklist;
ct_blocklist *ct_blocklist_parse(const char *path);
int ct_blocklist_apply(ct_session *s, const ct_blocklist *b);
void ct_blocklist_free(ct_blocklist *b);
/// create_json: {"source","output","trackers":[],"web_seeds":[],"piece_size":0(auto),"private":bool,"comment"}
/// Blocking. Returns {"path","info_hash","total_size","files"} or {"error"}.
char *ct_create_torrent(const char *create_json);

void ct_free(char *p);

#ifdef __cplusplus
}
#endif

#endif
