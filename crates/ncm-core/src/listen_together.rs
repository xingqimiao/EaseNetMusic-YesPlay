//! 一起听（Listen Together）房间状态机与同步辅助逻辑。

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;

use ncm_api::{
    ListenHeartbeat, ListenInvite, ListenPlayCommand, ListenRoomUser, listen_together_share_url,
    parse_listen_together_link,
};
use ncm_player::PlaybackState;
use serde::{Deserialize, Serialize};
use tokio::task::JoinHandle;

use crate::{Core, CoreEvent, Error, Result};

/// 进度偏差校准阈值（毫秒）：本地与远端偏差超过此值才执行 `seek`，防止抖动卡顿。
pub const DRIFT_SEEK_THRESHOLD_MS: u64 = 2500;

/// 纯函数：判断本地进度与远端进度偏差是否需要触发 `seek` 对齐。
pub fn should_seek_for_drift(local_ms: u64, remote_ms: u64, threshold_ms: u64) -> bool {
    local_ms.abs_diff(remote_ms) > threshold_ms
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ListenRoomState {
    pub in_room: bool,
    pub room_id: String,
    pub inviter_id: Option<u64>,
    pub share_url: String,
    pub is_host: bool,
    pub users: Vec<ListenRoomUser>,
    pub current_song_id: Option<u64>,
    pub remote_playing: bool,
    pub remote_progress_ms: u64,
}

#[derive(Default)]
pub(crate) struct ListenTogetherManager {
    state: Mutex<Option<ListenRoomState>>,
    task: Mutex<Option<JoinHandle<()>>>,
    client_seq: AtomicU64,
    /// 防回环：正在应用远端同步指令时置 true，避免本地播放器事件重复上报。
    applying_remote: AtomicBool,
}

impl ListenTogetherManager {
    pub fn snapshot(&self) -> Option<ListenRoomState> {
        self.state.lock().unwrap().clone()
    }

    pub fn is_applying_remote(&self) -> bool {
        self.applying_remote.load(Ordering::SeqCst)
    }

    pub fn next_seq(&self) -> u64 {
        self.client_seq.fetch_add(1, Ordering::SeqCst) + 1
    }

    pub fn set_state(&self, st: Option<ListenRoomState>) {
        *self.state.lock().unwrap() = st;
    }

    pub fn stop_task(&self) {
        if let Some(h) = self.task.lock().unwrap().take() {
            h.abort();
        }
    }

    pub fn set_task(&self, h: JoinHandle<()>) {
        let mut guard = self.task.lock().unwrap();
        if let Some(old) = guard.take() {
            old.abort();
        }
        *guard = Some(h);
    }

    pub fn with_remote_guard<F, R>(&self, f: F) -> R
    where
        F: FnOnce() -> R,
    {
        struct Reset<'a>(&'a AtomicBool);
        impl Drop for Reset<'_> {
            fn drop(&mut self) {
                self.0.store(false, Ordering::SeqCst);
            }
        }
        self.applying_remote.store(true, Ordering::SeqCst);
        let _guard = Reset(&self.applying_remote);
        f()
    }
}

impl Core {
    pub fn listen_together_snapshot(&self) -> Option<ListenRoomState> {
        self.listen_together.snapshot()
    }

    pub async fn listen_together_invites(&self) -> Result<Vec<ListenInvite>> {
        Ok(self.api.listen_together_invites().await?)
    }

    pub async fn listen_together_create(self: &Arc<Self>) -> Result<ListenRoomState> {
        let acc = self
            .api
            .account()
            .await?
            .ok_or_else(|| Error::Other("请先登录网易云账号".into()))?;
        let created = self.api.listen_together_room_create().await?;
        let checked = self
            .api
            .listen_together_room_check(&created.room_id)
            .await
            .unwrap_or(created.clone());
        let song = self.current_song();
        let st = ListenRoomState {
            in_room: true,
            room_id: checked.room_id.clone(),
            inviter_id: Some(acc.user_id),
            share_url: listen_together_share_url(
                &checked.room_id,
                acc.user_id,
                song.as_ref().map(|s| s.id),
            ),
            is_host: true,
            users: checked.users,
            current_song_id: song.as_ref().map(|s| s.id),
            remote_playing: self.player.state() == PlaybackState::Playing,
            remote_progress_ms: self.player.position_ms(),
        };
        self.listen_together.set_state(Some(st.clone()));
        self.emit(CoreEvent::ListenTogetherChanged(Some(st.clone())));
        self.spawn_listen_together_loop();
        Ok(st)
    }

    pub async fn listen_together_join(
        self: &Arc<Self>,
        link_or_id: &str,
    ) -> Result<ListenRoomState> {
        let parsed = parse_listen_together_link(link_or_id)
            .ok_or_else(|| Error::Other("无法识别一起听链接或房间号".into()))?;
        self.api
            .listen_together_accept(&parsed.room_id, parsed.inviter_id)
            .await?;
        let info = self
            .api
            .listen_together_room_check(&parsed.room_id)
            .await
            .unwrap_or_default();
        let status = self.api.listen_together_status().await.ok();
        let inviter = parsed
            .inviter_id
            .or(info.inviter_id)
            .or_else(|| status.as_ref().and_then(|s| s.room.as_ref()?.inviter_id))
            .unwrap_or(0);
        let song_id = status
            .as_ref()
            .and_then(|s| s.play.song_id)
            .or(parsed.song_id);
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
            remote_playing: status
                .as_ref()
                .and_then(|s| s.play.playing)
                .unwrap_or(false),
            remote_progress_ms: status
                .as_ref()
                .and_then(|s| s.play.progress_ms)
                .unwrap_or(0),
        };
        self.listen_together.set_state(Some(st.clone()));
        self.emit(CoreEvent::ListenTogetherChanged(Some(st.clone())));
        if let Some(sid) = song_id {
            self.apply_remote_song(sid, st.remote_playing, st.remote_progress_ms)
                .await;
        }
        self.spawn_listen_together_loop();
        Ok(st)
    }

    pub async fn listen_together_leave(&self) -> Result<()> {
        self.listen_together.stop_task();
        let prev = self.listen_together.snapshot();
        self.listen_together.set_state(None);
        self.emit(CoreEvent::ListenTogetherChanged(None));
        if let Some(st) = prev {
            let _ = self.api.listen_together_end(&st.room_id).await;
        }
        Ok(())
    }

    pub(crate) fn notify_listen_together_command(
        &self,
        command_type: &'static str,
        song_id: u64,
        playing: bool,
        progress_ms: u64,
    ) {
        if self.listen_together.is_applying_remote() {
            return;
        }
        let Some(st) = self.listen_together.snapshot() else {
            return;
        };
        let api = self.api.clone();
        let seq = self.listen_together.next_seq();
        let cmd = ListenPlayCommand {
            room_id: st.room_id,
            command_type: command_type.into(),
            progress_ms,
            play_status: if playing { "PLAY" } else { "PAUSE" }.into(),
            former_song_id: "-1".into(),
            target_song_id: song_id,
            client_seq: seq,
        };
        tokio::spawn(async move {
            let _ = api.listen_together_play_command(&cmd).await;
        });
    }

    fn spawn_listen_together_loop(self: &Arc<Self>) {
        let weak: Weak<Self> = Arc::downgrade(self);
        let handle = tokio::spawn(async move {
            let mut interval = tokio::time::interval(Duration::from_millis(2500));
            interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            loop {
                interval.tick().await;
                let Some(core) = weak.upgrade() else { break };
                let Some(mut cur_state) = core.listen_together.snapshot() else {
                    break;
                };
                let local_song_id = core.current_song().map(|s| s.id).unwrap_or(0);
                let local_playing = core.player.state() == PlaybackState::Playing;
                let local_pos = core.player.position_ms();

                match core
                    .api
                    .listen_together_heartbeat(
                        &cur_state.room_id,
                        local_song_id,
                        local_playing,
                        local_pos,
                    )
                    .await
                {
                    Ok(ListenHeartbeat::Ended) => {
                        core.listen_together.set_state(None);
                        core.emit(CoreEvent::ListenTogetherChanged(None));
                        core.emit(CoreEvent::Notice("对方已结束一起听房间".into()));
                        break;
                    }
                    Ok(ListenHeartbeat::Alive) => {}
                    Err(e) => {
                        tracing::debug!("listen_together heartbeat: {e}");
                    }
                }

                if let Ok(status) = core.api.listen_together_status().await {
                    if !status.in_room {
                        core.listen_together.set_state(None);
                        core.emit(CoreEvent::ListenTogetherChanged(None));
                        core.emit(CoreEvent::Notice("一起听房间已关闭".into()));
                        break;
                    }
                    if let Some(room) = status.room {
                        if !room.users.is_empty() {
                            cur_state.users = room.users;
                        }
                    }
                    if let Some(rsid) = status.play.song_id {
                        let rplay = status.play.playing.unwrap_or(cur_state.remote_playing);
                        let rpos = status.play.progress_ms.unwrap_or(0);
                        cur_state.current_song_id = Some(rsid);
                        cur_state.remote_playing = rplay;
                        cur_state.remote_progress_ms = rpos;
                        core.listen_together.set_state(Some(cur_state.clone()));
                        core.emit(CoreEvent::ListenTogetherChanged(Some(cur_state.clone())));

                        if rsid != local_song_id && rsid > 0 {
                            core.apply_remote_song(rsid, rplay, rpos).await;
                        } else {
                            core.apply_remote_playback(rplay, rpos);
                        }
                    } else {
                        core.listen_together.set_state(Some(cur_state.clone()));
                        core.emit(CoreEvent::ListenTogetherChanged(Some(cur_state)));
                    }
                }
            }
        });
        self.listen_together.set_task(handle);
    }

    async fn apply_remote_song(&self, song_id: u64, playing: bool, progress_ms: u64) {
        let Ok(mut songs) = self.api.song_detail(&[song_id]).await else {
            return;
        };
        let Some(song) = songs.pop() else {
            return;
        };
        self.listen_together.applying_remote.store(true, Ordering::SeqCst);
        self.play_list(vec![song], 0).await;
        if progress_ms > 1000 {
            self.player.seek(progress_ms);
        }
        if !playing {
            self.player.pause();
        }
        self.listen_together.applying_remote.store(false, Ordering::SeqCst);
    }

    fn apply_remote_playback(&self, remote_playing: bool, remote_progress_ms: u64) {
        self.listen_together.with_remote_guard(|| {
            let local_playing = self.player.state() == PlaybackState::Playing;
            if remote_playing && !local_playing {
                self.player.play();
            } else if !remote_playing && local_playing {
                self.player.pause();
            }
            let local_pos = self.player.position_ms();
            if remote_progress_ms > 0
                && should_seek_for_drift(local_pos, remote_progress_ms, DRIFT_SEEK_THRESHOLD_MS)
            {
                self.player.seek(remote_progress_ms);
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drift_seek_respects_threshold() {
        assert!(!should_seek_for_drift(10_000, 11_200, DRIFT_SEEK_THRESHOLD_MS));
        assert!(!should_seek_for_drift(10_000, 12_500, DRIFT_SEEK_THRESHOLD_MS));
        assert!(should_seek_for_drift(10_000, 12_501, DRIFT_SEEK_THRESHOLD_MS));
        assert!(should_seek_for_drift(15_000, 11_000, DRIFT_SEEK_THRESHOLD_MS));
    }

    #[test]
    fn echo_guard_resets_even_on_early_return() {
        let mgr = ListenTogetherManager::default();
        assert!(!mgr.is_applying_remote());
        mgr.with_remote_guard(|| {
            assert!(mgr.is_applying_remote());
        });
        assert!(!mgr.is_applying_remote());
    }
}
