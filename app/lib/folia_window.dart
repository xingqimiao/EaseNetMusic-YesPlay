import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'data.dart';

class FoliaStageConnection {
  const FoliaStageConnection({
    required this.baseUrl,
    required this.token,
    this.pid,
  });

  final String baseUrl;
  final String token;
  final int? pid;
}

enum FoliaConnectOutcome {
  connected,
  launchedWaiting,
  stageDisabled,
  notInstalled,
}

/// 官方 Folia (`chthollyphile/folia-major`) 桌面端 Stage Mode API 连接桥：
/// 自动读取 `%APPDATA%/folia-major/stage/connection.json`，推送曲目、逐字歌词（`POST /stage/lyrics`）与时钟（`POST /stage/lyrics/clock`）。
class FoliaStageBridge {
  FoliaStageBridge({required this.onDisconnect});

  final VoidCallback onDisconnect;

  FoliaStageConnection? _conn;
  int? _sessionUpdatedAt;
  String _pushedSig = '';
  Timer? _clockTimer;
  bool _pushingLyrics = false;
  ({
    Track track,
    List<LyricLine> lines,
    bool lyricsReady,
    int positionMs,
    bool playing,
    int offsetMs,
  })? _pendingSync;

  bool get isConnected => _conn != null;
  String? get baseUrl => _conn?.baseUrl;

  /// 自动在 `%APPDATA%` 下查找官方 Folia 写入的 `stage/connection.json`。
  static FoliaStageConnection? discoverConnection() {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData == null || appData.isEmpty) return null;
      final preferred = [
        p.join(appData, 'folia-major', 'stage', 'connection.json'),
        p.join(appData, 'Folia', 'stage', 'connection.json'),
      ];
      for (final path in preferred) {
        final c = _readConnFile(path);
        if (c != null) return c;
      }
      final root = Directory(appData);
      if (root.existsSync()) {
        for (final entry in root.listSync()) {
          if (entry is Directory) {
            final c = _readConnFile(p.join(entry.path, 'stage', 'connection.json'));
            if (c != null) return c;
          }
        }
      }
    } else if (Platform.isLinux) {
      final xdg = Platform.environment['XDG_RUNTIME_DIR'];
      if (xdg != null && xdg.isNotEmpty) {
        final c = _readConnFile(p.join(xdg, 'folia', 'stage.json'));
        if (c != null) return c;
      }
      final home = Platform.environment['HOME'] ?? '';
      if (home.isNotEmpty) {
        final c = _readConnFile(
          p.join(home, '.config', 'folia-major', 'stage', 'connection.json'),
        );
        if (c != null) return c;
      }
    } else if (Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? '';
      if (home.isNotEmpty) {
        for (final name in ['folia-major', 'Folia']) {
          final c = _readConnFile(
            p.join(home, 'Library', 'Application Support', name, 'stage', 'connection.json'),
          );
          if (c != null) return c;
        }
      }
    }
    return null;
  }

  static FoliaStageConnection? _readConnFile(String filePath) {
    final f = File(filePath);
    if (!f.existsSync()) return null;
    try {
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map<String, dynamic>) return null;
      final baseUrl = '${j['baseUrl'] ?? ''}'.trim();
      final token = '${j['token'] ?? ''}'.trim();
      if (baseUrl.isEmpty || token.isEmpty) return null;
      final pid = (j['pid'] as num?)?.toInt();
      return FoliaStageConnection(baseUrl: baseUrl, token: token, pid: pid);
    } catch (_) {
      return null;
    }
  }

  /// 查找本机已安装的官方 `Folia.exe`。
  static String? findFoliaExecutable() {
    if (!Platform.isWindows) return null;
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    final pf = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final candidates = [
      if (local.isNotEmpty) p.join(local, 'Programs', 'folia-major', 'Folia.exe'),
      if (local.isNotEmpty) p.join(local, 'Programs', 'Folia', 'Folia.exe'),
      p.join(pf, 'Folia', 'Folia.exe'),
      p.join(pf, 'folia-major', 'Folia.exe'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  /// 打开官方 Folia 下载页面。
  static Future<void> openDownloadPage() async {
    const url = 'https://github.com/chthollyphile/folia-major/releases/latest';
    if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', url], mode: ProcessStartMode.detached);
    } else if (Platform.isMacOS) {
      await Process.start('open', [url], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
    }
  }

  Future<bool> _checkHealth(String baseUrl) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.getUrl(Uri.parse('$baseUrl/stage/health'));
      final resp = await req.close();
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// 连接正在运行的官方 Folia；若未运行且已安装，则尝试自动拉起。
  Future<FoliaConnectOutcome> connectOrLaunch({
    String? manualBaseUrl,
    String? manualToken,
  }) async {
    FoliaStageConnection? found;
    if (manualBaseUrl != null &&
        manualBaseUrl.trim().isNotEmpty &&
        manualToken != null &&
        manualToken.trim().isNotEmpty) {
      found = FoliaStageConnection(
        baseUrl: manualBaseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        token: manualToken.trim(),
      );
    } else {
      found = discoverConnection();
    }

    if (found != null && await _checkHealth(found.baseUrl)) {
      _conn = found;
      _pushedSig = '';
      _startClockLoop();
      return FoliaConnectOutcome.connected;
    }

    final exe = findFoliaExecutable();
    if (exe != null) {
      await Process.start(exe, const [], mode: ProcessStartMode.detached);
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final c = discoverConnection();
        if (c != null && await _checkHealth(c.baseUrl)) {
          _conn = c;
          _pushedSig = '';
          _startClockLoop();
          return FoliaConnectOutcome.connected;
        }
      }
      return FoliaConnectOutcome.stageDisabled;
    }

    return found != null
        ? FoliaConnectOutcome.stageDisabled
        : FoliaConnectOutcome.notInstalled;
  }

  void _startClockLoop() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _onTick?.call();
    });
  }

  VoidCallback? _onTick;
  set onClockTick(VoidCallback? cb) => _onTick = cb;

  /// 把当前歌曲与网易云歌词推送到官方 Folia (`POST /stage/lyrics`)。
  Future<void> syncTrack({
    required Track track,
    required List<LyricLine> lines,
    required bool lyricsReady,
    required int positionMs,
    required bool playing,
    required int offsetMs,
  }) async {
    final conn = _conn;
    if (conn == null) return;
    if (track.title.isEmpty && lines.isEmpty) return;

    final sig = '${track.key}|${lines.length}|$lyricsReady';
    if (sig == _pushedSig && _sessionUpdatedAt != null) {
      return;
    }

    if (_pushingLyrics) {
      _pendingSync = (
        track: track,
        lines: lines,
        lyricsReady: lyricsReady,
        positionMs: positionMs,
        playing: playing,
        offsetMs: offsetMs,
      );
      return;
    }

    _pushingLyrics = true;
    try {
      final body = <String, dynamic>{
        'title': track.title,
        if (track.artist.isNotEmpty) 'artist': track.artist,
        if (track.album.isNotEmpty) 'album': track.album,
        if ((track.ref?.duration ?? 0) > 0 || track.seconds > 0)
          'durationMs': (track.ref?.duration ?? 0) > 0
              ? track.ref!.duration
              : track.seconds * 1000,
        'positionMs': (positionMs + offsetMs).clamp(0, 86400000),
        'paused': !playing,
      };

      final cover = track.cover;
      if (cover.startsWith('http://') || cover.startsWith('https://')) {
        body['coverUrl'] = cover;
      } else if (cover.isNotEmpty && File(cover).existsSync()) {
        final bytes = await File(cover).readAsBytes();
        if (bytes.length <= 1800 * 1024) {
          final ext = p.extension(cover).toLowerCase();
          final mime = switch (ext) {
            '.png' => 'image/png',
            '.webp' => 'image/webp',
            '.gif' => 'image/gif',
            _ => 'image/jpeg',
          };
          body['cover'] = {'mimeType': mime, 'data': base64Encode(bytes)};
        }
      }

      final lyricSrc = lyricsReady ? _buildNeteaseLyricSource(lines) : null;
      if (lyricSrc != null) {
        body['lyricSource'] = lyricSrc;
      }

      final res = await _postJson(conn, '/stage/lyrics', body);
      if (res != null) {
        _pushedSig = sig;
        final session = res['lyricsSession'];
        if (session is Map && session['updatedAt'] is num) {
          _sessionUpdatedAt = (session['updatedAt'] as num).toInt();
        }
      }
    } finally {
      _pushingLyrics = false;
      final pending = _pendingSync;
      _pendingSync = null;
      if (pending != null && _conn != null) {
        unawaited(
          syncTrack(
            track: pending.track,
            lines: pending.lines,
            lyricsReady: pending.lyricsReady,
            positionMs: pending.positionMs,
            playing: pending.playing,
            offsetMs: pending.offsetMs,
          ),
        );
      }
    }
  }

  /// 同步播放时钟 (`POST /stage/lyrics/clock`)。
  Future<void> syncClock({
    required int positionMs,
    required bool playing,
    required int offsetMs,
  }) async {
    final conn = _conn;
    final updatedAt = _sessionUpdatedAt;
    if (conn == null || updatedAt == null) return;
    await _postJson(conn, '/stage/lyrics/clock', {
      'positionMs': (positionMs + offsetMs).clamp(0, 86400000),
      'paused': !playing,
      'sessionUpdatedAt': updatedAt,
    });
  }

  Future<Map<String, dynamic>?> _postJson(
    FoliaStageConnection conn,
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.postUrl(Uri.parse('${conn.baseUrl}$path'));
      req.headers.set('Authorization', 'Bearer ${conn.token}');
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close();
      final text = await resp.transform(utf8.decoder).join();
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        await disconnect(notify: true);
        return null;
      }
      if (resp.statusCode == 409) {
        _pushedSig = '';
        _sessionUpdatedAt = null;
        return null;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300 && text.isNotEmpty) {
        final j = jsonDecode(text);
        return j is Map<String, dynamic> ? j : null;
      }
      return null;
    } on SocketException {
      await disconnect(notify: true);
      return null;
    } catch (e) {
      debugPrint('FoliaStageBridge error: $e');
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> disconnect({bool notify = false}) async {
    final conn = _conn;
    _conn = null;
    _sessionUpdatedAt = null;
    _pushedSig = '';
    _clockTimer?.cancel();
    _clockTimer = null;
    if (conn != null) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 1);
      try {
        final req = await client.deleteUrl(Uri.parse('${conn.baseUrl}/stage/state'));
        req.headers.set('Authorization', 'Bearer ${conn.token}');
        await req.close();
      } catch (_) {
      } finally {
        client.close();
      }
    }
    if (notify) onDisconnect();
  }

  static String _fmtLrcTime(int ms) {
    final clamped = ms < 0 ? 0 : ms;
    final m = clamped ~/ 60000;
    final s = (clamped % 60000) ~/ 1000;
    final cs = (clamped % 1000) ~/ 10;
    String two(int n) => n < 10 ? '0$n' : '$n';
    return '[${two(m)}:${two(s)}.${two(cs)}]';
  }

  static Map<String, dynamic>? _buildNeteaseLyricSource(List<LyricLine> lines) {
    if (lines.isEmpty) return null;
    final lrcBuf = StringBuffer();
    final transBuf = StringBuffer();
    final yrcBuf = StringBuffer();
    var hasWords = false;
    var hasTrans = false;

    for (final l in lines) {
      if (l.start < 0) continue;
      final tag = _fmtLrcTime(l.start);
      lrcBuf.writeln('$tag${l.text}');
      if (l.trans.isNotEmpty) {
        hasTrans = true;
        transBuf.writeln('$tag${l.trans}');
      }
      if (l.words.isNotEmpty) {
        hasWords = true;
        final dur = (l.end > l.start ? l.end - l.start : 2000).clamp(100, 60000);
        yrcBuf.write('[${l.start},$dur]');
        for (final w in l.words) {
          final wDur = (w.end > w.start ? w.end - w.start : 200).clamp(1, 30000);
          yrcBuf.write('(${w.start},$wDur,0)${w.text}');
        }
        yrcBuf.writeln();
      }
    }

    if (lrcBuf.isEmpty && yrcBuf.isEmpty) return null;
    return {
      'type': 'netease',
      if (lrcBuf.isNotEmpty) 'lrc': {'lyric': lrcBuf.toString()},
      if (hasWords) 'yrc': {'lyric': yrcBuf.toString()},
      if (hasTrans) 'tlyric': {'lyric': transBuf.toString()},
    };
  }
}
