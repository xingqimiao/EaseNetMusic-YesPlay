//! C-ABI JSON 桥接层：把 `ncm-api` 与 `ncm-core`（含一起听与逐字歌词）暴露给 YesPlayMusic Flutter 客户端。

use std::collections::VecDeque;
use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use ncm_api::{
    Client, Error as ApiError, ListenHeartbeat, ListenPlayCommand, QrStatus, Quality, Session,
    listen_together_share_url, parse_listen_together_link, qr_login_url,
};
use ncm_core::{ListenRoomState, lyrics};
use serde_json::{Value, json};
use tokio::runtime::Runtime;
use tokio::task::JoinHandle;

pub mod soda;

struct Bridge {
    rt: Runtime,
    api: Client,
    soda: Arc<soda::SodaBridge>,
    session_path: PathBuf,
    events: Mutex<VecDeque<String>>,
    lt_state: Mutex<Option<ListenRoomState>>,
    lt_task: Mutex<Option<JoinHandle<()>>>,
    /// Dart 侧播放器同步过来的本地状态 `(song_id, playing, position_ms)`
    lt_local: Mutex<(u64, bool, u64)>,
    lt_seq: AtomicU64,
}

static BRIDGE: OnceLock<Arc<Bridge>> = OnceLock::new();

impl Bridge {
    fn save_session(&self) {
        if let Some(dir) = self.session_path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let tmp = self.session_path.with_extension("tmp");
        if let Ok(bytes) = serde_json::to_vec_pretty(&self.api.session()) {
            if std::fs::write(&tmp, bytes).is_ok() {
                let _ = std::fs::rename(&tmp, &self.session_path);
            }
        }
    }

    fn push_event(&self, kind: &str, data: Value) {
        let s = json!({ "type": kind, "data": data }).to_string();
        let mut q = self.events.lock().unwrap();
        if q.len() >= 128 {
            q.pop_front();
        }
        q.push_back(s);
    }

    fn stop_lt_task(&self) {
        if let Some(h) = self.lt_task.lock().unwrap().take() {
            h.abort();
        }
    }

    fn start_lt_loop(self: &Arc<Self>) {
        self.stop_lt_task();
        let b = self.clone();
        let handle = self.rt.spawn(async move {
            let mut interval = tokio::time::interval(Duration::from_millis(2500));
            interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            let mut last_remote_song: Option<u64> = None;
            let mut last_song_push = std::time::Instant::now() - Duration::from_secs(30);
            let mut last_playlist: Vec<u64> = Vec::new();
            let mut last_cmd_seq: Option<u64> = None;
            let mut last_remote_playing: Option<bool> = None;
            loop {
                interval.tick().await;
                let Some(mut cur) = b.lt_state.lock().unwrap().clone() else {
                    break;
                };
                let (local_song, local_playing, local_pos) = *b.lt_local.lock().unwrap();
                match b
                    .api
                    .listen_together_heartbeat(&cur.room_id, local_song, local_playing, local_pos)
                    .await
                {
                    Ok(ListenHeartbeat::Ended) => {
                        *b.lt_state.lock().unwrap() = None;
                        b.push_event("room_changed", Value::Null);
                        b.push_event("notice", json!("对方已结束一起听房间"));
                        break;
                    }
                    Ok(ListenHeartbeat::Alive) => {}
                    Err(e) => {
                        tracing::debug!("lt heartbeat error: {e}");
                    }
                }

                if let Ok(status) = b.api.listen_together_status().await {
                    if !status.in_room {
                        *b.lt_state.lock().unwrap() = None;
                        b.push_event("room_changed", Value::Null);
                        b.push_event("notice", json!("一起听房间已关闭"));
                        break;
                    }
                    if let Some(room) = status.room {
                        if !room.users.is_empty() {
                            cur.users = room.users;
                        }
                    }
                    let pl = b.api.listen_together_sync_playlist(&cur.room_id).await.ok();
                    let pl_ids: Vec<u64> = pl
                        .as_ref()
                        .map(|p| p.display_ids.iter().copied().take(80).collect())
                        .unwrap_or_default();
                    let rsid_opt = status
                        .play
                        .song_id
                        .or_else(|| {
                            pl.as_ref().and_then(|p| {
                                p.current_song_id.or_else(|| p.display_ids.first().copied())
                            })
                        })
                        .filter(|&id| id > 0);
                    if let Some(rsid) = rsid_opt {
                    let rplay = status
                        .play
                        .playing
                        .or_else(|| pl.as_ref().and_then(|p| p.playing))
                        .unwrap_or(true);
                    let rpos = status
                        .play
                        .progress_ms
                        .or_else(|| pl.as_ref().and_then(|p| p.progress_ms))
                        .unwrap_or(0);
                    let cmd_seq = pl
                        .as_ref()
                        .and_then(|p| p.server_seq)
                        .or(status.play.client_seq);
                    cur.current_song_id = Some(rsid);
                    cur.remote_playing = rplay;
                    cur.remote_progress_ms = rpos;
                    *b.lt_state.lock().unwrap() = Some(cur.clone());
                    b.push_event("room_changed", json!(cur));

                    if !pl_ids.is_empty() && pl_ids != last_playlist {
                        last_playlist = pl_ids.clone();
                        last_remote_song = Some(rsid);
                        last_cmd_seq = cmd_seq;
                        last_remote_playing = Some(rplay);
                        last_song_push = std::time::Instant::now();
                        b.push_event(
                            "remote_playlist",
                            json!({
                                "songIds": pl_ids,
                                "currentSongId": rsid,
                                "playing": rplay,
                                "progressMs": rpos,
                            }),
                        );
                    } else if rsid > 0
                        && rsid != local_song
                        && (last_remote_song != Some(rsid)
                            || last_song_push.elapsed() >= Duration::from_secs(8))
                    {
                        last_remote_song = Some(rsid);
                        last_cmd_seq = cmd_seq;
                        last_remote_playing = Some(rplay);
                        last_song_push = std::time::Instant::now();
                        b.push_event(
                            "remote_song",
                            json!({
                                "songId": rsid,
                                "playing": rplay,
                                "progressMs": rpos,
                            }),
                        );
                    } else if rsid > 0
                        && rsid == local_song
                        && (cmd_seq != last_cmd_seq || last_remote_playing != Some(rplay))
                    {
                        last_cmd_seq = cmd_seq;
                        last_remote_playing = Some(rplay);
                        b.push_event(
                            "remote_playback",
                            json!({
                                "songId": rsid,
                                "playing": rplay,
                                "progressMs": rpos,
                            }),
                        );
                    }
                    } else {
                        *b.lt_state.lock().unwrap() = Some(cur.clone());
                        b.push_event("room_changed", json!(cur));
                    }
                }
            }
        });
        *self.lt_task.lock().unwrap() = Some(handle);
    }
}

fn cstr<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p).to_str().ok() }
}

fn into_c(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"interior nul"}"#).unwrap())
        .into_raw()
}

/// 初始化桥接层（传入应用数据目录），返回 0 表示成功。
#[unsafe(no_mangle)]
pub extern "C" fn ncm_init(support_dir: *const c_char) -> i32 {
    if BRIDGE.get().is_some() {
        return 0;
    }
    let Some(dir) = cstr(support_dir) else {
        return -1;
    };
    let session_path = PathBuf::from(dir).join("ncm_session.json");
    let session: Session = std::fs::read(&session_path)
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default();
    let Ok(rt) = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .thread_name("ncm-ffi-rt")
        .enable_all()
        .build()
    else {
        return -2;
    };
    let Ok(api) = Client::new(session) else {
        return -3;
    };
    api.set_real_ip(Some(ncm_core::random_cn_ip()));
    let soda = Arc::new(soda::SodaBridge::new(std::path::Path::new(dir)));
    let bridge = Arc::new(Bridge {
        rt,
        api,
        soda,
        session_path,
        events: Mutex::new(VecDeque::new()),
        lt_state: Mutex::new(None),
        lt_task: Mutex::new(None),
        lt_local: Mutex::new((0, false, 0)),
        lt_seq: AtomicU64::new(0),
    });
    bridge.save_session();
    let _ = BRIDGE.set(bridge);
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn ncm_free_str(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ncm_poll_event() -> *mut c_char {
    let Some(b) = BRIDGE.get() else {
        return std::ptr::null_mut();
    };
    let msg = b.events.lock().unwrap().pop_front();
    match msg {
        Some(s) => into_c(s),
        None => std::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ncm_call(op: *const c_char, args_json: *const c_char) -> *mut c_char {
    let Some(b) = BRIDGE.get().cloned() else {
        return into_c(json!({"ok":false,"code":"failed","error":"ncm_init not called"}).to_string());
    };
    let Some(op) = cstr(op) else {
        return into_c(json!({"ok":false,"code":"failed","error":"invalid op"}).to_string());
    };
    let args: Value = cstr(args_json)
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_else(|| json!({}));

    let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        b.rt.block_on(dispatch(b.clone(), op, args))
    }));
    match res {
        Ok(Ok(data)) => into_c(json!({ "ok": true, "data": data }).to_string()),
        Ok(Err((code, msg))) => into_c(json!({ "ok": false, "code": code, "error": msg }).to_string()),
        Err(_) => into_c(json!({ "ok": false, "code": "failed", "error": "internal panic in ncm_ffi" }).to_string()),
    }
}

type CallResult = std::result::Result<Value, (&'static str, String)>;

fn map_err(e: ApiError) -> (&'static str, String) {
    match &e {
        ApiError::Api { code: 301 | 302 | 401, msg } => ("signIn", msg.clone()),
        ApiError::Api { code, msg } => ("failed", format!("({code}) {msg}")),
        _ => ("failed", e.to_string()),
    }
}

fn req_u64(args: &Value, key: &str) -> std::result::Result<u64, (&'static str, String)> {
    args.get(key)
        .and_then(|v| v.as_u64().or_else(|| v.as_str()?.parse().ok()))
        .ok_or_else(|| ("failed", format!("missing `{key}`")))
}

fn parse_quality(s: &str) -> Quality {
    match s {
        "standard" => Quality::Standard,
        "high" | "higher" => Quality::ExHigh,
        "lossless" => Quality::Lossless,
        "hires" => Quality::HiRes,
        _ => Quality::ExHigh,
    }
}

async fn dispatch(b: Arc<Bridge>, op: &str, args: Value) -> CallResult {
    if let Some(soda_op) = op.strip_prefix("soda_") {
        let soda_bridge = b.soda.clone();
        let owned_op = soda_op.to_string();
        return tokio::task::spawn_blocking(move || soda::dispatch(&soda_bridge, &owned_op, args))
            .await
            .map_err(|e| ("failed", format!("soda task failed: {e}")))?;
    }
    let api = &b.api;
    match op {
        "qr_create" => {
            let key = api.qr_key().await.map_err(map_err)?;
            let url = qr_login_url(&key);
            Ok(json!({ "key": key, "url": url }))
        }
        "qr_check" => {
            let key = args["key"].as_str().unwrap_or_default();
            let st = api.qr_check(key).await.map_err(map_err)?;
            match st {
                QrStatus::Expired => Ok(json!({ "status": "expired" })),
                QrStatus::Waiting => Ok(json!({ "status": "waiting" })),
                QrStatus::Scanned {
                    nickname,
                    avatar_url,
                } => Ok(json!({
                    "status": "scanned",
                    "nickname": nickname,
                    "avatarUrl": avatar_url,
                })),
                QrStatus::Authorized => {
                    b.save_session();
                    Ok(json!({ "status": "authorized" }))
                }
                QrStatus::Other { code, message } => Ok(json!({
                    "status": "other",
                    "code": code,
                    "message": message,
                })),
            }
        }
        "account" => {
            let acc = api.account().await.map_err(map_err)?;
            Ok(json!(acc))
        }
        "logout" => {
            let _ = api.logout().await;
            b.save_session();
            Ok(json!({}))
        }
        "home" => {
            let rcmd = api.recommend_playlists(16).await.map_err(map_err)?;
            let daily = api.daily_songs().await.unwrap_or_default();
            let toplists = api.toplists().await.unwrap_or_default();
            Ok(json!({
                "recommendPlaylists": rcmd,
                "dailySongs": daily,
                "toplists": toplists,
            }))
        }
        "browse" => {
            let cat = args["cat"].as_str().unwrap_or("全部");
            let offset = args["offset"].as_u64().unwrap_or(0) as u32;
            let (playlists, total) = api.top_playlists(cat, "hot", offset, 30).await.map_err(map_err)?;
            let categories = api.playlist_categories().await.unwrap_or_default();
            let toplists = api.toplists().await.unwrap_or_default();
            Ok(json!({
                "playlists": playlists,
                "total": total,
                "categories": categories,
                "toplists": toplists,
            }))
        }
        "search" => {
            let query = args["query"].as_str().unwrap_or_default();
            let kind = args["kind"].as_str().unwrap_or("tracks");
            let offset = args["offset"].as_u64().unwrap_or(0) as u32;
            let limit = args["limit"].as_u64().unwrap_or(30) as u32;
            match kind {
                "albums" => {
                    let (albums, total) = api.search_albums(query, offset, limit).await.map_err(map_err)?;
                    let more = (offset as u64 + albums.len() as u64) < total;
                    Ok(json!({ "albums": albums, "total": total, "more": more }))
                }
                "artists" => {
                    let (artists, total) = api.search_artists(query, offset, limit).await.map_err(map_err)?;
                    let more = (offset as u64 + artists.len() as u64) < total;
                    Ok(json!({ "artists": artists, "total": total, "more": more }))
                }
                "playlists" => {
                    let (playlists, total) = api.search_playlists(query, offset, limit).await.map_err(map_err)?;
                    let more = (offset as u64 + playlists.len() as u64) < total;
                    Ok(json!({ "playlists": playlists, "total": total, "more": more }))
                }
                _ => {
                    let (tracks, total) = api.search_songs(query, limit, offset).await.map_err(map_err)?;
                    let more = (offset as u64 + tracks.len() as u64) < total;
                    Ok(json!({ "tracks": tracks, "total": total, "more": more }))
                }
            }
        }
        "suggest" => {
            let query = args["query"].as_str().unwrap_or_default();
            let list = api.search_suggest(query).await.unwrap_or_default();
            Ok(json!(list))
        }
        "hot_searches" => {
            let list = api.hot_searches().await.unwrap_or_default();
            let out: Vec<Value> = list
                .into_iter()
                .map(|(word, content)| json!({ "word": word, "content": content }))
                .collect();
            Ok(json!(out))
        }
        "recent" => {
            let list = api.recent_songs(100).await.map_err(map_err)?;
            let tracks: Vec<_> = list.into_iter().map(|r| r.song).collect();
            Ok(json!(tracks))
        }
        "liked_ids" => {
            let uid = req_u64(&args, "uid")?;
            let ids = api.liked_song_ids(uid).await.map_err(map_err)?;
            Ok(json!(ids))
        }
        "liked" => {
            let uid = req_u64(&args, "uid")?;
            let offset = args["offset"].as_u64().unwrap_or(0) as usize;
            let limit = args["limit"].as_u64().unwrap_or(100) as usize;
            let ids = api.liked_song_ids(uid).await.map_err(map_err)?;
            let total = ids.len();
            let slice: Vec<u64> = ids.into_iter().skip(offset).take(limit).collect();
            let tracks = if slice.is_empty() {
                vec![]
            } else {
                api.song_detail(&slice).await.map_err(map_err)?
            };
            let more = offset + tracks.len() < total;
            Ok(json!({ "tracks": tracks, "total": total, "more": more }))
        }
        "like" => {
            let id = req_u64(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            api.like_song(id, on).await.map_err(map_err)?;
            Ok(json!({}))
        }
        "album" => {
            let id = req_u64(&args, "id")?;
            let detail = api.album(id).await.map_err(map_err)?;
            let saved = api.album_subscribed(id).await.unwrap_or(false);
            Ok(json!({
                "album": detail.album,
                "songs": detail.songs,
                "saved": saved,
            }))
        }
        "artist" => {
            let id = req_u64(&args, "id")?;
            let detail = api.artist(id).await.map_err(map_err)?;
            let (albums, _) = api.artist_albums(id, 0, 40).await.unwrap_or_default();
            Ok(json!({
                "artist": detail.artist,
                "hotSongs": detail.hot_songs,
                "albums": albums,
            }))
        }
        "save_album" => {
            let id = req_u64(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            api.set_album_subscribed(id, on).await.map_err(map_err)?;
            Ok(json!({}))
        }
        "follow_artist" => {
            let id = req_u64(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            api.set_artist_followed(id, on).await.map_err(map_err)?;
            Ok(json!({}))
        }
        "saved_albums" => {
            let offset = args["offset"].as_u64().unwrap_or(0) as u32;
            let limit = args["limit"].as_u64().unwrap_or(50) as u32;
            let albums = api.saved_albums(offset, limit).await.map_err(map_err)?;
            Ok(json!(albums))
        }
        "playlists" => {
            let uid = req_u64(&args, "uid")?;
            let list = api.user_playlists(uid, 500, 0).await.map_err(map_err)?;
            Ok(json!(list))
        }
        "playlist" => {
            let id = req_u64(&args, "id")?;
            let detail = api.playlist_detail(id).await.map_err(map_err)?;
            Ok(json!(detail))
        }
        "create_playlist" => {
            let name = args["name"].as_str().unwrap_or("新建歌单");
            let private = args["private"].as_bool().unwrap_or(false);
            let p = api.create_playlist(name, private).await.map_err(map_err)?;
            Ok(json!(p))
        }
        "save_playlist" => {
            let id = req_u64(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            api.set_playlist_subscribed(id, on).await.map_err(map_err)?;
            Ok(json!({}))
        }
        "playlist_tracks" => {
            let pid = req_u64(&args, "playlistId")?;
            let add = args["add"].as_bool().unwrap_or(true);
            let ids: Vec<u64> = args["songIds"]
                .as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.as_u64().or_else(|| x.as_str()?.parse().ok()))
                        .collect()
                })
                .unwrap_or_default();
            api.playlist_tracks(pid, &ids, add).await.map_err(map_err)?;
            Ok(json!({}))
        }
        "lyrics" => {
            let id = req_u64(&args, "id")?;
            let l = api.lyrics(id).await.map_err(map_err)?;
            let merged = lyrics::merge_all(&l.lrc, &l.translation, &l.yrc, &l.yrc_translation);
            Ok(json!(merged))
        }
        "similar" => {
            let id = req_u64(&args, "id")?;
            let songs = api.similar_songs(id).await.map_err(map_err)?;
            Ok(json!(songs))
        }
        "comments" => {
            let id = req_u64(&args, "id")?;
            let offset = args["offset"].as_u64().unwrap_or(0) as u32;
            let before = args["beforeMs"].as_u64().unwrap_or(0);
            let c = api.song_comments(id, 30, offset, before).await.map_err(map_err)?;
            Ok(json!(c))
        }
        "stream" => {
            let id = req_u64(&args, "id")?;
            let q = parse_quality(args["quality"].as_str().unwrap_or("high"));
            let u = api.song_url(id, q).await.map_err(map_err)?;
            let Some(url) = u.url.filter(|s| !s.is_empty()) else {
                return Err(("unavailable", "暂无可用音源（可能需要会员或无版权）".into()));
            };
            Ok(json!({
                "url": url,
                "format": u.format,
                "level": u.level,
                "br": u.br,
                "freeTrial": u.free_trial.is_some_and(|v| !v.is_null()),
            }))
        }
        "song_detail" => {
            let ids: Vec<u64> = args["ids"]
                .as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.as_u64().or_else(|| x.as_str()?.parse().ok()))
                        .collect()
                })
                .unwrap_or_default();
            let songs = if ids.is_empty() {
                vec![]
            } else {
                api.song_detail(&ids).await.map_err(map_err)?
            };
            Ok(json!(songs))
        }
        // ---------- 一起听 ----------
        "lt_create" => {
            let acc = api
                .account()
                .await
                .map_err(map_err)?
                .ok_or(("signIn", "请先登录网易云账号".to_owned()))?;
            let created = api.listen_together_room_create().await.map_err(map_err)?;
            let checked = api
                .listen_together_room_check(&created.room_id)
                .await
                .unwrap_or(created);
            let (local_song, local_playing, local_pos) = *b.lt_local.lock().unwrap();
            let st = ListenRoomState {
                in_room: true,
                room_id: checked.room_id.clone(),
                inviter_id: Some(acc.user_id),
                share_url: listen_together_share_url(
                    &checked.room_id,
                    acc.user_id,
                    (local_song > 0).then_some(local_song),
                ),
                is_host: true,
                users: checked.users,
                current_song_id: (local_song > 0).then_some(local_song),
                remote_playing: local_playing,
                remote_progress_ms: local_pos,
            };
            *b.lt_state.lock().unwrap() = Some(st.clone());
            b.push_event("room_changed", json!(st));
            b.start_lt_loop();
            Ok(json!(st))
        }
        "lt_join" => {
            let raw = args["link"].as_str().unwrap_or_default();
            let parsed = parse_listen_together_link(raw)
                .ok_or(("failed", "无法识别一起听链接或房间号".to_owned()))?;
            api.listen_together_accept(&parsed.room_id, parsed.inviter_id)
                .await
                .map_err(map_err)?;
            let info = api
                .listen_together_room_check(&parsed.room_id)
                .await
                .unwrap_or_default();
            let status = api.listen_together_status().await.ok();
            let inviter = parsed
                .inviter_id
                .or(info.inviter_id)
                .or_else(|| status.as_ref().and_then(|s| s.room.as_ref()?.inviter_id))
                .unwrap_or(0);
            let pl = api.listen_together_sync_playlist(&parsed.room_id).await.ok();
            let song_id = status
                .as_ref()
                .and_then(|s| s.play.song_id)
                .or_else(|| {
                    pl.as_ref().and_then(|p| {
                        p.current_song_id.or_else(|| p.display_ids.first().copied())
                    })
                })
                .or(parsed.song_id)
                .filter(|&id| id > 0);
            let playing = status
                .as_ref()
                .and_then(|s| s.play.playing)
                .or_else(|| pl.as_ref().and_then(|p| p.playing))
                .unwrap_or(song_id.is_some());
            let progress_ms = status
                .as_ref()
                .and_then(|s| s.play.progress_ms)
                .or_else(|| pl.as_ref().and_then(|p| p.progress_ms))
                .unwrap_or(0);
            let st = ListenRoomState {
                in_room: true,
                room_id: parsed.room_id.clone(),
                inviter_id: (inviter > 0).then_some(inviter),
                share_url: listen_together_share_url(&parsed.room_id, inviter, song_id),
                is_host: false,
                users: status
                    .as_ref()
                    .and_then(|s| s.room.as_ref().map(|r| r.users.clone()))
                    .filter(|u| !u.is_empty())
                    .unwrap_or(info.users),
                current_song_id: song_id,
                remote_playing: playing,
                remote_progress_ms: progress_ms,
            };
            *b.lt_state.lock().unwrap() = Some(st.clone());
            b.push_event("room_changed", json!(st));
            let pl_ids: Vec<u64> = pl
                .as_ref()
                .map(|p| p.display_ids.iter().copied().take(80).collect())
                .unwrap_or_default();
            if !pl_ids.is_empty() {
                b.push_event(
                    "remote_playlist",
                    json!({
                        "songIds": pl_ids,
                        "currentSongId": song_id.unwrap_or(0),
                        "playing": playing,
                        "progressMs": progress_ms,
                    }),
                );
            } else if let Some(sid) = song_id.filter(|&id| id > 0) {
                b.push_event(
                    "remote_song",
                    json!({
                        "songId": sid,
                        "playing": playing,
                        "progressMs": progress_ms,
                    }),
                );
            }
            b.start_lt_loop();
            Ok(json!(st))
        }
        "lt_invites" => {
            let invites = api.listen_together_invites().await.map_err(map_err)?;
            Ok(json!(invites))
        }
        "lt_leave" => {
            b.stop_lt_task();
            let prev = b.lt_state.lock().unwrap().take();
            b.push_event("room_changed", Value::Null);
            if let Some(st) = prev {
                let _ = api.listen_together_end(&st.room_id).await;
            }
            Ok(json!({}))
        }
        "lt_snapshot" => {
            let st = b.lt_state.lock().unwrap().clone();
            Ok(json!(st))
        }
        "lt_update_local" => {
            let sid = args["songId"].as_u64().unwrap_or(0);
            let playing = args["playing"].as_bool().unwrap_or(false);
            let pos = args["positionMs"].as_u64().unwrap_or(0);
            *b.lt_local.lock().unwrap() = (sid, playing, pos);
            Ok(json!({}))
        }
        "lt_report_cmd" => {
            let Some(st) = b.lt_state.lock().unwrap().clone() else {
                return Ok(json!({}));
            };
            let command_type = args["commandType"].as_str().unwrap_or("PLAY").to_owned();
            let target_song_id = args["songId"].as_u64().unwrap_or(0);
            let playing = args["playing"].as_bool().unwrap_or(true);
            let progress_ms = args["positionMs"].as_u64().unwrap_or(0);
            let seq = b.lt_seq.fetch_add(1, Ordering::SeqCst) + 1;
            let cmd = ListenPlayCommand {
                room_id: st.room_id,
                command_type,
                progress_ms,
                play_status: if playing { "PLAY" } else { "PAUSE" }.into(),
                former_song_id: "-1".into(),
                target_song_id,
                client_seq: seq,
            };
            let _ = api.listen_together_play_command(&cmd).await;
            Ok(json!({}))
        }
        "pm_threads" => {
            let offset = args["offset"].as_u64().unwrap_or(0) as u32;
            let limit = args["limit"].as_u64().unwrap_or(30) as u32;
            let threads = api.private_threads(offset, limit).await.map_err(map_err)?;
            Ok(json!(threads))
        }
        "pm_history" => {
            let user_id = req_u64(&args, "userId")?;
            let before = args["beforeTimeMs"].as_u64().unwrap_or(0);
            let limit = args["limit"].as_u64().unwrap_or(30) as u32;
            let msgs = api
                .private_history(user_id, before, limit)
                .await
                .map_err(map_err)?;
            Ok(json!(msgs))
        }
        "pm_send" => {
            let user_id = req_u64(&args, "userId")?;
            let msg = args["msg"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or(("failed", "missing `msg`".into()))?;
            let res = api.private_send(user_id, msg).await.map_err(map_err)?;
            Ok(res)
        }
        _ => Err(("failed", format!("unknown op `{op}`"))),
    }
}
