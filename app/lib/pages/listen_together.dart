import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../music/netease_source.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';
import 'messages.dart';

/// 一起听（Listen Together）房间管理、私信邀请与实时同步页面。
class ListenTogetherPage extends StatefulWidget {
  const ListenTogetherPage({super.key});

  @override
  State<ListenTogetherPage> createState() => _ListenTogetherPageState();
}

class _ListenTogetherPageState extends State<ListenTogetherPage> {
  final _linkCtrl = TextEditingController();
  final _linkFocus = FocusNode();
  bool _loadedInvites = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadedInvites) {
      _loadedInvites = true;
      final app = context.appRead;
      if (app.accounts.containsKey(NetEaseSource.sourceId)) {
        app.refreshListenInvites();
      }
    }
  }

  @override
  void dispose() {
    _linkCtrl.dispose();
    _linkFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final room = app.listenRoom;
    final inRoom = room != null && room['in_room'] == true;
    final signedIn = app.accounts.containsKey(NetEaseSource.sourceId);

    return ListView(
      padding: const EdgeInsets.fromLTRB(48, 36, 48, 120),
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: squircle(14, color: const Color(0xFFEC4141)),
              child: const Ico('headphones', size: 22, color: white),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  tx(context.l10n.navListenTogether, 30, w: w800, f: F.wide),
                  const SizedBox(height: 4),
                  tx(
                    context.l10n.ltSubtitle,
                    14,
                    w: w500,
                    c: P.faint,
                  ),
                ],
              ),
            ),
            if (!signedIn)
              Btn(
                label: '扫码登录网易云',
                kind: BtnKind.primary,
                onTap: () {
                  final src = app.sources[NetEaseSource.sourceId];
                  if (src != null) app.signIn(src);
                },
              ),
          ],
        ),
        const SizedBox(height: 28),
        if (inRoom) _RoomCard(room: room) else _LobbyCard(
          linkCtrl: _linkCtrl,
          linkFocus: _linkFocus,
        ),
        if (!inRoom) ...[
          const SizedBox(height: 32),
          Row(
            children: [
              tx('私信邀请卡片（type: 23）', 18, w: w700, f: F.semi),
              const SizedBox(width: 12),
              Btn(
                label: '刷新',
                icon: 'refresh',
                size: BtnSize.s,
                onTap: app.refreshListenInvites,
              ),
              const SizedBox(width: 8),
              Btn(
                label: '打开私信',
                icon: 'broadcast',
                size: BtnSize.s,
                onTap: () => app.go('/messages'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (app.listenInvites.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: squircle(
                18,
                color: P.raised,
                side: BorderSide(color: P.dark ? wa(0.06) : ba(0.06)),
              ),
              child: tx(
                signedIn
                    ? '暂未在最近私信中发现一起听邀请，点击上方刷新或直接粘贴好友发来的分享链接'
                    : '登录后可自动读取私信收件箱中的一起听邀请',
                14,
                w: w500,
                c: P.faint,
              ),
            )
          else
            Column(
              children: [
                for (final inv in app.listenInvites)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _InviteRow(invite: inv),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}

class _LobbyCard extends StatelessWidget {
  const _LobbyCard({required this.linkCtrl, required this.linkFocus});
  final TextEditingController linkCtrl;
  final FocusNode linkFocus;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: squircle(
        20,
        color: P.raised,
        side: BorderSide(color: P.dark ? wa(0.08) : ba(0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          tx('发起或加入房间', 18, w: w700, f: F.semi),
          const SizedBox(height: 16),
          Row(
            children: [
              Btn(
                label: app.listenBusy ? '处理中…' : '创建一起听房间',
                icon: 'plus',
                kind: BtnKind.primary,
                enabled: !app.listenBusy,
                onTap: app.createListenRoom,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: squircle(
                    20,
                    color: P.ground,
                    side: BorderSide(color: P.dark ? wa(0.1) : ba(0.08)),
                  ),
                  alignment: Alignment.centerLeft,
                  child: InputBox(
                    controller: linkCtrl,
                    focusNode: linkFocus,
                    placeholder: '粘贴网易云一起听分享链接（st.music.163.com/...）或房间号',
                    onSubmitted: (v) {
                      if (v.trim().isNotEmpty && !app.listenBusy) {
                        app.joinListenRoom(v.trim());
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Btn(
                label: '加入房间',
                enabled: !app.listenBusy,
                onTap: () {
                  final v = linkCtrl.text.trim();
                  if (v.isEmpty) {
                    showToast('请先粘贴分享链接或输入房间号');
                    return;
                  }
                  app.joinListenRoom(v);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.room});
  final Map<String, dynamic> room;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final roomId = '${room['room_id'] ?? ''}';
    final shareUrl = '${room['share_url'] ?? ''}';
    final isHost = room['is_host'] == true;
    final users = (room['users'] as List?) ?? const [];
    final t = app.track;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: squircle(
        20,
        color: P.raised,
        side: BorderSide(color: const Color(0xFFEC4141).withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: Color(0xFF34C759),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              tx(
                '正在一起听 · 房间 $roomId（${isHost ? '房主' : '成员'}）',
                18,
                w: w700,
                f: F.semi,
              ),
              const Spacer(),
              if (shareUrl.isNotEmpty) ...[
                Btn(
                  label: '复制邀请链接',
                  icon: 'link',
                  size: BtnSize.s,
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: shareUrl));
                    showToast('已复制一起听邀请链接');
                  },
                ),
                const SizedBox(width: 8),
              ],
              Btn(
                label: isHost ? '结束房间' : '退出房间',
                icon: 'close',
                size: BtnSize.s,
                enabled: !app.listenBusy,
                onTap: app.leaveListenRoom,
              ),
            ],
          ),
          if (shareUrl.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: squircle(12, color: P.ground),
              child: tx(shareUrl, 12, w: w500, c: P.faint, lines: 2),
            ),
          ],
          const SizedBox(height: 20),
          tx('房间成员（${users.length}）', 14, w: w600, c: P.faint),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              if (users.isEmpty)
                tx('等待好友通过链接或私信加入…', 13, w: w500, c: P.faint)
              else
                for (final u in users)
                  if (u is Map)
                    Container(
                      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
                      decoration: squircle(20, color: P.ground),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Cover(
                            '${u['avatar_url'] ?? ''}',
                            w: 28,
                            h: 28,
                            r: 14,
                          ),
                          const SizedBox(width: 8),
                          tx('${u['nickname'] ?? '网易云用户'}', 13, w: w600),
                        ],
                      ),
                    ),
            ],
          ),
          if (app.hasQueue) ...[
            const SizedBox(height: 22),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: squircle(16, color: P.ground),
              child: Row(
                children: [
                  Cover(t.cover, w: 48, h: 48, r: 10),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        tx(t.title, 15, w: w700),
                        const SizedBox(height: 2),
                        tx(t.artist, 13, w: w500, c: P.faint),
                      ],
                    ),
                  ),
                  Btn(
                    label: app.playing ? '暂停' : '播放',
                    icon: app.playing ? 'pause' : 'play',
                    size: BtnSize.s,
                    onTap: app.togglePlay,
                  ),
                  const SizedBox(width: 8),
                  Btn(
                    label: '打开歌词',
                    size: BtnSize.s,
                    onTap: () => app.openNowPlaying(NpTab.lyrics),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _InviteRow extends StatelessWidget {
  const _InviteRow({required this.invite});
  final Map<String, dynamic> invite;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final roomId = '${invite['room_id'] ?? ''}';
    final inviterId = '${invite['inviter_id'] ?? ''}';
    final name = '${invite['inviter_name'] ?? '好友'}';
    final title = '${invite['title'] ?? '邀请你一起听'}';
    final avatar = '${invite['inviter_avatar'] ?? ''}';
    final timeMs = (invite['time_ms'] as num?)?.toInt() ?? 0;
    final timeText = formatPmTime(timeMs);
    final active = invite['active'] != false;

    return Opacity(
      opacity: active ? 1.0 : 0.56,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: squircle(
          16,
          color: P.raised,
          side: BorderSide(color: P.dark ? wa(0.06) : ba(0.06)),
        ),
        child: Row(
          children: [
            Cover(avatar, w: 42, h: 42, r: 21),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: tx('$name · $title', 14, w: w600)),
                      if (timeText.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        tx(timeText, 12, w: w500, c: P.faint),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  tx('房间号: $roomId', 12, w: w500, c: P.faint),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Btn(
              label: active ? '接受并进房' : '已失效',
              kind: active ? BtnKind.primary : BtnKind.secondary,
              size: BtnSize.s,
              enabled: active && !app.listenBusy,
              onTap: active
                  ? () => app.joinListenRoom('$roomId:$inviterId')
                  : () {},
            ),
          ],
        ),
      ),
    );
  }
}
