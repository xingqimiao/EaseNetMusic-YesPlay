//! 网易云「一起听」（Listen Together）及私信邀请卡片解析。

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::client::{Client, Crypto};
use crate::error::{Error, Result};

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenRoomUser {
    pub user_id: u64,
    pub nickname: String,
    pub avatar_url: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenRoomInfo {
    pub room_id: String,
    pub inviter_id: Option<u64>,
    pub room_type: Option<String>,
    pub users: Vec<ListenRoomUser>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenPlayInfo {
    pub song_id: Option<u64>,
    pub playing: Option<bool>,
    pub progress_ms: Option<u64>,
    pub client_seq: Option<u64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenStatus {
    pub in_room: bool,
    pub room: Option<ListenRoomInfo>,
    pub play: ListenPlayInfo,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ListenHeartbeat {
    Alive,
    Ended,
}

#[derive(Debug, Clone)]
pub struct ListenPlayCommand {
    pub room_id: String,
    pub command_type: String,
    pub progress_ms: u64,
    pub play_status: String,
    pub former_song_id: String,
    pub target_song_id: u64,
    pub client_seq: u64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenSyncPlaylist {
    pub display_ids: Vec<u64>,
    pub random_ids: Vec<u64>,
    pub current_song_id: Option<u64>,
    pub playing: Option<bool>,
    pub progress_ms: Option<u64>,
    pub command_user_id: Option<u64>,
    pub server_seq: Option<u64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenInvite {
    pub room_id: String,
    pub inviter_id: u64,
    pub song_id: Option<u64>,
    pub inviter_name: String,
    pub inviter_avatar: Option<String>,
    pub title: String,
    pub time_ms: u64,
    pub active: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedListenLink {
    pub room_id: String,
    pub inviter_id: Option<u64>,
    pub song_id: Option<u64>,
}

pub fn share_url(room_id: &str, inviter_id: u64, song_id: Option<u64>) -> String {
    let sid = song_id.unwrap_or(0);
    format!(
        "https://st.music.163.com/listen-together/share/?songId={sid}&roomId={room_id}&inviterId={inviter_id}"
    )
}

/// 解码百分号编码字符串（支持私信 `nativeUrl` 的双重 URL 编码）。
pub fn decode_percent_recursive(input: &str, max_rounds: usize) -> String {
    let mut cur = input.to_owned();
    for _ in 0..max_rounds {
        let decoded = percent_decode_once(&cur);
        if decoded == cur {
            break;
        }
        cur = decoded;
    }
    cur
}

fn percent_decode_once(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// 从分享链接、`orpheus://` `nativeUrl` 或纯房间号中提取 `roomId`、`inviterId`、`songId`。
pub fn parse_listen_together_link(raw: &str) -> Option<ParsedListenLink> {
    parse_listen_together_link_inner(raw, 0)
}

fn parse_listen_together_link_inner(raw: &str, depth: usize) -> Option<ParsedListenLink> {
    if depth > 4 {
        return None;
    }
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }

    let decoded = decode_percent_recursive(trimmed, 3);
    for candidate in [trimmed, &decoded] {
        if let Ok(u) = url::Url::parse(candidate) {
            let mut room_id = None;
            let mut inviter_id = None;
            let mut song_id = None;
            for (k, v) in u.query_pairs() {
                match k.as_ref() {
                    "roomId" | "room_id" if !v.is_empty() => room_id = Some(v.into_owned()),
                    "inviterId" | "inviter_id" => inviter_id = v.parse::<u64>().ok(),
                    "songId" | "song_id" => song_id = v.parse::<u64>().ok(),
                    _ if v.contains("://") || v.contains("roomId") || v.contains("room_id") => {
                        if let Some(nested) = parse_listen_together_link_inner(&v, depth + 1) {
                            return Some(nested);
                        }
                    }
                    _ => {}
                }
            }
            if let Some(room_id) = room_id {
                return Some(ParsedListenLink {
                    room_id,
                    inviter_id,
                    song_id,
                });
            }
            if let Some(frag) = u.fragment() {
                if frag.contains("roomId") || frag.contains("room_id") {
                    if let Some(parsed) = parse_listen_together_link_inner(frag, depth + 1) {
                        return Some(parsed);
                    }
                }
            }
        }
    }

    // 兜底处理不带 scheme 的 query 片段（例如 `roomId=xxx&inviterId=123` 或 `#/share?roomId=xxx`），避免再次构造 URL 递归
    if decoded.contains("roomId=") || decoded.contains("room_id=") {
        let mut room_id = None;
        let mut inviter_id = None;
        let mut song_id = None;
        for part in decoded.split(['?', '&', '#']) {
            let Some((k, v)) = part.split_once('=') else {
                continue;
            };
            let v = v.trim();
            match k.trim() {
                "roomId" | "room_id" if !v.is_empty() => room_id = Some(v.to_owned()),
                "inviterId" | "inviter_id" => inviter_id = v.parse::<u64>().ok(),
                "songId" | "song_id" => song_id = v.parse::<u64>().ok(),
                _ => {}
            }
        }
        if let Some(room_id) = room_id {
            return Some(ParsedListenLink {
                room_id,
                inviter_id,
                song_id,
            });
        }
    }

    // `roomId:inviterId` 或 `roomId inviterId`（排除 URL）
    if !trimmed.contains("://") {
        let parts: Vec<&str> = trimmed.split([':', ' ', '\t']).filter(|s| !s.is_empty()).collect();
        if parts.len() == 2
            && !parts[0].contains(['/', '?', '&', '='])
            && !parts[1].contains(['/', '?', '&', '='])
        {
            return Some(ParsedListenLink {
                room_id: parts[0].to_owned(),
                inviter_id: parts[1].parse::<u64>().ok(),
                song_id: None,
            });
        }
    }

    if !trimmed.contains(['/', '?', '&', '=', ' ']) {
        return Some(ParsedListenLink {
            room_id: trimmed.to_owned(),
            inviter_id: None,
            song_id: None,
        });
    }

    None
}

fn as_u64(v: &Value) -> Option<u64> {
    v.as_u64().or_else(|| v.as_str()?.trim().parse::<u64>().ok())
}

fn parse_users(v: &Value) -> Vec<ListenRoomUser> {
    let Some(arr) = v.as_array() else {
        return Vec::new();
    };
    arr.iter()
        .filter_map(|u| {
            let user_id = as_u64(&u["userId"])?;
            let nickname = u["nickname"].as_str().unwrap_or_default().to_owned();
            let avatar_url = u["avatarUrl"]
                .as_str()
                .filter(|s| !s.is_empty())
                .map(str::to_owned);
            Some(ListenRoomUser {
                user_id,
                nickname,
                avatar_url,
            })
        })
        .collect()
}

fn parse_room_info(v: &Value) -> ListenRoomInfo {
    let room = if v.get("roomInfo").is_some_and(|r| r.is_object()) {
        &v["roomInfo"]
    } else {
        v
    };
    let room_id = room["roomId"]
        .as_str()
        .or_else(|| v["roomId"].as_str())
        .unwrap_or_default()
        .to_owned();
    let inviter_id = as_u64(&room["inviterId"]).or_else(|| as_u64(&room["creatorId"]));
    let room_type = room["roomType"]
        .as_str()
        .map(str::to_owned)
        .or_else(|| room["type"].as_str().map(str::to_owned));
    let users = parse_users(&room["roomUsers"]);
    ListenRoomInfo {
        room_id,
        inviter_id,
        room_type,
        users,
    }
}

/// 解析私信消息 `msg` 字段中 `type == 23` 的一起听邀请卡片。
pub fn parse_private_invite_msg(
    msg_raw: &str,
    inviter_id_hint: u64,
    inviter_name_hint: &str,
    inviter_avatar_hint: Option<&str>,
    time_ms: u64,
) -> Option<ListenInvite> {
    let v: Value = serde_json::from_str(msg_raw).ok()?;
    let msg_type = v.get("type").and_then(|t| t.as_i64().or_else(|| t.as_str()?.parse().ok()))?;
    if msg_type != 23 {
        return None;
    }
    let general = &v["generalMsg"];
    let native_url = general["nativeUrl"]
        .as_str()
        .or_else(|| general["webUrl"].as_str())
        .or_else(|| v["nativeUrl"].as_str())?;
    let parsed = parse_listen_together_link(native_url)?;
    let title = general["title"]
        .as_str()
        .or_else(|| general["subTitle"].as_str())
        .or_else(|| v["title"].as_str())
        .unwrap_or("邀请你一起听")
        .to_owned();
    Some(ListenInvite {
        room_id: parsed.room_id,
        inviter_id: parsed.inviter_id.unwrap_or(inviter_id_hint),
        song_id: parsed.song_id,
        inviter_name: inviter_name_hint.to_owned(),
        inviter_avatar: inviter_avatar_hint.map(str::to_owned),
        title,
        time_ms,
        active: true,
    })
}

impl Client {
    /// `listentogether_room_create`：创建一起听房间。
    pub async fn listen_together_room_create(&self) -> Result<ListenRoomInfo> {
        let v = self
            .request(
                "/api/listen/together/room/create",
                json!({ "refer": "songplay_more" }),
                Crypto::Eapi,
            )
            .await?;
        let data = &v["data"];
        let info = parse_room_info(data);
        if info.room_id.is_empty() {
            return Err(Error::Decode("missing roomId in room/create response".into()));
        }
        Ok(info)
    }

    /// `listentogether_room_check`：检查房间状态与成员。
    pub async fn listen_together_room_check(&self, room_id: &str) -> Result<ListenRoomInfo> {
        let v = self
            .request(
                "/api/listen/together/room/check",
                json!({ "roomId": room_id }),
                Crypto::Eapi,
            )
            .await?;
        Ok(parse_room_info(&v["data"]))
    }

    /// `listentogether_accept`：接受邀请并加入房间。
    pub async fn listen_together_accept(&self, room_id: &str, inviter_id: Option<u64>) -> Result<Value> {
        let mut payload = serde_json::Map::new();
        payload.insert("refer".into(), json!("inbox_invite"));
        payload.insert("roomId".into(), json!(room_id));
        if let Some(uid) = inviter_id {
            payload.insert("inviterId".into(), json!(uid));
        }
        self.request(
            "/api/listen/together/play/invitation/accept",
            Value::Object(payload),
            Crypto::Eapi,
        )
        .await
    }

    /// `listentogether_status`：获取当前一起听房间与远端播放状态。
    pub async fn listen_together_status(&self) -> Result<ListenStatus> {
        let v = self
            .request("/api/listen/together/status/get", json!({}), Crypto::Weapi)
            .await?;
        let data = &v["data"];
        let in_room = data["inRoom"].as_bool().unwrap_or(false);
        if !in_room {
            return Ok(ListenStatus {
                in_room: false,
                room: None,
                play: ListenPlayInfo::default(),
            });
        }
        let room = parse_room_info(data);
        let room_info = &data["roomInfo"];
        let candidates = [
            &data["status"],
            &data["playInfo"],
            &data["anotherStatus"],
            &room_info["songInfo"],
            room_info,
            data,
        ];
        let song_id = candidates
            .iter()
            .find_map(|obj| {
                as_u64(&obj["songId"])
                    .or_else(|| as_u64(&obj["targetSongId"]))
                    .or_else(|| as_u64(&obj["currentSongId"]))
                    .or_else(|| as_u64(&obj["songInfo"]["songId"]))
                    .or_else(|| as_u64(&obj["songInfo"]["id"]))
            })
            .filter(|&id| id > 0);
        let playing = candidates.iter().find_map(|obj| {
            obj["playStatus"]
                .as_str()
                .map(|s| s.eq_ignore_ascii_case("PLAY"))
                .or_else(|| obj["playing"].as_bool())
                .or_else(|| obj["isPlaying"].as_bool())
        });
        let progress_ms = candidates.iter().find_map(|obj| {
            as_u64(&obj["progress"]).or_else(|| as_u64(&obj["progressMs"]))
        });
        let client_seq = candidates
            .iter()
            .find_map(|obj| as_u64(&obj["clientSeq"]));

        Ok(ListenStatus {
            in_room: true,
            room: Some(room),
            play: ListenPlayInfo {
                song_id,
                playing,
                progress_ms,
                client_seq,
            },
        })
    }

    /// `listentogether_heatbeat`：发送心跳保活；若返回 488 则表示房间已结束。
    pub async fn listen_together_heartbeat(
        &self,
        room_id: &str,
        song_id: u64,
        playing: bool,
        progress_ms: u64,
    ) -> Result<ListenHeartbeat> {
        let play_status = if playing { "PLAY" } else { "PAUSE" };
        match self
            .request(
                "/api/listen/together/heartbeat",
                json!({
                    "roomId": room_id,
                    "songId": song_id,
                    "playStatus": play_status,
                    "progress": progress_ms,
                }),
                Crypto::Eapi,
            )
            .await
        {
            Ok(_) => Ok(ListenHeartbeat::Alive),
            Err(Error::Api { code: 488, .. }) => Ok(ListenHeartbeat::Ended),
            Err(e) => Err(e),
        }
    }

    /// `listentogether_play_command`：上报播放/暂停/切歌/跳转指令。
    pub async fn listen_together_play_command(&self, cmd: &ListenPlayCommand) -> Result<Value> {
        let command_info = json!({
            "commandType": cmd.command_type,
            "progress": cmd.progress_ms,
            "playStatus": cmd.play_status,
            "formerSongId": cmd.former_song_id,
            "targetSongId": cmd.target_song_id.to_string(),
            "clientSeq": cmd.client_seq,
        })
        .to_string();
        self.request(
            "/api/listen/together/play/command/report",
            json!({
                "roomId": cmd.room_id,
                "commandInfo": command_info,
            }),
            Crypto::Eapi,
        )
        .await
    }

    /// `listentogether_sync_list_command`：上报房间播放列表替换。
    pub async fn listen_together_sync_list(
        &self,
        room_id: &str,
        user_id: u64,
        version: u64,
        display_ids: &[u64],
        random_ids: &[u64],
    ) -> Result<Value> {
        let display: Vec<String> = display_ids.iter().map(u64::to_string).collect();
        let random: Vec<String> = random_ids.iter().map(u64::to_string).collect();
        let playlist_param = json!({
            "commandType": "REPLACE",
            "version": [{ "userId": user_id, "version": version }],
            "anchorSongId": "",
            "anchorPosition": -1,
            "randomList": random,
            "displayList": display,
        })
        .to_string();
        self.request(
            "/api/listen/together/sync/list/command/report",
            json!({
                "roomId": room_id,
                "playlistParam": playlist_param,
            }),
            Crypto::Eapi,
        )
        .await
    }

    /// `listentogether_sync_playlist_get`：获取房间同步歌单/队列。
    pub async fn listen_together_sync_playlist(&self, room_id: &str) -> Result<ListenSyncPlaylist> {
        let v = self
            .request(
                "/api/listen/together/sync/playlist/get",
                json!({ "roomId": room_id }),
                Crypto::Eapi,
            )
            .await?;
        let data = &v["data"];
        let list_obj = if data["playlist"].is_object() {
            &data["playlist"]
        } else {
            data
        };
        let display_ids = list_obj["displayList"]["result"]
            .as_array()
            .or_else(|| list_obj["displayList"].as_array())
            .map(|a| a.iter().filter_map(as_u64).collect())
            .unwrap_or_default();
        let random_ids = list_obj["randomList"]["result"]
            .as_array()
            .or_else(|| list_obj["randomList"].as_array())
            .map(|a| a.iter().filter_map(as_u64).collect())
            .unwrap_or_default();
        let cmd = &data["playCommand"];
        let current_song_id = as_u64(&cmd["targetSongId"])
            .or_else(|| as_u64(&list_obj["currentSongId"]))
            .or_else(|| as_u64(&list_obj["anchorSongId"]))
            .or_else(|| as_u64(&data["currentSongId"]))
            .filter(|&id| id > 0);
        let playing = cmd["playStatus"]
            .as_str()
            .map(|s| s.eq_ignore_ascii_case("PLAY"));
        let progress_ms = as_u64(&cmd["progress"]);
        let command_user_id = as_u64(&cmd["userId"]);
        let server_seq = as_u64(&cmd["serverSeq"]).or_else(|| as_u64(&cmd["clientSeq"]));
        Ok(ListenSyncPlaylist {
            display_ids,
            random_ids,
            current_song_id,
            playing,
            progress_ms,
            command_user_id,
            server_seq,
        })
    }

    /// `listentogether_end`：结束一起听房间。
    pub async fn listen_together_end(&self, room_id: &str) -> Result<bool> {
        let v = self
            .request(
                "/api/listen/together/end/v2",
                json!({ "roomId": room_id }),
                Crypto::Eapi,
            )
            .await?;
        Ok(v["data"]["success"].as_bool().unwrap_or(true))
    }

    /// 扫描私信收件箱（最近会话的最近消息）中的一起听 `type: 23` 邀请卡片。
    pub async fn listen_together_invites(&self) -> Result<Vec<ListenInvite>> {
        let inbox = self
            .request(
                "/api/msg/private/users",
                json!({ "offset": 0, "limit": 15, "total": "true" }),
                Crypto::Weapi,
            )
            .await?;
        let Some(threads) = inbox["msgs"].as_array() else {
            return Ok(Vec::new());
        };
        let mut invites = Vec::new();
        for thread in threads.iter().take(10) {
            let from = &thread["fromUser"];
            let Some(uid) = as_u64(&from["userId"]) else {
                continue;
            };
            let nickname = from["nickname"].as_str().unwrap_or("好友");
            let avatar = from["avatarUrl"].as_str().filter(|s| !s.is_empty());
            let last_time = as_u64(&thread["lastMsgTime"]).unwrap_or(0);
            if let Some(last_msg) = thread["lastMsg"].as_str() {
                if let Some(inv) =
                    parse_private_invite_msg(last_msg, uid, nickname, avatar, last_time)
                {
                    invites.push(inv);
                    continue;
                }
            }
            if let Ok(hist) = self
                .request(
                    "/api/msg/private/history",
                    json!({ "userId": uid, "limit": 8, "time": 0, "total": "true" }),
                    Crypto::Weapi,
                )
                .await
            {
                if let Some(msgs) = hist["msgs"].as_array() {
                    for m in msgs {
                        let raw = m["msg"].as_str().unwrap_or_default();
                        let t = as_u64(&m["time"]).unwrap_or(last_time);
                        if let Some(inv) = parse_private_invite_msg(raw, uid, nickname, avatar, t)
                        {
                            invites.push(inv);
                            break;
                        }
                    }
                }
            }
        }
        for inv in &mut invites {
            inv.active = matches!(
                self.listen_together_room_check(&inv.room_id).await,
                Ok(info) if !info.room_id.is_empty() && !info.users.is_empty()
            );
        }
        invites.sort_by(|a, b| b.active.cmp(&a.active).then_with(|| b.time_ms.cmp(&a.time_ms)));
        Ok(invites)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_share_link_and_plain_room() {
        let link = "https://st.music.163.com/listen-together/share/?songId=186016&roomId=room_abc_123&inviterId=42001";
        assert_eq!(
            parse_listen_together_link(link),
            Some(ParsedListenLink {
                room_id: "room_abc_123".into(),
                inviter_id: Some(42001),
                song_id: Some(186016),
            })
        );

        assert_eq!(
            parse_listen_together_link("room_xyz_999"),
            Some(ParsedListenLink {
                room_id: "room_xyz_999".into(),
                inviter_id: None,
                song_id: None,
            })
        );
    }

    #[test]
    fn parses_double_encoded_private_invite_card() {
        let inner = "orpheus://listenTogether?roomId=rm_9988&inviterId=776655&songId=334455";
        let double_encoded = inner
            .replace(':', "%253A")
            .replace('/', "%252F")
            .replace('?', "%253F")
            .replace('=', "%253D")
            .replace('&', "%2526");
        let payload = json!({
            "type": 23,
            "generalMsg": {
                "title": "邀请你一起听《晴天》",
                "nativeUrl": format!("orpheus://openurl?url={double_encoded}")
            }
        })
        .to_string();

        let inv = parse_private_invite_msg(&payload, 1, "Alice", None, 1700000000000)
            .expect("should parse type 23 invite");
        assert_eq!(inv.room_id, "rm_9988");
        assert_eq!(inv.inviter_id, 776655);
        assert_eq!(inv.song_id, Some(334455));
        assert_eq!(inv.inviter_name, "Alice");
        assert_eq!(inv.title, "邀请你一起听《晴天》");
    }

    #[test]
    fn does_not_recurse_infinitely_on_fragment_or_malformed_room_id() {
        let frag = "https://st.music.163.com/#/listen-together?roomId=rm_frag_1&inviterId=8899";
        let parsed = parse_listen_together_link(frag).expect("fragment parsed");
        assert_eq!(parsed.room_id, "rm_frag_1");
        assert_eq!(parsed.inviter_id, Some(8899));

        // 含有 `roomId=` 但不是有效参数时应安全返回 None，不能栈溢出
        let malformed = "https://music.163.com/msg?text=roomId=";
        assert_eq!(parse_listen_together_link(malformed), None);
    }
}
