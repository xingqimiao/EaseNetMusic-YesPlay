import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import 'app_localizations.dart';

export 'app_localizations.dart';

/// App language options (including "follow system").
class AppLanguage {
  const AppLanguage({
    required this.code,
    required this.nativeName,
    required this.locale,
    required this.bcp47,
  });

  /// Identifier persisted in prefs.json.
  final String code;

  /// Native language name; empty for follow system (translated in the current language).
  final String nativeName;

  /// Passed to WidgetsApp.locale; null for follow system.
  final Locale? locale;

  /// BCP-47 tag passed to the plugin runtime (host.language()); for follow system, decided by the effective locale.
  final String bcp47;

  static const system = AppLanguage(
    code: 'system',
    nativeName: '',
    locale: null,
    bcp47: '',
  );

  static const List<AppLanguage> values = [
    system,
    AppLanguage(
      code: 'zh',
      nativeName: '简体中文',
      locale: Locale('zh'),
      bcp47: 'zh-CN',
    ),
    AppLanguage(
      code: 'zh_Hant',
      nativeName: '繁體中文',
      locale: Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      bcp47: 'zh-TW',
    ),
    AppLanguage(
      code: 'en',
      nativeName: 'English',
      locale: Locale('en'),
      bcp47: 'en',
    ),
  ];

  static AppLanguage byCode(String? code) =>
      values.firstWhere((e) => e.code == code, orElse: () => system);

  String displayName(AppLocalizations l) =>
      code == 'system' ? l.langSystem : nativeName;
}

/// Resolves the system language list to a supported Locale (Traditional Chinese maps to zh_Hant, unknown languages fall back to en).
Locale resolveAppLocale(
  List<Locale>? locales,
  Iterable<Locale> supportedLocales,
) {
  if (locales != null) {
    for (final loc in locales) {
      if (loc.languageCode == 'zh') {
        final isHant =
            loc.scriptCode == 'Hant' ||
            const {'TW', 'HK', 'MO'}.contains(loc.countryCode?.toUpperCase());
        return isHant
            ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')
            : const Locale('zh');
      }
      if (loc.languageCode == 'en') {
        return const Locale('en');
      }
    }
  }
  return const Locale('en');
}

/// Converts a Locale into the BCP-47 tag used by plugins.
String bcp47Of(Locale locale) {
  if (locale.languageCode == 'zh') {
    return locale.scriptCode == 'Hant' ? 'zh-TW' : 'zh-CN';
  }
  return locale.languageCode;
}

/// Global current localizations, for logic without a BuildContext (AppState, Updater, plugin loading, etc.).
/// Defaults to Chinese for unit tests without UI; synced automatically in WidgetsApp.builder.
AppLocalizations L = lookupAppLocalizations(const Locale('zh'));

/// The effective Locale, updated together with [L].
Locale currentLocale = const Locale('zh');

/// Called when the effective language changes (user changed it or the system language changed), e.g. to notify plugins.
void Function(Locale locale)? onGlobalLocaleChanged;

void syncGlobalL10n(BuildContext context) {
  final loc = Localizations.localeOf(context);
  final changed = loc != currentLocale;
  currentLocale = loc;
  L = AppLocalizations.of(context);
  if (changed) onGlobalLocaleChanged?.call(loc);
}

/// The reverse of [bcp47Of]: the plugin isolate uses it to pick strings in the same language.
AppLocalizations l10nForTag(String tag) {
  final parts = tag.split(RegExp('[-_]'));
  final lang = parts.first.toLowerCase();
  final hant =
      lang == 'zh' &&
      parts
          .skip(1)
          .any(
            (x) => const {'tw', 'hk', 'mo', 'hant'}.contains(x.toLowerCase()),
          );
  return lookupAppLocalizations(
    resolveAppLocale([
      hant
          ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')
          : Locale(lang),
    ], AppLocalizations.supportedLocales),
  );
}

extension L10nX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// Fork 自定义功能的简/繁/英三语扩展，保持界面语言统一。
extension ForkL10nX on AppLocalizations {
  bool get _isZh => localeName.startsWith('zh');
  bool get _isHant =>
      localeName.startsWith('zh_Hant') ||
      localeName.contains('TW') ||
      localeName.contains('HK') ||
      localeName.contains('MO');

  String _tr(String zh, String hant, String en) =>
      _isZh ? (_isHant ? hant : zh) : en;

  String get navListenTogether => _tr('一起听', '一起聽', 'Listen Together');
  String get navMessages => _tr('私信', '私信', 'Messages');

  String get foliaStageConnect =>
      _tr('连接 Folia 舞台 ↗', '連接 Folia 舞台 ↗', 'Connect Folia Stage ↗');
  String get foliaStageConnected =>
      _tr('Folia 舞台 · 已连接', 'Folia 舞台 · 已連接', 'Folia Stage · Connected');
  String get foliaFullscreenLabel => _tr('全屏纯享', '全螢幕純享', 'Fullscreen');
  String get foliaShowCoverLabel => _tr('显示封面', '顯示封面', 'Show Cover');
  String get foliaLuminous =>
      _tr('Folia · 流光', 'Folia · 流光', 'Folia · Luminous');
  String get foliaMindscape =>
      _tr('Folia · 心象', 'Folia · 心象', 'Folia · Mindscape');
  String get foliaClassic =>
      _tr('YesPlayMusic 原版', 'YesPlayMusic 原版', 'YesPlayMusic Classic');
  String get foliaTransShort => _tr('译', '譯', 'Trans');

  String menuCurrentQuality(String q) =>
      _tr('当前音质：$q', '目前音質：$q', 'Quality: $q');
  String get qualityIdle => _tr('未播放', '未播放', 'Idle');
  String get qualityLocal => _tr('本地音源', '本地音源', 'Local');
  String get qualityStandard =>
      _tr('标准 (128kbps)', '標準 (128kbps)', 'Standard (128kbps)');
  String get qualityHigh =>
      _tr('极高 (320kbps)', '極高 (320kbps)', 'High (320kbps)');
  String get qualityLossless =>
      _tr('无损 (FLAC)', '無損 (FLAC)', 'Lossless (FLAC)');
  String get qualityHires =>
      _tr('Hi-Res (高解析)', 'Hi-Res (高解析)', 'Hi-Res');
  String get qualityLevelStandard => _tr('标准', '標準', 'Standard');
  String get qualityLevelExHigh => _tr('极高', '極高', 'ExHigh');
  String get qualityLevelLossless => _tr('无损', '無損', 'Lossless');
  String get qualityTrialTag => _tr('试听版', '試聽版', 'Trial');
  String get toastFreeTrial => _tr(
        '当前为 VIP 试听片段（限时），完整版需网易云 VIP',
        '目前為 VIP 試聽片段（限時），完整版需網易雲 VIP',
        'Playing limited VIP preview; full track requires VIP',
      );

  String get settingsNeteaseQuality =>
      _tr('网易云音质', '網易雲音質', 'NetEase Quality');
  String get settingsFoliaStage =>
      _tr('Folia 舞台联动', 'Folia 舞台連動', 'Folia Stage Sync');
  String get settingsFoliaConnect => _tr('连接 / 启动', '連接 / 啟動', 'Connect');
  String get settingsFoliaDisconnect => _tr('断开连接', '中斷連接', 'Disconnect');
  String get settingsFoliaDownload =>
      _tr('下载官方 Folia', '下載官方 Folia', 'Download Folia');
  String settingsFoliaHint(bool connected) => connected
      ? _tr(
          '已连接 Folia 舞台（自动推送曲目、逐字歌词与进度）',
          '已連接 Folia 舞台（自動推送曲目、逐字歌詞與進度）',
          'Connected to Folia Stage (syncing track, lyrics & clock)',
        )
      : _tr(
          '需在官方 Folia 设置中开启「舞台模式」，开启后自动发现本机端口',
          '需在官方 Folia 設定中開啟「舞台模式」，開啟後自動探索本機埠',
          'Enable Stage Mode in Folia settings; auto-discovers local port',
        );

  String get aboutForkDisabled =>
      _tr('Fork 分支版 · 已禁用更新', 'Fork 分支版 · 已停用更新', 'Fork Build · Updates Off');
  String get aboutForkDisabledHint => _tr(
        '当前为定制分支，已关闭上游自动检查更新',
        '目前為自訂分支，已關閉上游自動檢查更新',
        'Custom fork build; upstream update checks are disabled',
      );

  String get ltSubtitle => _tr(
        '与网易云音乐好友同步切歌、暂停与播放进度',
        '與網易雲音樂好友同步切歌、暫停與播放進度',
        'Sync playback, track switches, and progress with friends',
      );
  String get pmSubtitle => _tr(
        '查看网易云好友私信、消息时间、分享歌曲与一起听邀请',
        '查看網易雲好友私信、訊息時間、分享歌曲與一起聽邀請',
        'Read NetEase messages, timestamps, shared songs & invites',
      );
}

/// Date line above the home page's large title (formatted for the current language).
String formatHomeDate(DateTime d, Locale locale) {
  final tag = locale.toLanguageTag();
  try {
    return DateFormat.MMMMEEEEd(tag).format(d);
  } catch (_) {
    // Without date data (initializeDateFormatting in main), only en_US is built in
    return DateFormat.MMMMEEEEd('en_US').format(d);
  }
}

String formatCount(int count, Locale locale) =>
    NumberFormat.decimalPattern(locale.toLanguageTag()).format(count);

/// Abbreviated play / comment counts: CJK uses 万/亿, English K/M/B, other languages their CLDR short forms.
String formatShortCount(int n, Locale locale) {
  String one(double v) => v >= 10
      ? '${v.round()}'
      : v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  final lang = locale.languageCode;
  if (lang == 'zh') {
    final hant = locale.scriptCode == 'Hant';
    if (n >= 100000000) return '${one(n / 100000000)} ${hant ? '億' : '亿'}';
    if (n >= 10000) return '${one(n / 10000)} ${hant ? '萬' : '万'}';
    return '$n';
  }
  if (lang == 'ja') {
    if (n >= 100000000) return '${one(n / 100000000)}億';
    if (n >= 10000) return '${one(n / 10000)}万';
    return '$n';
  }
  if (lang == 'ko') {
    if (n >= 100000000) return '${one(n / 100000000)}억';
    if (n >= 10000) return '${one(n / 10000)}만';
    return '$n';
  }
  if (lang != 'en') {
    // Other languages use their own abbreviations and decimal separator
    // (de 1,2 Mio., fr 1,2 M, ru 1,2 млн).
    return NumberFormat.compact(locale: lang).format(n);
  }
  if (n >= 1000000000) return '${one(n / 1000000000)}B';
  if (n >= 1000000) return '${one(n / 1000000)}M';
  if (n >= 1000) return '${one(n / 1000)}K';
  return '$n';
}

/// Storage size such as "1.5 GB" or "320 MB", with the locale's decimal separator.
String formatBytes(int bytes, Locale locale) {
  final tag = locale.languageCode;
  final gb = bytes / (1 << 30);
  if (gb >= 1) return '${NumberFormat('0.0', tag).format(gb)} GB';
  final mb = bytes / (1 << 20);
  final n = mb < 10 ? NumberFormat('0.0', tag).format(mb) : '${mb.round()}';
  return '$n MB';
}

/// List separator: the ideographic comma for Chinese and Japanese, ", " for other languages.
String listJoiner(Locale locale) =>
    (locale.languageCode == 'zh' || locale.languageCode == 'ja') ? '、' : ', ';
