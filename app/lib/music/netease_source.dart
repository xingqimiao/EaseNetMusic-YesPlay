import 'dart:async';

import 'models.dart' as m;
import 'ncm_bridge.dart';
import 'source.dart';

typedef NetEaseSignInPromptFn = void Function(String qrUrl, String text);

/// Built-in NetEase Cloud Music source backed by YetEaseMusic's Rust `ncm_ffi.dll`.
class NetEaseSource extends Source {
  NetEaseSource({required this.onSignInPrompt});

  final NetEaseSignInPromptFn onSignInPrompt;

  static const sourceId = 'netease';
  static const sourceName = '网易云音乐';

  String? _cachedUid;
  Set<String> _likedIds = const {};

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
    Op.browse,
    Op.search,
    Op.suggest,
    Op.hotSearches,
    Op.recent,
    Op.liked,
    Op.isLiked,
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
    Op.addToPlaylist,
    Op.removeFromPlaylist,
    Op.lyrics,
    Op.similar,
    Op.comments,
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
    final clean = u.split('?').first;
    return m.ImageSet(
      small: '$clean?param=256y256',
      medium: '$clean?param=512y512',
      large: '$clean?param=1024y1024',
    );
  }

  static String _str(Object? v) => v == null ? '' : '$v';
  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse('$v') ?? 0;

  static m.Track _parseTrack(Map<String, dynamic> j) {
    final al = (j['al'] as Map?)?.cast<String, dynamic>() ?? const {};
    final arList = (j['ar'] as List?) ?? const [];
    final cover = _https(_str(al['picUrl']));
    final id = _str(j['id']);
    return m.Track(
      id: id,
      name: _str(j['name']),
      source: sourceId,
      artists: [
        for (final a in arList)
          if (a is Map)
            m.Artist(id: _str(a['id']), name: _str(a['name'])),
      ],
      album: m.Album(
        id: _str(al['id']),
        name: _str(al['name']),
        imageUrl: cover,
        images: _imgSet(cover),
      ),
      duration: _int(j['dt']),
      url: 'https://music.163.com/#/song?id=$id',
    );
  }

  static m.Album _parseAlbum(Map<String, dynamic> j) {
    final cover = _https(_str(j['picUrl']));
    final artistMap = (j['artist'] as Map?)?.cast<String, dynamic>();
    final publishMs = _int(j['publishTime']);
    final released = publishMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(publishMs)
              .toIso8601String()
              .split('T')
              .first
        : '';
    return m.Album(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: cover,
      images: _imgSet(cover),
      artists: artistMap == null
          ? const []
          : [
              m.Artist(
                id: _str(artistMap['id']),
                name: _str(artistMap['name']),
              ),
            ],
      released: released,
      trackCount: _int(j['size']),
    );
  }

  static m.Artist _parseArtist(Map<String, dynamic> j) {
    final cover = _https(_str(j['picUrl']));
    return m.Artist(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: cover,
      images: _imgSet(cover),
      following: j['followed'] == true,
    );
  }

  static m.Playlist _parsePlaylist(
    Map<String, dynamic> j, {
    String? myUid,
    List<m.Track> tracks = const [],
    String description = '',
  }) {
    final cover = _https(_str(j['coverImgUrl']));
    final creator = (j['creator'] as Map?)?.cast<String, dynamic>();
    final creatorId = _str(creator?['userId']);
    final creatorName = _str(creator?['nickname']);
    final subscribed = j['subscribed'] == true;
    final specialType = _int(j['specialType']);
    final mine = !subscribed && (myUid == null || myUid == creatorId || creatorId.isEmpty);
    return m.Playlist(
      id: _str(j['id']),
      name: _str(j['name']),
      imageUrl: cover,
      images: _imgSet(cover),
      description: description,
      owner: creatorName,
      subtitle: _str(j['updateFrequency']),
      trackCount: _int(j['trackCount']),
      plays: _int(j['playCount']),
      mine: mine,
      saved: subscribed,
      fixed: specialType == 5,
      tracks: tracks,
    );
  }

  Future<String> _requireUid() async {
    if (_cachedUid != null && _cachedUid!.isNotEmpty) return _cachedUid!;
    final acc = await account();
    if (acc == null) {
      throw const SourceError(SourceErrorKind.signIn, '请先登录网易云音乐账号');
    }
    return acc.id;
  }

  @override
  Future<m.Account?> account() async {
    final res = await NcmBridge.call('account');
    if (res == null || res is! Map) {
      _cachedUid = null;
      return null;
    }
    final j = res.cast<String, dynamic>();
    final id = _str(j['user_id']);
    if (id.isEmpty || id == '0') {
      _cachedUid = null;
      return null;
    }
    _cachedUid = id;
    final avatar = _https(_str(j['avatar_url']));
    return m.Account(
      id: id,
      name: _str(j['nickname']),
      imageUrl: avatar,
      images: _imgSet(avatar),
    );
  }

  @override
  Future<m.Account?> signIn() async {
    final created = (await NcmBridge.call('qr_create')) as Map<String, dynamic>;
    final key = _str(created['key']);
    final url = _str(created['url']);
    onSignInPrompt(url, '请打开网易云音乐 App 扫码登录');

    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final st = (await NcmBridge.call('qr_check', {'key': key}))
          as Map<String, dynamic>;
      switch (_str(st['status'])) {
        case 'scanned':
          final nick = _str(st['nickname']);
          onSignInPrompt(
            url,
            nick.isEmpty ? '已扫码，请在手机上确认登录' : '已扫码（$nick），请在手机上确认',
          );
        case 'authorized':
          return await account();
        case 'expired':
          throw const SourceError(SourceErrorKind.failed, '二维码已过期，请重试');
        case 'other':
          throw SourceError(
            SourceErrorKind.failed,
            _str(st['message']).isEmpty ? '登录失败' : _str(st['message']),
          );
      }
    }
    throw const SourceError(SourceErrorKind.failed, '扫码超时，请重试');
  }

  @override
  Future<void> signOut() async {
    await NcmBridge.call('logout');
    _cachedUid = null;
    _likedIds = const {};
  }

  @override
  Future<m.Profile> profile() async {
    final acc = await account();
    if (acc == null) {
      throw const SourceError(SourceErrorKind.signIn, '请先登录网易云音乐账号');
    }
    final pls = await playlists();
    final recentList = await recent().catchError((_) => const <m.Track>[]);
    return m.Profile(
      name: acc.name,
      imageUrl: acc.imageUrl,
      images: acc.images,
      playlists: [for (final p in pls) if (p.mine) p],
      topTitle: '最近播放',
      topTracks: [
        for (final t in recentList.take(20)) (track: t, plays: 0),
      ],
    );
  }

  @override
  Future<m.Browse> home() async {
    final res = (await NcmBridge.call('home')) as Map<String, dynamic>;
    final rcmd = [
      for (final x in (res['recommendPlaylists'] as List?) ?? const [])
        if (x is Map) _parsePlaylist(x.cast()),
    ];
    final daily = [
      for (final x in (res['dailySongs'] as List?) ?? const [])
        if (x is Map) _parseTrack(x.cast()),
    ];
    final toplists = [
      for (final x in (res['toplists'] as List?) ?? const [])
        if (x is Map) _parsePlaylist(x.cast()),
    ];

    final modes = <m.Mode>[
      if (daily.isNotEmpty)
        m.Mode(
          title: '每日推荐',
          subtitle: '根据你的音乐口味生成，每天 6:00 更新',
          note: 'DAILY MIX',
          imageUrl: daily.first.album.imageUrl,
          images: daily.first.album.images,
          tracks: daily,
        ),
    ];

    return m.Browse(
      sections: [
        if (modes.isNotEmpty)
          m.Section(title: '为你推荐', style: 'modes', modes: modes),
        if (rcmd.isNotEmpty)
          m.Section(title: '推荐歌单', style: 'shelf', playlists: rcmd),
        if (daily.isNotEmpty)
          m.Section(title: '今日热门歌曲', style: 'songs', tracks: daily.take(12).toList()),
        if (toplists.isNotEmpty)
          m.Section(
            title: '排行榜',
            style: 'charts',
            playlists: toplists.take(10).toList(),
          ),
      ],
    );
  }

  @override
  Future<m.Browse> browse(String page) async {
    final cat = page.isEmpty ? '全部' : page;
    final res = (await NcmBridge.call('browse', {'cat': cat, 'offset': 0}))
        as Map<String, dynamic>;
    final pls = [
      for (final x in (res['playlists'] as List?) ?? const [])
        if (x is Map) _parsePlaylist(x.cast()),
    ];
    final toplists = [
      for (final x in (res['toplists'] as List?) ?? const [])
        if (x is Map) _parsePlaylist(x.cast()),
    ];
    final cats = (res['categories'] as List?) ?? const [];

    final tabs = <m.Choice>[
      m.Choice(title: '全部', page: '全部', selected: cat == '全部'),
      for (final c in cats)
        if (c is Map && c['hot'] == true)
          m.Choice(
            title: _str(c['name']),
            page: _str(c['name']),
            selected: cat == _str(c['name']),
          ),
    ];

    return m.Browse(
      tabs: tabs.take(12).toList(),
      sections: [
        if (pls.isNotEmpty)
          m.Section(
            title: cat == '全部' ? '精选歌单' : '$cat 歌单',
            style: 'grid',
            playlists: pls,
          ),
        if (cat == '全部' && toplists.isNotEmpty)
          m.Section(title: '官方排行榜', style: 'charts', playlists: toplists),
      ],
    );
  }

  @override
  Future<m.SearchResult> search(
    String query,
    m.SearchKind kind, {
    int offset = 0,
  }) async {
    final k = switch (kind) {
      m.SearchKind.albums => 'albums',
      m.SearchKind.artists => 'artists',
      m.SearchKind.playlists => 'playlists',
      _ => 'tracks',
    };
    final res = (await NcmBridge.call('search', {
      'query': query,
      'kind': k,
      'offset': offset,
      'limit': 30,
    })) as Map<String, dynamic>;
    return m.SearchResult(
      tracks: [
        for (final x in (res['tracks'] as List?) ?? const [])
          if (x is Map) _parseTrack(x.cast()),
      ],
      albums: [
        for (final x in (res['albums'] as List?) ?? const [])
          if (x is Map) _parseAlbum(x.cast()),
      ],
      artists: [
        for (final x in (res['artists'] as List?) ?? const [])
          if (x is Map) _parseArtist(x.cast()),
      ],
      playlists: [
        for (final x in (res['playlists'] as List?) ?? const [])
          if (x is Map) _parsePlaylist(x.cast()),
      ],
      more: res['more'] == true,
      total: _int(res['total']),
    );
  }

  @override
  Future<List<String>> suggest(String query) async {
    final res = await NcmBridge.call('suggest', {'query': query});
    if (res is! List) return const [];
    return [for (final x in res) _str(x)].where((s) => s.isNotEmpty).toList();
  }

  @override
  Future<List<m.HotSearch>> hotSearches() async {
    final res = await NcmBridge.call('hot_searches');
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map && _str(x['word']).isNotEmpty)
          m.HotSearch(_str(x['word']), _str(x['content'])),
    ];
  }

  @override
  Future<List<m.Track>> recent() async {
    final res = await NcmBridge.call('recent');
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) _parseTrack(x.cast()),
    ];
  }

  @override
  Future<m.TrackPage> liked({int offset = 0}) async {
    final uid = await _requireUid();
    final res = (await NcmBridge.call('liked', {
      'uid': uid,
      'offset': offset,
      'limit': 100,
    })) as Map<String, dynamic>;
    return m.TrackPage(
      tracks: [
        for (final x in (res['tracks'] as List?) ?? const [])
          if (x is Map) _parseTrack(x.cast()),
      ],
      more: res['more'] == true,
    );
  }

  @override
  Future<Map<String, bool>> isLiked(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final uid = _cachedUid ?? (await account())?.id;
    if (uid == null) return {for (final id in ids) id: false};
    if (_likedIds.isEmpty) {
      final raw = await NcmBridge.call('liked_ids', {'uid': uid});
      if (raw is List) {
        _likedIds = {for (final x in raw) _str(x)};
      }
    }
    return {for (final id in ids) id: _likedIds.contains(id)};
  }

  @override
  Future<void> like(String id, bool on) async {
    await NcmBridge.call('like', {'id': id, 'on': on});
    final next = Set<String>.of(_likedIds);
    on ? next.add(id) : next.remove(id);
    _likedIds = next;
  }

  @override
  Future<m.AlbumPage> album(String id) async {
    final res = (await NcmBridge.call('album', {'id': id})) as Map<String, dynamic>;
    final alMap = (res['album'] as Map?)?.cast<String, dynamic>() ?? const {};
    final saved = res['saved'] == true;
    final parsed = _parseAlbum(alMap);
    return m.AlbumPage(
      album: m.Album(
        id: parsed.id,
        name: parsed.name,
        imageUrl: parsed.imageUrl,
        images: parsed.images,
        artists: parsed.artists,
        released: parsed.released,
        trackCount: parsed.trackCount,
        saved: saved,
      ),
      tracks: [
        for (final x in (res['songs'] as List?) ?? const [])
          if (x is Map) _parseTrack(x.cast()),
      ],
    );
  }

  @override
  Future<m.ArtistPage> artist(String id) async {
    final res = (await NcmBridge.call('artist', {'id': id})) as Map<String, dynamic>;
    final arMap = (res['artist'] as Map?)?.cast<String, dynamic>() ?? const {};
    return m.ArtistPage(
      artist: _parseArtist(arMap),
      tracks: [
        for (final x in (res['hotSongs'] as List?) ?? const [])
          if (x is Map) _parseTrack(x.cast()),
      ],
      albums: [
        for (final x in (res['albums'] as List?) ?? const [])
          if (x is Map) _parseAlbum(x.cast()),
      ],
    );
  }

  @override
  Future<void> saveAlbum(String id, bool on) async {
    await NcmBridge.call('save_album', {'id': id, 'on': on});
  }

  @override
  Future<void> followArtist(String id, bool on) async {
    await NcmBridge.call('follow_artist', {'id': id, 'on': on});
  }

  @override
  Future<List<m.Album>> savedAlbums({int offset = 0}) async {
    final res = await NcmBridge.call('saved_albums', {
      'offset': offset,
      'limit': 50,
    });
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) _parseAlbum(x.cast()),
    ];
  }

  @override
  Future<List<m.Playlist>> playlists() async {
    final uid = await _requireUid();
    final res = await NcmBridge.call('playlists', {'uid': uid});
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) _parsePlaylist(x.cast(), myUid: uid),
    ];
  }

  @override
  Future<m.Playlist> playlist(String id) async {
    final res = (await NcmBridge.call('playlist', {'id': id})) as Map<String, dynamic>;
    final summary = (res['summary'] as Map?)?.cast<String, dynamic>() ?? const {};
    final tracks = [
      for (final x in (res['tracks'] as List?) ?? const [])
        if (x is Map) _parseTrack(x.cast()),
    ];
    return _parsePlaylist(
      summary,
      myUid: _cachedUid,
      tracks: tracks,
      description: _str(res['description']),
    );
  }

  @override
  Future<void> savePlaylist(String id, bool on) async {
    await NcmBridge.call('save_playlist', {'id': id, 'on': on});
  }

  @override
  Future<m.Playlist> createPlaylist(String name) async {
    final res = (await NcmBridge.call('create_playlist', {'name': name}))
        as Map<String, dynamic>;
    return _parsePlaylist(res, myUid: _cachedUid);
  }

  @override
  Future<void> addToPlaylist(String id, List<String> trackIds) async {
    await NcmBridge.call('playlist_tracks', {
      'playlistId': id,
      'songIds': trackIds,
      'add': true,
    });
  }

  @override
  Future<void> removeFromPlaylist(String id, List<String> trackIds) async {
    await NcmBridge.call('playlist_tracks', {
      'playlistId': id,
      'songIds': trackIds,
      'add': false,
    });
  }

  @override
  Future<m.Lyrics> lyrics(String id) async {
    final res = await NcmBridge.call('lyrics', {'id': id});
    if (res is! List) return const m.Lyrics();
    final parsed = <m.LyricLine>[];
    for (var i = 0; i < res.length; i++) {
      final raw = res[i];
      if (raw is! Map) continue;
      final j = raw.cast<String, dynamic>();
      final start = _int(j['time_ms']);
      final dur = _int(j['duration_ms']);
      final nextStart = i + 1 < res.length && res[i + 1] is Map
          ? _int((res[i + 1] as Map)['time_ms'])
          : 0;
      final end = dur > 0 ? start + dur : nextStart;
      final wordsRaw = (j['words'] as List?) ?? const [];
      final words = <m.LyricWord>[
        for (final w in wordsRaw)
          if (w is Map)
            m.LyricWord(
              start: _int(w['start_ms']),
              end: _int(w['start_ms']) + _int(w['duration_ms']),
              text: _str(w['text']),
            ),
      ];
      parsed.add(
        m.LyricLine(
          start: start,
          end: end,
          text: _str(j['text']),
          translation: _str(j['translation']),
          words: words,
        ),
      );
    }
    return m.Lyrics(lines: parsed);
  }

  @override
  Future<List<m.Track>> similar(String id) async {
    final res = await NcmBridge.call('similar', {'id': id});
    if (res is! List) return const [];
    return [
      for (final x in res)
        if (x is Map) _parseTrack(x.cast()),
    ];
  }

  @override
  Future<m.CommentPage> comments(
    String id, {
    String sort = 'hot',
    int offset = 0,
  }) async {
    final res = (await NcmBridge.call('comments', {
      'id': id,
      'offset': offset,
      'beforeMs': 0,
    })) as Map<String, dynamic>;
    final raw = sort == 'hot'
        ? (res['hot'] as List?) ?? const []
        : (res['latest'] as List?) ?? const [];
    return m.CommentPage(
      comments: [
        for (final x in raw)
          if (x is Map) _parseComment(x.cast()),
      ],
      total: _int(res['total']),
      more: sort == 'new' && res['more'] == true,
    );
  }

  static m.Comment _parseComment(Map<String, dynamic> j) {
    final u = (j['user'] as Map?)?.cast<String, dynamic>() ?? const {};
    return m.Comment(
      id: _str(j['commentId']),
      text: _str(j['content']),
      userId: _str(u['userId']),
      userName: _str(u['nickname']),
      userImageUrl: _https(_str(u['avatarUrl'])),
      time: _int(j['time']),
      likes: _int(j['likedCount']),
    );
  }

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async {
    final res = (await NcmBridge.call('stream', {
      'id': id,
      'quality': quality,
    })) as Map<String, dynamic>;
    return m.AudioStream(
      url: _str(res['url']),
      type: _str(res['format']).isEmpty ? 'mp3' : _str(res['format']),
      quality: _str(res['level']),
      bitRate: _int(res['br']),
      freeTrial: res['freeTrial'] == true,
    );
  }
}
