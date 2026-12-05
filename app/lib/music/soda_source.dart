import 'dart:async';

import 'lrc.dart';
import 'models.dart' as m;
import 'ncm_bridge.dart';
import 'source.dart';

typedef SodaSignInPromptFn = void Function(String qrUrl, String text);

/// Built-in Soda Music (汽水音乐) source backed by `libresoda` inside `ncm_ffi.dll`.
class SodaSource extends Source {
  SodaSource({required this.onSignInPrompt});

  final SodaSignInPromptFn onSignInPrompt;

  static const sourceId = 'soda';
  static const sourceName = '汽水音乐';

  @override
  m.SourceInfo get info => const m.SourceInfo(
    id: sourceId,
    name: sourceName,
    version: '1.0.0',
    searchKinds: [
      m.SearchKind.tracks,
      m.SearchKind.albums,
      m.SearchKind.artists,
      m.SearchKind.playlists,
    ],
  );

  @override
  Set<String> get ops => const {
    Op.signIn,
    Op.signOut,
    Op.account,
    Op.profile,
    Op.home,
    Op.search,
    Op.suggest,
    Op.hotSearches,
    Op.recent,
    Op.played,
    Op.like,
    Op.album,
    Op.artist,
    Op.saveAlbum,
    Op.followArtist,
    Op.savedAlbums,
    Op.playlists,
    Op.playlist,
    Op.savePlaylist,
    Op.createPlaylist,
    Op.renamePlaylist,
    Op.deletePlaylist,
    Op.addToPlaylist,
    Op.removeFromPlaylist,
    Op.lyrics,
    Op.stream,
  };

  static String _https(String? url) {
    if (url == null || url.isEmpty) return '';
    return url.startsWith('http://')
        ? 'https://${url.substring(7)}'
        : url;
  }

  static m.ImageSet _imgSet(String raw) {
    final u = _https(raw);
    if (u.isEmpty) return m.ImageSet.empty;
    return m.ImageSet(small: u, medium: u, large: u);
  }

  static String _str(Object? v) => v == null ? '' : '$v';
  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse('$v') ?? 0;

  static m.Track _parseSong(Map<String, dynamic> j) {
    final extra = (j['extra'] as Map?)?.cast<String, dynamic>() ?? const {};
    final id = _str(j['id']);
    final cover = _https(_str(j['cover']));
    final artistName = _str(j['artist']);
    final artistId = _str(extra['artist_id']);
    final albumId = _str(j['album_id']);
    final albumName = _str(j['album']);
    final durSec = _int(j['duration']);
    return m.Track(
      id: id,
      name: _str(j['name']),
      source: sourceId,
      artists: artistName.isEmpty
          ? const []
          : [
              for (final part in artistName.split(' / '))
                if (part.trim().isNotEmpty)
                  m.Artist(id: artistId, name: part.trim()),
            ],
      album: m.Album(
        id: albumId,
        name: albumName,
        imageUrl: cover,
        images: _imgSet(cover),
      ),
      duration: durSec > 0 ? durSec * 1000 : 0,
      url: _str(j['link']),
    );
  }

  static m.Album _parseAlbumFromPlaylist(Map<String, dynamic> j) {
    final cover = _https(_str(j['cover']));
    final creator = _str(j['creator']);
    return m.Album(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: cover,
      images: _imgSet(cover),
      artists: creator.isEmpty ? const [] : [m.Artist(id: '', name: creator)],
      trackCount: _int(j['track_count']),
    );
  }

  static m.Playlist _parsePlaylist(
    Map<String, dynamic> j, {
    List<m.Track> tracks = const [],
  }) {
    final extra = (j['extra'] as Map?)?.cast<String, dynamic>() ?? const {};
    final cover = _https(_str(j['cover']));
    final mine = extra['mine'] == 'true';
    return m.Playlist(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: cover,
      images: _imgSet(cover),
      description: _str(j['description']),
      owner: _str(j['creator']),
      trackCount: _int(j['track_count']),
      plays: _int(j['play_count']),
      mine: mine,
      saved: !mine && extra.containsKey('mine'),
      tracks: tracks,
    );
  }

  static m.Artist _parseArtist(Map<String, dynamic> j) {
    final avatar = _https(_str(j['avatar']));
    return m.Artist(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: avatar,
      images: _imgSet(avatar),
    );
  }

  @override
  Future<m.Account?> account() async {
    final res = await NcmBridge.call('soda_account');
    if (res == null || res is! Map) return null;
    final j = res.cast<String, dynamic>();
    final id = _str(j['id']);
    if (id.isEmpty) return null;
    final avatar = _https(_str(j['avatarUrl']));
    return m.Account(
      id: id,
      name: _str(j['name']).isEmpty ? '汽水音乐用户' : _str(j['name']),
      imageUrl: avatar,
      images: _imgSet(avatar),
    );
  }

  @override
  Future<m.Account?> signIn() async {
    final created =
        (await NcmBridge.call('soda_qr_create')) as Map<String, dynamic>;
    final key = _str(created['key']);
    final url = _str(created['url']);
    final imageUrl = _str(created['imageUrl']);
    onSignInPrompt(
      url.isNotEmpty ? url : imageUrl,
      '请打开汽水音乐 / 抖音 App 扫码登录',
    );

    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 2800));
      final st =
          (await NcmBridge.call('soda_qr_check', {'key': key}))
              as Map<String, dynamic>;
      switch (_str(st['status'])) {
        case 'scanned':
          onSignInPrompt(
            url.isNotEmpty ? url : imageUrl,
            '已扫码，请在手机上确认登录',
          );
        case 'success':
          return await account();
        case 'expired':
          throw const SourceError(SourceErrorKind.failed, '二维码已过期，请重试');
        case 'failed':
          final msg = _str(st['message']);
          throw SourceError(
            SourceErrorKind.failed,
            msg.isEmpty ? '登录失败' : msg,
          );
      }
    }
    throw const SourceError(SourceErrorKind.failed, '扫码超时，请重试');
  }

  @override
  Future<void> signOut() async {
    await NcmBridge.call('soda_logout');
  }

  @override
  Future<m.Profile> profile() async {
    final acc = await account();
    if (acc == null) {
      throw const SourceError(SourceErrorKind.signIn, '请先登录汽水音乐账号');
    }
    final pls = await playlists().catchError((_) => const <m.Playlist>[]);
    final rec = await recent().catchError((_) => const <m.Track>[]);
    return m.Profile(
      name: acc.name,
      imageUrl: acc.imageUrl,
      images: acc.images,
      playlists: [
        for (final p in pls)
          if (p.mine) p,
      ],
      topTitle: '最近播放',
      topTracks: [
        for (final t in rec.take(20)) (track: t, plays: 0),
      ],
    );
  }

  @override
  Future<m.Browse> home() async {
    final res = (await NcmBridge.call('soda_home')) as Map<String, dynamic>;
    final pls = [
      for (final x in (res['playlists'] as List?) ?? const [])
        if (x is Map) _parsePlaylist(x.cast()),
    ];
    return m.Browse(
      sections: [
        if (pls.isNotEmpty)
          m.Section(title: '汽水推荐歌单', style: 'shelf', playlists: pls),
      ],
    );
  }

  @override
  Future<m.SearchResult> search(
    String query,
    m.SearchKind kind, {
    int offset = 0,
  }) async {
    if (offset > 0) return const m.SearchResult();
    final res =
        (await NcmBridge.call('soda_search', {
              'query': query,
              'kind': kind.name,
            }))
            as Map<String, dynamic>;
    switch (kind) {
      case m.SearchKind.albums:
        return m.SearchResult(
          albums: [
            for (final x in (res['albums'] as List?) ?? const [])
              if (x is Map) _parseAlbumFromPlaylist(x.cast()),
          ],
        );
      case m.SearchKind.artists:
        return m.SearchResult(
          artists: [
            for (final x in (res['artists'] as List?) ?? const [])
              if (x is Map) _parseArtist(x.cast()),
          ],
        );
      case m.SearchKind.playlists:
        return m.SearchResult(
          playlists: [
            for (final x in (res['playlists'] as List?) ?? const [])
              if (x is Map) _parsePlaylist(x.cast()),
          ],
        );
      case m.SearchKind.shows:
        return const m.SearchResult();
      case m.SearchKind.tracks:
        return m.SearchResult(
          tracks: [
            for (final x in (res['tracks'] as List?) ?? const [])
              if (x is Map) _parseSong(x.cast()),
          ],
        );
    }
  }

  @override
  Future<List<String>> suggest(String query) async {
    final res = await NcmBridge.call('soda_suggest', {'query': query});
    if (res is List) {
      return [
        for (final x in res)
          if (x is String && x.isNotEmpty) x,
      ];
    }
    if (res is Map) {
      final list = (res['sug_list'] as List?) ??
          (res['data'] as List?) ??
          const [];
      return [
        for (final x in list)
          if (x is Map && _str(x['word']).isNotEmpty)
            _str(x['word'])
          else if (x is String && x.isNotEmpty)
            x,
      ];
    }
    return const [];
  }

  @override
  Future<List<m.HotSearch>> hotSearches() async {
    final res = await NcmBridge.call('soda_hot_searches');
    final raw = res is List
        ? res
        : res is Map
        ? (res['words'] as List?) ?? (res['data'] as List?) ?? const []
        : const [];
    return [
      for (final x in raw)
        if (x is String && x.isNotEmpty)
          m.HotSearch(x)
        else if (x is Map && _str(x['word']).isNotEmpty)
          m.HotSearch(_str(x['word'])),
    ];
  }

  @override
  Future<List<m.Track>> recent() async {
    final res = await NcmBridge.call('soda_recent');
    if (res is! Map) return const [];
    final items = (res['items'] as List?) ??
        (res['media'] as List?) ??
        (res['records'] as List?) ??
        const [];
    final out = <m.Track>[];
    for (final item in items) {
      if (item is! Map) continue;
      final track = (item['track'] as Map?) ??
          (item['entity']?['track'] as Map?) ??
          item;
      final id = _str(track['id']);
      final name = _str(track['name']);
      if (id.isEmpty || name.isEmpty) continue;
      out.add(_parsePcTrack(track.cast<String, dynamic>()));
    }
    return out;
  }

  @override
  Future<void> played(m.Track track) async {
    await NcmBridge.call('soda_played', {'id': track.id}).catchError((_) {});
  }

  @override
  Future<void> like(String id, bool on) async {
    await NcmBridge.call('soda_like', {'id': id, 'on': on});
  }

  static m.Track _parsePcTrack(Map<String, dynamic> j) {
    final id = _str(j['id']);
    final name = _str(j['name']);
    final durMs = _int(j['duration']);
    final albumMap = (j['album'] as Map?)?.cast<String, dynamic>() ?? const {};
    final urlCover = (albumMap['url_cover'] as Map?)?.cast<String, dynamic>();
    final cover = _https(
      _str((urlCover?['urls'] as List?)?.firstOrNull ?? albumMap['cover']),
    );
    final artistsRaw = (j['artists'] as List?) ?? const [];
    return m.Track(
      id: id,
      name: name,
      source: sourceId,
      artists: [
        for (final a in artistsRaw)
          if (a is Map) m.Artist(id: _str(a['id']), name: _str(a['name'])),
      ],
      album: m.Album(
        id: _str(albumMap['id']),
        name: _str(albumMap['name']),
        imageUrl: cover,
        images: _imgSet(cover),
      ),
      duration: durMs > 10000 ? durMs : durMs * 1000,
    );
  }

  @override
  Future<m.AlbumPage> album(String id) async {
    final res =
        (await NcmBridge.call('soda_album', {'id': id}))
            as Map<String, dynamic>;
    final info =
        (res['album_info'] as Map?)?.cast<String, dynamic>() ?? const {};
    final songsRaw = (res['songs'] as List?) ?? const [];
    if (songsRaw.isNotEmpty) {
      final tracks = [
        for (final x in songsRaw)
          if (x is Map) _parseSong(x.cast()),
      ];
      return m.AlbumPage(
        album: m.Album(
          id: _str(info['id']).isEmpty ? id : _str(info['id']),
          name: _str(info['name']),
          imageUrl: _https(_str(info['cover'])),
          images: _imgSet(_str(info['cover'])),
          trackCount: tracks.length,
        ),
        tracks: tracks,
      );
    }
    final urlCover = (info['url_cover'] as Map?)?.cast<String, dynamic>();
    final cover = _https(_str((urlCover?['urls'] as List?)?.firstOrNull));
    final tracksRaw = (res['tracks'] as List?) ?? const [];
    final tracks = [
      for (final x in tracksRaw)
        if (x is Map) _parsePcTrack(x.cast()),
    ];
    return m.AlbumPage(
      album: m.Album(
        id: _str(info['id']).isEmpty ? id : _str(info['id']),
        name: _str(info['name']),
        imageUrl: cover,
        images: _imgSet(cover),
        trackCount: _int(info['count_tracks']) > 0
            ? _int(info['count_tracks'])
            : tracks.length,
      ),
      tracks: tracks,
    );
  }

  @override
  Future<m.ArtistPage> artist(String id) async {
    final res =
        (await NcmBridge.call('soda_artist', {'id': id}))
            as Map<String, dynamic>;
    final detail =
        (res['detail'] as Map?)?.cast<String, dynamic>() ?? const {};
    final artistInfo =
        (detail['artist_info'] as Map?)?.cast<String, dynamic>() ?? detail;
    final avatarMap =
        (artistInfo['url_avatar'] as Map?)?.cast<String, dynamic>();
    final avatar = _https(_str((avatarMap?['urls'] as List?)?.firstOrNull));
    final tracksMap =
        (res['tracks'] as Map?)?.cast<String, dynamic>() ?? const {};
    final tracks = [
      for (final x in (tracksMap['tracks'] as List?) ?? const [])
        if (x is Map) _parsePcTrack(x.cast()),
    ];
    final albumsMap =
        (res['albums'] as Map?)?.cast<String, dynamic>() ?? const {};
    final albums = [
      for (final x in (albumsMap['albums'] as List?) ?? const [])
        if (x is Map)
          m.Album(
            id: _str(x['id']),
            name: _str(x['name']),
            trackCount: _int(x['count_tracks']),
          ),
    ];
    return m.ArtistPage(
      artist: m.Artist(
        id: _str(artistInfo['id']).isEmpty ? id : _str(artistInfo['id']),
        name: _str(artistInfo['name']),
        imageUrl: avatar,
        images: _imgSet(avatar),
      ),
      tracks: tracks,
      albums: albums,
    );
  }

  @override
  Future<void> saveAlbum(String id, bool on) async {
    await NcmBridge.call('soda_save_album', {'id': id, 'on': on});
  }

  @override
  Future<void> followArtist(String id, bool on) async {
    await NcmBridge.call('soda_follow_artist', {'id': id, 'on': on});
  }

  @override
  Future<List<m.Album>> savedAlbums({int offset = 0}) async {
    if (offset > 0) return const [];
    final res = await NcmBridge.call('soda_saved_albums');
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) m.Album(id: _str(x['id']), name: _str(x['name'])),
    ];
  }

  @override
  Future<List<m.Playlist>> playlists() async {
    final res = await NcmBridge.call('soda_playlists');
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) _parsePlaylist(x.cast()),
    ];
  }

  @override
  Future<m.Playlist> playlist(String id) async {
    final res =
        (await NcmBridge.call('soda_playlist', {'id': id}))
            as Map<String, dynamic>;
    final plMap =
        (res['playlist'] as Map?)?.cast<String, dynamic>() ?? const {};
    final tracks = [
      for (final x in (res['tracks'] as List?) ?? const [])
        if (x is Map) _parseSong(x.cast()),
    ];
    return _parsePlaylist(plMap, tracks: tracks);
  }

  @override
  Future<void> savePlaylist(String id, bool on) async {
    await NcmBridge.call('soda_save_playlist', {'id': id, 'on': on});
  }

  @override
  Future<m.Playlist> createPlaylist(String name) async {
    final res =
        (await NcmBridge.call('soda_create_playlist', {'name': name}))
            as Map<String, dynamic>;
    return m.Playlist(
      id: _str(res['id']),
      name: _str(res['name']),
      mine: true,
    );
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    await NcmBridge.call('soda_rename_playlist', {'id': id, 'name': name});
  }

  @override
  Future<void> deletePlaylist(String id) async {
    await NcmBridge.call('soda_delete_playlist', {'id': id});
  }

  @override
  Future<void> addToPlaylist(String id, List<String> trackIds) async {
    await NcmBridge.call('soda_add_to_playlist', {
      'id': id,
      'trackIds': trackIds,
    });
  }

  @override
  Future<void> removeFromPlaylist(String id, List<String> trackIds) async {
    await NcmBridge.call('soda_remove_from_playlist', {
      'id': id,
      'trackIds': trackIds,
    });
  }

  @override
  Future<m.Lyrics> lyrics(String id) async {
    final res = await NcmBridge.call('soda_lyrics', {'id': id});
    if (res is! Map) return const m.Lyrics();
    final lrc = _str(res['lrc']);
    if (lrc.isEmpty) return const m.Lyrics();
    return m.Lyrics(lrc: lrc, lines: parseLrc(lrc));
  }

  @override
  Future<m.AudioStream> stream(String id, {String quality = ''}) async {
    final res =
        (await NcmBridge.call('soda_stream', {'id': id, 'quality': quality}))
            as Map<String, dynamic>;
    return m.AudioStream(
      url: _str(res['url']),
      type: _str(res['type']).isEmpty ? 'm4a' : _str(res['type']),
      quality: _str(res['quality']),
      bitRate: _int(res['bitRate']),
      size: _int(res['size']),
      freeTrial: res['freeTrial'] == true,
    );
  }
}
