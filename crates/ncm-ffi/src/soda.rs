use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use libresoda::soda::album::fetch_pc_album_detail;
use libresoda::soda::artist::{fetch_artist_detail, list_artist_albums, list_artist_tracks};
use libresoda::soda::collection::{
    collect_albums, collect_artists, collect_media, collect_playlists, collected_items,
    uncollect_albums, uncollect_artists, uncollect_media, uncollect_playlists,
};
use libresoda::soda::playback::{append_recently_played_media, recently_played_media};
use libresoda::soda::playlist::fetch_playlist_detail;
use libresoda::soda::playlist_edit::{
    append_playlist_media, create_playlist, delete_playlist_media, delete_playlists,
    update_playlist_info,
};
use libresoda::soda::signature::HttpSignature;
use libresoda::soda::types::build_image_url;
use libresoda::soda::user_playlist::{fetch_pc_me, get_my_playlists};
use libresoda::{AppCredentials, MediaRef, Soda, SodaError};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub type CallResult = std::result::Result<Value, (&'static str, String)>;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct SodaSessionConfig {
    pub cookie: String,
    pub signer_url: String,
    pub signer_token: String,
    pub device_id: String,
    pub iid: String,
    pub fp: String,
}

pub struct SodaBridge {
    pub soda: Arc<Soda>,
    session_path: PathBuf,
    cache_dir: PathBuf,
    config: Mutex<SodaSessionConfig>,
}

impl SodaBridge {
    pub fn new(support_dir: &Path) -> Self {
        let session_path = support_dir.join("soda_session.json");
        let cache_dir = support_dir.join("soda_cache");
        let cfg: SodaSessionConfig = std::fs::read(&session_path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();

        let soda = Arc::new(Soda::new(&cfg.cookie));
        apply_credentials_and_signer(&soda, &cfg);

        Self {
            soda,
            session_path,
            cache_dir,
            config: Mutex::new(cfg),
        }
    }

    fn save_session(&self) {
        if let Some(dir) = self.session_path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let mut cfg = self.config.lock().unwrap().clone();
        cfg.cookie = self.soda.cookie();
        let tmp = self.session_path.with_extension("tmp");
        if let Ok(bytes) = serde_json::to_vec_pretty(&cfg) {
            if std::fs::write(&tmp, bytes).is_ok() {
                let _ = std::fs::rename(&tmp, &self.session_path);
            }
        }
    }
}

fn apply_credentials_and_signer(soda: &Soda, cfg: &SodaSessionConfig) {
    let device_id = non_empty_or_env(&cfg.device_id, "SODA_DEVICE_ID");
    let iid = non_empty_or_env(&cfg.iid, "SODA_IID");
    let fp = non_empty_or_env(&cfg.fp, "SODA_FP");
    if !device_id.is_empty() || !iid.is_empty() || !fp.is_empty() {
        soda.set_app_credentials(AppCredentials {
            device_id,
            iid,
            fp,
            ..Default::default()
        });
    }

    let signer_url = non_empty_or_env(&cfg.signer_url, "QISHUI_SIGNER_URL");
    let signer_token = non_empty_or_env(&cfg.signer_token, "QISHUI_SIGNER_TOKEN");
    if !signer_url.is_empty() {
        let provider = if signer_token.is_empty() {
            HttpSignature::new(signer_url)
        } else {
            HttpSignature::new(signer_url).with_token(signer_token)
        };
        soda.set_signature_provider(Arc::new(provider));
    } else if let Some(provider) = HttpSignature::from_env() {
        soda.set_signature_provider(Arc::new(provider));
    }
}

fn non_empty_or_env(val: &str, env_key: &str) -> String {
    let trimmed = val.trim();
    if !trimmed.is_empty() {
        return trimmed.to_string();
    }
    std::env::var(env_key)
        .ok()
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

fn has_cookie(soda: &Soda) -> bool {
    !soda.cookie().trim().is_empty()
}

fn map_err(soda: &Soda, e: SodaError) -> (&'static str, String) {
    if e.is_missing_entitlement() {
        if !has_cookie(soda) {
            return ("signIn", e.to_string());
        }
        return ("unavailable", e.to_string());
    }
    ("failed", e.to_string())
}

fn req_str<'a>(args: &'a Value, key: &str) -> std::result::Result<&'a str, (&'static str, String)> {
    args.get(key)
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| ("failed", format!("missing `{key}`")))
}

fn sanitize_filename(s: &str) -> String {
    s.chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' { c } else { '_' })
        .collect()
}

pub fn dispatch(b: &SodaBridge, op: &str, args: Value) -> CallResult {
    let soda = &b.soda;
    match op {
        "account" => {
            if !has_cookie(soda) {
                return Ok(Value::Null);
            }
            match fetch_pc_me(soda) {
                Ok(me) => {
                    let info = me.my_info;
                    let avatar = build_image_url(&info.larger_avatar_url, "");
                    let name = if !info.nickname.trim().is_empty() {
                        info.nickname
                    } else if !info.public_name.trim().is_empty() {
                        info.public_name
                    } else {
                        "汽水音乐用户".to_string()
                    };
                    let is_vip = info.is_vip
                        || matches!(info.vip_stage.trim().to_lowercase().as_str(), "vip" | "svip");
                    Ok(json!({
                        "id": if info.id.trim().is_empty() { "soda_user" } else { info.id.trim() },
                        "name": name,
                        "avatarUrl": avatar,
                        "isVip": is_vip,
                        "vipStage": info.vip_stage,
                    }))
                }
                Err(_) => Ok(json!({
                    "id": "soda_user",
                    "name": "汽水音乐用户",
                    "avatarUrl": "",
                    "isVip": false,
                    "vipStage": "",
                })),
            }
        }
        "qr_create" => {
            let session = soda.create_qr().map_err(|e| map_err(soda, e))?;
            Ok(json!({
                "key": session.token,
                "url": session.scan_url,
                "imageUrl": session.qr_image,
                "expiresAt": session.expire_time,
            }))
        }
        "qr_check" => {
            let key = req_str(&args, "key")?;
            let res = soda.check_qr(key).map_err(|e| map_err(soda, e))?;
            if res.status == libresoda::model::QRLoginStatus::Success {
                b.save_session();
            }
            Ok(json!({
                "status": res.status.as_str(),
                "message": res.message,
                "extra": res.extra,
            }))
        }
        "set_cookie" => {
            let cookie = args["cookie"].as_str().unwrap_or_default().trim();
            soda.set_cookie(cookie);
            b.save_session();
            Ok(json!({ "ok": true }))
        }
        "set_signer" => {
            let mut cfg = b.config.lock().unwrap();
            if let Some(u) = args["signerUrl"].as_str() {
                cfg.signer_url = u.trim().to_string();
            }
            if let Some(t) = args["signerToken"].as_str() {
                cfg.signer_token = t.trim().to_string();
            }
            if let Some(d) = args["deviceId"].as_str() {
                cfg.device_id = d.trim().to_string();
            }
            if let Some(i) = args["iid"].as_str() {
                cfg.iid = i.trim().to_string();
            }
            if let Some(f) = args["fp"].as_str() {
                cfg.fp = f.trim().to_string();
            }
            let cloned = cfg.clone();
            drop(cfg);
            apply_credentials_and_signer(soda, &cloned);
            b.save_session();
            Ok(json!({ "ok": true }))
        }
        "logout" => {
            soda.set_cookie("");
            b.save_session();
            Ok(json!({}))
        }
        "home" => {
            let mut playlists = Vec::new();
            if let Ok(mix) = soda.discover_mix("scene_mode", 0, "", 12) {
                for block in mix.inner_block {
                    for res in block.resources {
                        let p = res.entity.playlist;
                        if !p.id.trim().is_empty() {
                            playlists.push(json!({
                                "id": p.id,
                                "name": p.display_title(),
                                "cover": p.cover_url(),
                                "track_count": p.count_tracks,
                                "source": "soda",
                            }));
                        }
                    }
                }
            }
            if playlists.is_empty() {
                if let Ok(rcmd) = soda.get_recommend_playlists() {
                    for p in rcmd {
                        playlists.push(json!(p));
                    }
                }
            }
            let scenes = soda
                .feed_mode()
                .map(|m| {
                    m.scenes()
                        .into_iter()
                        .take(12)
                        .map(|s| {
                            json!({
                                "text": s.text,
                                "sceneModeId": s.scene_mode_id,
                                "subQueueType": s.sub_queue_type,
                            })
                        })
                        .collect::<Vec<_>>()
                })
                .unwrap_or_default();
            Ok(json!({
                "playlists": playlists,
                "scenes": scenes,
            }))
        }
        "search" => {
            let query = args["query"].as_str().unwrap_or_default().trim();
            if query.is_empty() {
                return Ok(json!({ "tracks": [], "albums": [], "artists": [], "playlists": [] }));
            }
            let kind = args["kind"].as_str().unwrap_or("tracks");
            match kind {
                "albums" => {
                    let albums = soda.search_album(query).map_err(|e| map_err(soda, e))?;
                    Ok(json!({ "albums": albums, "more": false }))
                }
                "artists" => {
                    let artists = soda.search_artist(query).map_err(|e| map_err(soda, e))?;
                    let mapped: Vec<Value> = artists
                        .into_iter()
                        .map(|a| {
                            json!({
                                "id": a.id,
                                "name": a.name,
                                "avatar": build_image_url(&a.url_avatar, ""),
                                "trackCount": a.count_tracks,
                            })
                        })
                        .collect();
                    Ok(json!({ "artists": mapped, "more": false }))
                }
                "playlists" => {
                    let playlists = soda.search_playlist(query).map_err(|e| map_err(soda, e))?;
                    Ok(json!({ "playlists": playlists, "more": false }))
                }
                _ => {
                    let tracks = soda.search(query).map_err(|e| map_err(soda, e))?;
                    Ok(json!({ "tracks": tracks, "more": false }))
                }
            }
        }
        "suggest" => {
            let query = args["query"].as_str().unwrap_or_default().trim();
            if query.is_empty() {
                return Ok(json!([]));
            }
            let val = soda.suggest(query).unwrap_or_else(|_| json!([]));
            Ok(val)
        }
        "hot_searches" => {
            let val = soda.suggest_words("default").unwrap_or_else(|_| json!([]));
            Ok(val)
        }
        "album" => {
            let id = req_str(&args, "id")?;
            if let Ok(detail) = fetch_pc_album_detail(soda, id) {
                if detail.get("album_info").is_some() || detail.get("tracks").is_some() {
                    return Ok(detail);
                }
            }
            let tracks = soda.get_album_songs(id).map_err(|e| map_err(soda, e))?;
            let first = tracks.first();
            Ok(json!({
                "album_info": {
                    "id": id,
                    "name": first.map(|t| t.album.as_str()).unwrap_or(""),
                    "cover": first.map(|t| t.cover.as_str()).unwrap_or(""),
                    "artist": first.map(|t| t.artist.as_str()).unwrap_or(""),
                },
                "songs": tracks,
            }))
        }
        "artist" => {
            let id = req_str(&args, "id")?;
            let detail = fetch_artist_detail(soda, id).unwrap_or_else(|_| json!({}));
            let tracks = list_artist_tracks(soda, id, "", 30).unwrap_or_else(|_| json!({}));
            let albums = list_artist_albums(soda, id, "", 20).unwrap_or_else(|_| json!({}));
            Ok(json!({
                "detail": detail,
                "tracks": tracks,
                "albums": albums,
            }))
        }
        "playlist" => {
            let id = req_str(&args, "id")?;
            let (playlist, tracks) =
                fetch_playlist_detail(soda, id).map_err(|e| map_err(soda, e))?;
            Ok(json!({
                "playlist": playlist,
                "tracks": tracks,
            }))
        }
        "playlists" => {
            let mut out = Vec::new();
            if let Ok(page) = get_my_playlists(soda, "", 50) {
                for mut p in page.playlists {
                    p.extra.insert("mine".into(), "true".into());
                    out.push(json!(p));
                }
            }
            if let Ok(items) = collected_items(soda, "", 200, &["playlist"]) {
                for item in items {
                    let pid = item.id();
                    if pid.is_empty() {
                        continue;
                    }
                    out.push(json!({
                        "id": pid,
                        "name": item.title(),
                        "cover": "",
                        "source": "soda",
                        "extra": { "mine": "false" },
                    }));
                }
            }
            Ok(json!(out))
        }
        "saved_albums" => {
            let items = collected_items(soda, "", 200, &["album"])
                .map_err(|e| map_err(soda, e))?;
            let out: Vec<Value> = items
                .into_iter()
                .filter(|it| !it.id().is_empty())
                .map(|it| {
                    json!({
                        "id": it.id(),
                        "name": it.title(),
                    })
                })
                .collect();
            Ok(json!(out))
        }
        "recent" => {
            let v = recently_played_media(soda, "", 50, "track", "")
                .map_err(|e| map_err(soda, e))?;
            Ok(v)
        }
        "played" => {
            let id = req_str(&args, "id")?;
            if has_cookie(soda) {
                let _ = append_recently_played_media(soda, &[MediaRef::track(id)]);
            }
            Ok(json!({}))
        }
        "like" => {
            let id = req_str(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            let refs = [MediaRef::track(id)];
            if on {
                collect_media(soda, &refs).map_err(|e| map_err(soda, e))?;
            } else {
                uncollect_media(soda, &refs).map_err(|e| map_err(soda, e))?;
            }
            Ok(json!({}))
        }
        "save_album" => {
            let id = req_str(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            let ids = [id.to_string()];
            if on {
                collect_albums(soda, &ids).map_err(|e| map_err(soda, e))?;
            } else {
                uncollect_albums(soda, &ids).map_err(|e| map_err(soda, e))?;
            }
            Ok(json!({}))
        }
        "save_playlist" => {
            let id = req_str(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            let ids = [id.to_string()];
            if on {
                collect_playlists(soda, &ids).map_err(|e| map_err(soda, e))?;
            } else {
                uncollect_playlists(soda, &ids).map_err(|e| map_err(soda, e))?;
            }
            Ok(json!({}))
        }
        "follow_artist" => {
            let id = req_str(&args, "id")?;
            let on = args["on"].as_bool().unwrap_or(true);
            let ids = [id.to_string()];
            if on {
                collect_artists(soda, &ids).map_err(|e| map_err(soda, e))?;
            } else {
                uncollect_artists(soda, &ids).map_err(|e| map_err(soda, e))?;
            }
            Ok(json!({}))
        }
        "create_playlist" => {
            let name = req_str(&args, "name")?;
            let id = create_playlist(soda, name, true, &[]).map_err(|e| map_err(soda, e))?;
            Ok(json!({ "id": id, "name": name }))
        }
        "rename_playlist" => {
            let id = req_str(&args, "id")?;
            let name = req_str(&args, "name")?;
            update_playlist_info(soda, id, Some(name), None, None, None)
                .map_err(|e| map_err(soda, e))?;
            Ok(json!({}))
        }
        "delete_playlist" => {
            let id = req_str(&args, "id")?;
            delete_playlists(soda, &[id.to_string()]).map_err(|e| map_err(soda, e))?;
            Ok(json!({}))
        }
        "add_to_playlist" => {
            let id = req_str(&args, "id")?;
            let ids: Vec<MediaRef> = args["trackIds"]
                .as_array()
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str())
                        .map(MediaRef::track)
                        .collect()
                })
                .unwrap_or_default();
            append_playlist_media(soda, id, &ids).map_err(|e| map_err(soda, e))?;
            Ok(json!({}))
        }
        "remove_from_playlist" => {
            let id = req_str(&args, "id")?;
            let ids: Vec<MediaRef> = args["trackIds"]
                .as_array()
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str())
                        .map(MediaRef::track)
                        .collect()
                })
                .unwrap_or_default();
            delete_playlist_media(soda, id, &ids).map_err(|e| map_err(soda, e))?;
            Ok(json!({}))
        }
        "lyrics" => {
            let id = req_str(&args, "id")?;
            let song = soda.parse(id).map_err(|e| map_err(soda, e))?;
            let lrc = soda.get_lyrics(&song).unwrap_or_default();
            Ok(json!({ "lrc": lrc }))
        }
        "stream" => {
            let id = req_str(&args, "id")?;
            let quality = args["quality"].as_str().unwrap_or("best").trim();
            let pref = match quality {
                "standard" => "medium",
                "higher" | "high" => "highest",
                "exhigh" | "lossless" => "lossless",
                _ => "best",
            };
            soda.set_quality_preference(pref);
            let song = soda.parse(id).map_err(|e| map_err(soda, e))?;
            let info = soda.get_download_info(&song).map_err(|e| map_err(soda, e))?;
            if info.url.trim().is_empty() {
                return Err(("unavailable", "汽水音乐暂无可用播放地址".to_string()));
            }
            let ext = if info.format.trim().is_empty() {
                "m4a"
            } else {
                info.format.trim()
            };
            // Plain HTTP stream: play directly without downloading first.
            if info.play_auth.trim().is_empty() {
                return Ok(json!({
                    "url": info.url,
                    "type": ext,
                    "quality": info.quality,
                    "bitRate": info.bitrate,
                    "size": info.size,
                    "freeTrial": info.is_preview,
                }));
            }
            // Encrypted CENC/spade stream: download & decrypt locally, then serve as file://.
            let _ = std::fs::create_dir_all(&b.cache_dir);
            let file_name = format!(
                "{}_{}.{}",
                sanitize_filename(id),
                sanitize_filename(pref),
                sanitize_filename(ext)
            );
            let target = b.cache_dir.join(file_name);
            let already_cached = std::fs::metadata(&target)
                .map(|m| m.len() > 0)
                .unwrap_or(false);
            let (actual_quality, actual_bitrate, actual_size, is_preview) = if already_cached {
                let sz = std::fs::metadata(&target).map(|m| m.len() as i64).unwrap_or(info.size);
                (info.quality, info.bitrate, sz, info.is_preview)
            } else {
                let report = soda
                    .download_resumable(&song, &target)
                    .map_err(|e| map_err(soda, e))?;
                (
                    report.stream_info.quality,
                    report.stream_info.bitrate,
                    report.on_disk as i64,
                    report.stream_info.is_preview,
                )
            };
            let file_url = url::Url::from_file_path(&target)
                .map(|u| u.to_string())
                .unwrap_or_else(|_| format!("file:///{}", target.to_string_lossy().replace('\\', "/")));
            Ok(json!({
                "url": file_url,
                "type": ext,
                "quality": actual_quality,
                "bitRate": actual_bitrate,
                "size": actual_size,
                "freeTrial": is_preview,
            }))
        }
        _ => Err(("failed", format!("unknown soda op `{op}`"))),
    }
}
