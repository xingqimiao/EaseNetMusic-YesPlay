import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/netease_source.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/listen_together.dart';
import 'package:yesplaymusic/pages/messages.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import '../pages/pages_smoke_test.dart' show appFor, prepareEnv;

void main() {
  setUpAll(prepareEnv);

  test('NetEaseSource 声明完整核心能力', () {
    final src = NetEaseSource(onSignInPrompt: (_, _) {});
    expect(src.id, 'netease');
    expect(src.can(Op.signIn), isTrue);
    expect(src.can(Op.home), isTrue);
    expect(src.can(Op.browse), isTrue);
    expect(src.can(Op.search), isTrue);
    expect(src.can(Op.lyrics), isTrue);
    expect(src.can(Op.stream), isTrue);
    expect(src.can(Op.comments), isTrue);
  });

  test('LyricLine 保留逐字时间轴与行结束时间', () {
    const words = [
      m.LyricWord(start: 1000, end: 1400, text: '晴'),
      m.LyricWord(start: 1400, end: 1900, text: '天'),
    ];
    const line = LyricLine('晴天', 'Sunny Day', 1000, null, 2000, words);
    expect(line.end, 2000);
    expect(line.words.length, 2);
    expect(line.words.first.text, '晴');
  });

  test('AppState 默认开启 Folia 全屏纯享歌词并支持风格切换', () {
    final app = AppState();
    addTearDown(app.dispose);
    expect(app.foliaFullscreen, isTrue);
    expect(app.foliaStyle, FoliaStyle.luminous);
    app.setFoliaStyle(FoliaStyle.mindscape);
    expect(app.foliaStyle, FoliaStyle.mindscape);
    app.toggleFoliaFullscreen();
    expect(app.foliaFullscreen, isFalse);
  });

  testWidgets('ListenTogetherPage 渲染大厅与房间状态', (t) async {
    final app = AppState();
    addTearDown(app.dispose);
    await t.pumpWidget(
      appFor(app, child: const TipScope(child: ListenTogetherPage())),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('创建一起听房间'), findsOneWidget);
    expect(find.text('加入房间'), findsOneWidget);

    app.listenRoom = {
      'in_room': true,
      'room_id': 'rm_test_01',
      'share_url': 'https://st.music.163.com/listen-together/share/?roomId=rm_test_01',
      'is_host': true,
      'users': [
        {'user_id': 1, 'nickname': 'Alice', 'avatar_url': ''},
      ],
    };
    app.update(() {});
    await t.pump();
    expect(find.text('正在一起听 · 房间 rm_test_01（房主）'), findsOneWidget);
    expect(find.text('复制邀请链接'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('MessagesPage 可渲染未登录提示并格式化私信时间', (t) async {
    final app = AppState();
    addTearDown(app.dispose);
    await t.pumpWidget(
      appFor(app, child: const TipScope(child: MessagesPage())),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('私信'), findsOneWidget);
    expect(find.text('请先扫码登录网易云账号后使用私信功能'), findsOneWidget);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    expect(formatPmTime(nowMs), startsWith('今天 '));
    app.setNeteaseQuality('hires');
    expect(app.neteaseQuality, 'hires');
  });
}
