//! 网易云私信会话、历史记录与发送接口。

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::client::{Client, Crypto};
use crate::error::Result;
use crate::listen_together::{ListenInvite, parse_private_invite_msg};

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct PrivateThread {
    pub user_id: u64,
    pub nickname: String,
    pub avatar_url: Option<String>,
    pub last_msg_text: String,
    pub last_msg_time_ms: u64,
    pub unread_count: u64,
    pub listen_invite: Option<ListenInvite>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct PrivateMessage {
    pub id: u64,
    pub from_user_id: u64,
    pub from_nickname: String,
    pub from_avatar_url: Option<String>,
    pub to_user_id: u64,
    pub time_ms: u64,
    pub msg_type: i64,
    pub text: String,
    pub listen_invite: Option<ListenInvite>,
    pub song_id: Option<u64>,
    pub song_name: Option<String>,
    pub song_artist: Option<String>,
    pub song_cover: Option<String>,
    pub playlist_id: Option<u64>,
    pub playlist_name: Option<String>,
}

fn as_u64(v: &Value) -> Option<u64> {
    v.as_u64().or_else(|| v.as_str()?.trim().parse::<u64>().ok())
}

fn as_i64(v: &Value) -> Option<i64> {
    v.as_i64().or_else(|| v.as_str()?.trim().parse::<i64>().ok())
}

fn non_empty_str(v: &Value) -> Option<String> {
    v.as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

#[derive(Default)]
struct ParsedMsgBody {
    msg_type: i64,
    text: String,
    listen_invite: Option<ListenInvite>,
    song_id: Option<u64>,
    song_name: Option<String>,
    song_artist: Option<String>,
    song_cover: Option<String>,
    playlist_id: Option<u64>,
    playlist_name: Option<String>,
}

fn parse_msg_body(
    raw: &str,
    from_uid: u64,
    from_name: &str,
    from_avatar: Option<&str>,
    time_ms: u64,
) -> ParsedMsgBody {
    let mut out = ParsedMsgBody::default();
    let Ok(v) = serde_json::from_str::<Value>(raw) else {
        out.text = raw.trim().to_owned();
        return out;
    };
    out.msg_type = as_i64(&v["type"]).unwrap_or(0);
    out.listen_invite = parse_private_invite_msg(raw, from_uid, from_name, from_avatar, time_ms);

    if v["song"].is_object() {
        let s = &v["song"];
        out.song_id = as_u64(&s["id"]);
        out.song_name = non_empty_str(&s["name"]);
        if let Some(artists) = s["artists"].as_array().or_else(|| s["ar"].as_array()) {
            let names: Vec<&str> = artists
                .iter()
                .filter_map(|a| a["name"].as_str())
                .collect();
            if !names.is_empty() {
                out.song_artist = Some(names.join(" / "));
            }
        }
        out.song_cover = non_empty_str(&s["album"]["picUrl"])
            .or_else(|| non_empty_str(&s["al"]["picUrl"]));
    }

    if v["playlist"].is_object() {
        let p = &v["playlist"];
        out.playlist_id = as_u64(&p["id"]);
        out.playlist_name = non_empty_str(&p["name"]);
    }

    let plain = non_empty_str(&v["msg"]);
    let general_title = non_empty_str(&v["generalMsg"]["title"])
        .or_else(|| non_empty_str(&v["generalMsg"]["subTitle"]));
    let fallback_title = non_empty_str(&v["title"])
        .or_else(|| non_empty_str(&v["promotionUrl"]["title"]));

    out.text = if let Some(inv) = &out.listen_invite {
        format!("[一起听邀请] {}", inv.title)
    } else if let Some(t) = plain {
        t
    } else if let Some(sname) = &out.song_name {
        format!("[分享歌曲] {sname}")
    } else if let Some(pname) = &out.playlist_name {
        format!("[分享歌单] {pname}")
    } else if let Some(gt) = general_title {
        gt
    } else if let Some(ft) = fallback_title {
        ft
    } else {
        format!("[消息类型 {}]", out.msg_type)
    };

    out
}

impl Client {
    /// 获取私信会话列表（`/api/msg/private/users`）。
    pub async fn private_threads(&self, offset: u32, limit: u32) -> Result<Vec<PrivateThread>> {
        let v = self
            .request(
                "/api/msg/private/users",
                json!({ "offset": offset, "limit": limit, "total": "true" }),
                Crypto::Weapi,
            )
            .await?;
        let Some(arr) = v["msgs"].as_array() else {
            return Ok(Vec::new());
        };
        let mut out = Vec::with_capacity(arr.len());
        for item in arr {
            let from = &item["fromUser"];
            let Some(uid) = as_u64(&from["userId"]) else {
                continue;
            };
            let nickname = non_empty_str(&from["nickname"]).unwrap_or_else(|| "网易云用户".into());
            let avatar_url = non_empty_str(&from["avatarUrl"]);
            let last_msg_time_ms = as_u64(&item["lastMsgTime"]).unwrap_or(0);
            let unread_count = as_u64(&item["newMsgCount"]).unwrap_or(0);
            let raw_last = item["lastMsg"].as_str().unwrap_or_default();
            let parsed = parse_msg_body(
                raw_last,
                uid,
                &nickname,
                avatar_url.as_deref(),
                last_msg_time_ms,
            );
            out.push(PrivateThread {
                user_id: uid,
                nickname,
                avatar_url,
                last_msg_text: parsed.text,
                last_msg_time_ms,
                unread_count,
                listen_invite: parsed.listen_invite,
            });
        }
        out.sort_by(|a, b| b.last_msg_time_ms.cmp(&a.last_msg_time_ms));
        Ok(out)
    }

    /// 获取与指定用户的私信历史（`/api/msg/private/history`），按时间正序返回。
    pub async fn private_history(
        &self,
        user_id: u64,
        before_time_ms: u64,
        limit: u32,
    ) -> Result<Vec<PrivateMessage>> {
        let v = self
            .request(
                "/api/msg/private/history",
                json!({
                    "userId": user_id,
                    "limit": limit,
                    "time": before_time_ms,
                    "total": "true",
                }),
                Crypto::Weapi,
            )
            .await?;
        let Some(arr) = v["msgs"].as_array() else {
            return Ok(Vec::new());
        };
        let mut out = Vec::with_capacity(arr.len());
        for m in arr {
            let id = as_u64(&m["id"]).unwrap_or(0);
            let from = &m["fromUser"];
            let to = &m["toUser"];
            let from_user_id = as_u64(&from["userId"]).unwrap_or(0);
            let from_nickname =
                non_empty_str(&from["nickname"]).unwrap_or_else(|| "网易云用户".into());
            let from_avatar_url = non_empty_str(&from["avatarUrl"]);
            let to_user_id = as_u64(&to["userId"]).unwrap_or(0);
            let time_ms = as_u64(&m["time"]).unwrap_or(0);
            let raw = m["msg"].as_str().unwrap_or_default();
            let parsed = parse_msg_body(
                raw,
                from_user_id,
                &from_nickname,
                from_avatar_url.as_deref(),
                time_ms,
            );
            out.push(PrivateMessage {
                id,
                from_user_id,
                from_nickname,
                from_avatar_url,
                to_user_id,
                time_ms,
                msg_type: parsed.msg_type,
                text: parsed.text,
                listen_invite: parsed.listen_invite,
                song_id: parsed.song_id,
                song_name: parsed.song_name,
                song_artist: parsed.song_artist,
                song_cover: parsed.song_cover,
                playlist_id: parsed.playlist_id,
                playlist_name: parsed.playlist_name,
            });
        }
        out.sort_by(|a, b| a.time_ms.cmp(&b.time_ms).then_with(|| a.id.cmp(&b.id)));
        Ok(out)
    }

    /// 发送文本私信（`/api/msg/private/send`）。
    pub async fn private_send(&self, user_id: u64, msg: &str) -> Result<Value> {
        self.request(
            "/api/msg/private/send",
            json!({
                "userIds": format!("[{user_id}]"),
                "msg": msg,
                "type": "text",
            }),
            Crypto::Weapi,
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_text_song_and_invite_messages() {
        let text_raw = json!({"type": 6, "msg": "晚上好，一起听歌吗"}).to_string();
        let t = parse_msg_body(&text_raw, 10, "小明", None, 1700000000000);
        assert_eq!(t.msg_type, 6);
        assert_eq!(t.text, "晚上好，一起听歌吗");
        assert!(t.listen_invite.is_none());

        let song_raw = json!({
            "type": 1,
            "msg": "",
            "song": {
                "id": 186016,
                "name": "晴天",
                "artists": [{"name": "周杰伦"}],
                "album": {"picUrl": "https://example.com/a.jpg"}
            }
        })
        .to_string();
        let s = parse_msg_body(&song_raw, 10, "小明", None, 1700000001000);
        assert_eq!(s.song_id, Some(186016));
        assert_eq!(s.song_name.as_deref(), Some("晴天"));
        assert_eq!(s.song_artist.as_deref(), Some("周杰伦"));
        assert_eq!(s.text, "[分享歌曲] 晴天");

        let inv_raw = json!({
            "type": 23,
            "generalMsg": {
                "title": "邀请你一起听《晴天》",
                "nativeUrl": "https://st.music.163.com/listen-together/share/?roomId=rm_1&inviterId=10&songId=186016"
            }
        })
        .to_string();
        let inv = parse_msg_body(&inv_raw, 10, "小明", None, 1700000002000);
        assert_eq!(inv.msg_type, 23);
        assert_eq!(inv.listen_invite.as_ref().map(|x| x.room_id.as_str()), Some("rm_1"));
    }
}
