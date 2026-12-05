import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../music/netease_source.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';

String _two(int n) => n < 10 ? '0$n' : '$n';

/// 格式化私信时间：`今天 HH:mm`、`昨天 HH:mm` 或 `MM-DD HH:mm` / `YYYY-MM-DD HH:mm`。
String formatPmTime(int ms) {
  if (ms <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(dt.year, dt.month, dt.day);
  final diffDays = today.difference(day).inDays;
  final hm = '${_two(dt.hour)}:${_two(dt.minute)}';
  if (diffDays == 0) return '今天 $hm';
  if (diffDays == 1) return '昨天 $hm';
  if (dt.year == now.year) return '${_two(dt.month)}-${_two(dt.day)} $hm';
  return '${dt.year}-${_two(dt.month)}-${_two(dt.day)} $hm';
}

/// 完整消息时间戳：`YYYY-MM-DD HH:mm:ss`（当年省略年份）。
String formatPmFullTime(int ms) {
  if (ms <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  final now = DateTime.now();
  final hms = '${_two(dt.hour)}:${_two(dt.minute)}:${_two(dt.second)}';
  if (dt.year == now.year) {
    return '${_two(dt.month)}-${_two(dt.day)} $hms';
  }
  return '${dt.year}-${_two(dt.month)}-${_two(dt.day)} $hms';
}

/// 网易云私信系统页面：左侧会话列表 + 右侧聊天记录、时间轴、歌曲/一起听卡片与发送框。
class MessagesPage extends StatefulWidget {
  const MessagesPage({super.key});

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<MessagesPage> {
  final _msgCtrl = TextEditingController();
  final _msgFocus = FocusNode();
  final _scrollCtrl = ScrollController();
  bool _loaded = false;
  String _scrollSig = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final app = context.appRead;
        if (app.accounts.containsKey(NetEaseSource.sourceId)) {
          app.refreshPmThreads();
        }
      });
    }
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    _msgFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _send(AppState app, int uid) async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || app.pmSending) return;
    final ok = await app.sendPm(uid, text);
    if (ok && mounted) {
      _msgCtrl.clear();
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
      Future<void>.delayed(const Duration(milliseconds: 60), () {
        if (mounted && _scrollCtrl.hasClients) {
          _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final signedIn = app.accounts.containsKey(NetEaseSource.sourceId);
    final activeUid = app.pmActiveUserId;
    final sig = !app.pmLoadingHistory && activeUid != null && app.pmHistory.isNotEmpty
        ? '$activeUid:${app.pmHistory.length}:${app.pmHistory.last['id']}'
        : '';
    if (sig.isNotEmpty && sig != _scrollSig) {
      _scrollSig = sig;
      _scrollToBottom();
    }
    Map<String, dynamic>? activeThread;
    for (final t in app.pmThreads) {
      if (t['user_id'] == activeUid) {
        activeThread = t;
        break;
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 28, 36, 108),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: squircle(14, color: const Color(0xFFEC4141)),
                child: const Ico('broadcast', size: 20, color: white),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    tx(context.l10n.navMessages, 28, w: w800, f: F.wide),
                    const SizedBox(height: 2),
                    tx(
                      context.l10n.pmSubtitle,
                      13,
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
                )
              else
                Btn(
                  label: app.pmLoadingThreads ? '刷新中…' : '刷新会话',
                  icon: 'refresh',
                  size: BtnSize.s,
                  enabled: !app.pmLoadingThreads,
                  onTap: app.refreshPmThreads,
                ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(
            child: !signedIn
                ? Container(
                    alignment: Alignment.center,
                    decoration: squircle(20, color: P.raised),
                    child: tx('请先扫码登录网易云账号后使用私信功能', 15, w: w500, c: P.faint),
                  )
                : Row(
                    children: [
                      // 左侧会话列表
                      SizedBox(
                        width: 300,
                        child: Container(
                          decoration: squircle(
                            20,
                            color: P.raised,
                            side: BorderSide(
                              color: P.dark ? wa(0.07) : ba(0.06),
                            ),
                          ),
                          child: app.pmThreads.isEmpty
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(20),
                                    child: tx(
                                      app.pmLoadingThreads ? '正在加载私信会话…' : '暂无私信会话',
                                      14,
                                      w: w500,
                                      c: P.faint,
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  padding: const EdgeInsets.all(10),
                                  itemCount: app.pmThreads.length,
                                  itemBuilder: (context, i) {
                                    final t = app.pmThreads[i];
                                    final uid = (t['user_id'] as num?)?.toInt() ?? 0;
                                    final selected = uid == activeUid;
                                    final unread = (t['unread_count'] as num?)?.toInt() ?? 0;
                                    final timeMs =
                                        (t['last_msg_time_ms'] as num?)?.toInt() ?? 0;
                                    return _ThreadTile(
                                      avatar: '${t['avatar_url'] ?? ''}',
                                      name: '${t['nickname'] ?? '网易云用户'}',
                                      preview: '${t['last_msg_text'] ?? ''}',
                                      timeText: formatPmTime(timeMs),
                                      unread: unread,
                                      selected: selected,
                                      onTap: () => app.openPmThread(uid),
                                    );
                                  },
                                ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      // 右侧聊天详情
                      Expanded(
                        child: Container(
                          decoration: squircle(
                            20,
                            color: P.raised,
                            side: BorderSide(
                              color: P.dark ? wa(0.07) : ba(0.06),
                            ),
                          ),
                          child: activeUid == null || activeThread == null
                              ? Center(
                                  child: tx('选择左侧好友查看私信记录', 14, w: w500, c: P.faint),
                                )
                              : Column(
                                  children: [
                                    // 对话头部
                                    Container(
                                      padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
                                      decoration: BoxDecoration(
                                        border: Border(
                                          bottom: BorderSide(
                                            color: P.dark ? wa(0.07) : ba(0.06),
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Cover(
                                            '${activeThread['avatar_url'] ?? ''}',
                                            w: 36,
                                            h: 36,
                                            r: 18,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: tx(
                                              '${activeThread['nickname'] ?? '网易云用户'}',
                                              16,
                                              w: w700,
                                            ),
                                          ),
                                          Btn(
                                            label: '刷新对话',
                                            icon: 'refresh',
                                            size: BtnSize.s,
                                            enabled: !app.pmLoadingHistory,
                                            onTap: () => app.openPmThread(activeUid),
                                          ),
                                        ],
                                      ),
                                    ),
                                    // 消息流
                                    Expanded(
                                      child: app.pmLoadingHistory && app.pmHistory.isEmpty
                                          ? Center(
                                              child: tx('正在加载聊天记录…', 14, w: w500, c: P.faint),
                                            )
                                          : app.pmHistory.isEmpty
                                              ? Center(
                                                  child: tx('暂无消息记录', 14, w: w500, c: P.faint),
                                                )
                                              : ListView.builder(
                                                  controller: _scrollCtrl,
                                                  padding: const EdgeInsets.fromLTRB(
                                                    20,
                                                    16,
                                                    20,
                                                    16,
                                                  ),
                                                  itemCount: app.pmHistory.length,
                                                  itemBuilder: (context, i) {
                                                    final m = app.pmHistory[i];
                                                    final tMs =
                                                        (m['time_ms'] as num?)?.toInt() ?? 0;
                                                    final prevMs = i > 0
                                                        ? ((app.pmHistory[i - 1]['time_ms']
                                                                    as num?)
                                                                ?.toInt() ??
                                                            0)
                                                        : 0;
                                                    final showHeader =
                                                        i == 0 || (tMs - prevMs).abs() > 300000;
                                                    final fromUid =
                                                        (m['from_user_id'] as num?)?.toInt() ?? 0;
                                                    final isMe = fromUid != activeUid;
                                                    return Column(
                                                      children: [
                                                        if (showHeader && tMs > 0)
                                                          Padding(
                                                            padding: const EdgeInsets.symmetric(
                                                              vertical: 10,
                                                            ),
                                                            child: tx(
                                                              formatPmFullTime(tMs),
                                                              11,
                                                              w: w500,
                                                              c: P.faint,
                                                            ),
                                                          ),
                                                        _MessageBubble(
                                                          msg: m,
                                                          isMe: isMe,
                                                          timeLabel: formatPmTime(tMs),
                                                        ),
                                                      ],
                                                    );
                                                  },
                                                ),
                                    ),
                                    // 底部发送栏
                                    Container(
                                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                                      decoration: BoxDecoration(
                                        border: Border(
                                          top: BorderSide(
                                            color: P.dark ? wa(0.07) : ba(0.06),
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          if (app.inListenRoom &&
                                              '${app.listenRoom?['share_url'] ?? ''}'
                                                  .isNotEmpty) ...[
                                            Btn(
                                              label: '发一起听邀请',
                                              icon: 'headphones',
                                              size: BtnSize.s,
                                              enabled: !app.pmSending,
                                              onTap: () => app.sendPm(
                                                activeUid,
                                                '来和我一起听歌吧：${app.listenRoom!['share_url']}',
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                          ],
                                          Expanded(
                                            child: Container(
                                              height: 40,
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 14,
                                              ),
                                              decoration: squircle(
                                                20,
                                                color: P.ground,
                                                side: BorderSide(
                                                  color: P.dark ? wa(0.1) : ba(0.08),
                                                ),
                                              ),
                                              alignment: Alignment.centerLeft,
                                              child: InputBox(
                                                controller: _msgCtrl,
                                                focusNode: _msgFocus,
                                                placeholder: '输入私信内容，回车发送…',
                                                onSubmitted: (_) => _send(app, activeUid),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Btn(
                                            label: app.pmSending ? '发送中…' : '发送',
                                            kind: BtnKind.primary,
                                            enabled: !app.pmSending,
                                            onTap: () => _send(app, activeUid),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _ThreadTile extends StatelessWidget {
  const _ThreadTile({
    required this.avatar,
    required this.name,
    required this.preview,
    required this.timeText,
    required this.unread,
    required this.selected,
    required this.onTap,
  });

  final String avatar;
  final String name;
  final String preview;
  final String timeText;
  final int unread;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: squircle(
            14,
            color: selected
                ? (P.dark ? wa(0.1) : ba(0.06))
                : const Color(0x00000000),
          ),
          child: Row(
            children: [
              Cover(avatar, w: 42, h: 42, r: 21),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: tx(name, 14, w: w700)),
                        if (timeText.isNotEmpty)
                          tx(timeText, 11, w: w500, c: P.faint),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: tx(preview, 12, w: w500, c: P.faint),
                        ),
                        if (unread > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: squircle(
                              10,
                              color: const Color(0xFFEC4141),
                            ),
                            child: tx(
                              unread > 99 ? '99+' : '$unread',
                              10,
                              w: w700,
                              c: white,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.msg,
    required this.isMe,
    required this.timeLabel,
  });

  final Map<String, dynamic> msg;
  final bool isMe;
  final String timeLabel;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final text = '${msg['text'] ?? ''}';
    final inv = msg['listen_invite'] is Map
        ? (msg['listen_invite'] as Map).cast<String, dynamic>()
        : null;
    final songId = msg['song_id'];
    final songName = '${msg['song_name'] ?? ''}';
    final songArtist = '${msg['song_artist'] ?? ''}';
    final songCover = '${msg['song_cover'] ?? ''}';

    final bubbleBg = isMe
        ? const Color(0xFFEC4141)
        : (P.dark ? wa(0.08) : ba(0.05));
    final fg = isMe ? white : P.ink;
    final subFg = isMe ? wa(0.8) : P.faint;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        mainAxisAlignment: isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMe) ...[
            Cover('${msg['from_avatar_url'] ?? ''}', w: 32, h: 32, r: 16),
            const SizedBox(width: 10),
          ],
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: squircle(16, color: bubbleBg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (text.isNotEmpty)
                      tx(text, 14, w: w500, c: fg, lines: 12),
                    if (inv != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: squircle(
                          12,
                          color: isMe ? wa(0.16) : P.ground,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  tx(
                                    '一起听房间 ${inv['room_id'] ?? ''}',
                                    12,
                                    w: w700,
                                    c: fg,
                                  ),
                                  if ('${inv['song_id'] ?? ''}'.isNotEmpty)
                                    tx(
                                      '歌曲 ID: ${inv['song_id']}',
                                      11,
                                      w: w500,
                                      c: subFg,
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            () {
                              final tMs = (msg['time_ms'] as num?)?.toInt() ?? 0;
                              final tooOld = tMs > 0 &&
                                  DateTime.now().millisecondsSinceEpoch - tMs >
                                      12 * 3600 * 1000;
                              final active = inv['active'] != false && !tooOld;
                              return Btn(
                                label: active ? '接受并进房' : '已失效',
                                kind: active ? BtnKind.primary : BtnKind.secondary,
                                size: BtnSize.s,
                                enabled: active && !app.listenBusy,
                                onTap: active
                                    ? () => app.joinListenRoom(
                                          '${inv['room_id'] ?? ''}:${inv['inviter_id'] ?? ''}',
                                        )
                                    : () {},
                              );
                            }(),
                          ],
                        ),
                      ),
                    ],
                    if (songId != null && songName.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => app.playNetEaseSongById('$songId'),
                          child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: squircle(
                            12,
                            color: isMe ? wa(0.16) : P.ground,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Cover(songCover, w: 38, h: 38, r: 8),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    tx(songName, 13, w: w700, c: fg),
                                    if (songArtist.isNotEmpty)
                                      tx(songArtist, 11, w: w500, c: subFg),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Ico('play', size: 16, color: fg),
                            ],
                          ),
                        ),
                        ),
                      ),
                    ],
                    if (timeLabel.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      tx(timeLabel, 10, w: w500, c: subFg),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
