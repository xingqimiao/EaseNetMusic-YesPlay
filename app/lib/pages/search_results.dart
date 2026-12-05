import 'package:flutter/widgets.dart';

import '../data.dart';
import '../l10n/l10n.dart';
import '../menus.dart';
import '../music/models.dart' as m;
import '../music/netease_source.dart';
import '../music/soda_source.dart';
import '../music/source.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';
import 'library.dart' show HeartSmall;
import 'links.dart';
import 'remote.dart' show errorText;

/// Active search tab kept across pages; null means "All".
m.SearchKind? _selectedKind;

@visibleForTesting
void resetSearchTab() => _selectedKind = null;

/// A source's search results, laid out per the final "搜索（v8）":
/// All plus each category the source supports (Songs / Albums / Artists / Playlists);
/// "All" has songs and albums on the left, artists and playlists on the right.
class SearchResults extends StatefulWidget {
  const SearchResults({
    super.key,
    required this.source,
    required this.query,
    required this.onHit,
  });
  final String source, query;

  /// Something was opened from the results.
  final void Function(SearchHit) onHit;

  @override
  State<SearchResults> createState() => _SearchResultsState();
}

class _SearchResultsState extends State<SearchResults> {
  static const _allKinds = [
    m.SearchKind.tracks,
    m.SearchKind.albums,
    m.SearchKind.artists,
    m.SearchKind.playlists,
  ];

  final _res = <m.SearchKind, m.SearchResult>{};
  final _busy = <m.SearchKind>{};
  final _unsupported = <m.SearchKind>{};
  Object? _error;
  bool _done = false;
  int _gen = 0;
  final _follow = <String, bool>{};
  final _itemSource = Expando<String>('searchItemSource');
  late m.SearchKind? _tab;

  Source? get _src => context.appRead.sources[widget.source];
  String _sourceOf(Object item) => _itemSource[item] ?? widget.source;

  List<Source> _searchSources() {
    final app = context.appRead;
    if (widget.source == NetEaseSource.sourceId ||
        widget.source == SodaSource.sourceId) {
      final other = widget.source == NetEaseSource.sourceId
          ? SodaSource.sourceId
          : NetEaseSource.sourceId;
      return [
        ?app.sources[widget.source],
        ?app.sources[other],
      ];
    }
    return [?_src];
  }

  String get _tabMemoryKey =>
      scrollRestoreKey(['state', 'search', widget.source, widget.query, 'tab']);

  m.SearchKind? _storedTab() {
    final saved = context.appRead.scrollMemory.value(_tabMemoryKey);
    if (saved is! String) return _selectedKind;
    if (saved == 'all') return null;
    return m.SearchKind.values.asNameMap()[saved] ?? _selectedKind;
  }

  List<m.SearchKind> _supportedKinds([Source? s]) {
    final src = s ?? _src;
    if (src == null) return const [];
    final allowed = src.searchKinds;
    return [
      for (final k in _allKinds)
        if (allowed.contains(k) && !_unsupported.contains(k)) k,
    ];
  }

  /// Visible tab keys: "All" (`null`) followed by each supported kind when more
  /// than one category is supported, or just the single category otherwise.
  static List<m.SearchKind?> _tabsFor(List<m.SearchKind> kinds) =>
      kinds.length <= 1 ? [...kinds] : [null, ...kinds];

  m.SearchKind? _resolveTab(List<m.SearchKind?> tabs) {
    if (tabs.isEmpty) return null;
    return tabs.contains(_tab) ? _tab : tabs.first;
  }

  void _syncSelectedTab([Source? s]) {
    final tabs = _tabsFor(_supportedKinds(s));
    if (tabs.isNotEmpty && !tabs.contains(_tab)) {
      _tab = tabs.first;
    }
  }

  void _selectTab(m.SearchKind? kind) {
    _selectedKind = kind;
    context.appRead.scrollMemory.writeValue(_tabMemoryKey, kind?.name ?? 'all');
    setState(() => _tab = kind);
  }

  @override
  void initState() {
    super.initState();
    _tab = _storedTab();
    _syncSelectedTab();
    _loadAll();
  }

  @override
  void didUpdateWidget(SearchResults old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source || old.query != widget.query) {
      _tab = _storedTab();
      _syncSelectedTab();
      _loadAll();
    }
  }

  Future<void> _loadAll() async {
    final gen = ++_gen;
    _res.clear();
    _busy.clear();
    _unsupported.clear();
    _follow.clear();
    _error = null;
    _done = false;
    final s = _src;
    if (s == null) return;
    final srcs = _searchSources();
    final kinds = _supportedKinds(s);
    if (kinds.isEmpty) {
      if (mounted && gen == _gen) setState(() => _done = true);
      return;
    }
    final futures = <Future<(m.SearchKind, Source, Object)>>[
      for (final k in kinds)
        for (final src in srcs)
          if (src.searchKinds.contains(k))
            src
                .search(widget.query, k)
                .then<(m.SearchKind, Source, Object)>(
                  (r) => (k, src, r),
                  onError: (Object e) => (k, src, e),
                ),
    ];
    final rs = await Future.wait(futures);
    if (!mounted || gen != _gen) return;
    setState(() {
      _done = true;
      final byKind = <m.SearchKind, List<(Source, m.SearchResult)>>{};
      for (final (k, src, r) in rs) {
        if (r is m.SearchResult) {
          (byKind[k] ??= []).add((src, r));
        } else if (src.id == s.id) {
          if (r is SourceError && r.kind == SourceErrorKind.unsupported) {
            _unsupported.add(k);
          }
          _error ??= r;
        }
      }
      for (final entry in byKind.entries) {
        _res[entry.key] = _mergeResults(entry.key, entry.value);
      }
      // Only an error when all supported kinds fail
      if (_res.isNotEmpty) _error = null;
      _syncSelectedTab(s);
    });
    final ts = _res[m.SearchKind.tracks]?.tracks ?? const [];
    if (ts.isNotEmpty) context.appRead.checkLiked(_tracks(ts));
  }

  m.SearchResult _mergeResults(
    m.SearchKind k,
    List<(Source, m.SearchResult)> list,
  ) {
    if (list.length == 1) {
      final (src, r) = list.first;
      for (final a in r.albums) {
        _itemSource[a] = src.id;
      }
      for (final a in r.artists) {
        _itemSource[a] = src.id;
      }
      for (final p in r.playlists) {
        _itemSource[p] = src.id;
      }
      return r;
    }
    List<T> interleave<T>(List<List<T>> groups) {
      final out = <T>[];
      var i = 0;
      while (true) {
        var added = false;
        for (final g in groups) {
          if (i < g.length) {
            out.add(g[i]);
            added = true;
          }
        }
        if (!added) break;
        i++;
      }
      return out;
    }

    for (final (src, r) in list) {
      for (final a in r.albums) {
        _itemSource[a] = src.id;
      }
      for (final a in r.artists) {
        _itemSource[a] = src.id;
      }
      for (final p in r.playlists) {
        _itemSource[p] = src.id;
      }
    }
    final tracks = interleave([
      for (final (src, r) in list)
        [for (final t in r.tracks) t.source.isEmpty ? t.withSource(src.id) : t],
    ]);
    final albums = interleave([for (final (_, r) in list) r.albums]);
    final artists = interleave([for (final (_, r) in list) r.artists]);
    final playlists = interleave([for (final (_, r) in list) r.playlists]);
    final primary = list.first.$2;
    return m.SearchResult(
      tracks: tracks,
      albums: albums,
      artists: artists,
      playlists: playlists,
      more: primary.more,
      total: list.fold<int>(0, (sum, e) => sum + (e.$2.total > 0 ? e.$2.total : _len(e.$2, k))),
    );
  }

  Future<void> _more(m.SearchKind k) async {
    final s = _src, prev = _res[k];
    if (s == null ||
        prev == null ||
        _busy.contains(k) ||
        !_supportedKinds(s).contains(k)) {
      return;
    }
    final gen = _gen;
    setState(() => _busy.add(k));
    try {
      final r = await s.search(widget.query, k, offset: _len(prev, k));
      if (!mounted || gen != _gen) return;
      setState(() {
        _res[k] = m.SearchResult(
          tracks: [...prev.tracks, ...r.tracks],
          albums: [...prev.albums, ...r.albums],
          artists: [...prev.artists, ...r.artists],
          playlists: [...prev.playlists, ...r.playlists],
          more: r.more,
          total: prev.total,
        );
      });
    } catch (e) {
      showToast(errorText(e));
    } finally {
      if (mounted && gen == _gen) setState(() => _busy.remove(k));
    }
  }

  static int _len(m.SearchResult r, m.SearchKind k) => switch (k) {
    m.SearchKind.tracks => r.tracks.length,
    m.SearchKind.albums => r.albums.length,
    m.SearchKind.artists => r.artists.length,
    m.SearchKind.playlists => r.playlists.length,
    m.SearchKind.shows => 0,
  };

  int _count(m.SearchKind k) {
    final r = _res[k];
    if (r == null) return 0;
    return r.total > 0 ? r.total : _len(r, k);
  }

  List<Track> _tracks(List<m.Track> ts) => [
    for (final t in ts)
      Track.of(t.source.isEmpty ? t.withSource(widget.source) : t),
  ];

  (String, String?) _tabItem(AppLocalizations l, m.SearchKind? k) =>
      switch (k) {
        null => (l.actionAll, null),
        m.SearchKind.tracks => (l.tabSongs, '${_count(m.SearchKind.tracks)}'),
        m.SearchKind.albums => (l.tabAlbums, '${_count(m.SearchKind.albums)}'),
        m.SearchKind.artists => (
          l.tabArtistSearch,
          '${_count(m.SearchKind.artists)}',
        ),
        m.SearchKind.playlists => (
          l.tabPlaylists,
          '${_count(m.SearchKind.playlists)}',
        ),
        m.SearchKind.shows => ('', null),
      };

  @override
  Widget build(BuildContext context) {
    // Loading: a spinner in the middle of the screen (same position as "Nothing found")
    if (!_done) {
      return const Align(alignment: Alignment(0, -0.25), child: Spinner());
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 40, 40, 0),
        child: tx(errorText(_error!), 15, w: w600, c: P.faint),
      );
    }
    final l = context.l10n;
    final kinds = _supportedKinds();
    final total = kinds.fold(0, (n, k) => n + _count(k));
    if (total == 0) {
      return Align(
        alignment: const Alignment(0, -0.25),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: tx(
            l.searchNoResults(widget.query),
            24,
            w: w700,
            f: F.semi,
            lines: 2,
            align: TextAlign.center,
          ),
        ),
      );
    }
    final tabs = _tabsFor(kinds);
    final active = _resolveTab(tabs);
    final selected = tabs.indexOf(active);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: LineTabs(
            items: [for (final k in tabs) _tabItem(l, k)],
            selected: selected,
            onChanged: (i) => _selectTab(tabs[i]),
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            transitionBuilder: fadeOnly,
            duration: const Duration(milliseconds: 220),
            child: _tabBody(active),
          ),
        ),
      ],
    );
  }

  Widget _tabBody(m.SearchKind? active) {
    if (active != null) {
      final result = _res[active];
      if (result != null && _count(active) == 0 && !result.more) {
        final l = context.l10n;
        final title = switch (active) {
          m.SearchKind.tracks => l.searchNoSongs,
          m.SearchKind.albums => l.searchNoAlbums,
          m.SearchKind.artists => l.searchNoArtists,
          m.SearchKind.playlists => l.searchNoPlaylists,
          m.SearchKind.shows => l.searchNoResults(widget.query),
        };
        return Align(
          key: ValueKey(active),
          alignment: const Alignment(0, -0.3),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 64),
            child: EmptyMessage(title: title),
          ),
        );
      }
    }
    final restorationKey = scrollRestoreKey([
      'search',
      widget.source,
      widget.query,
      active?.name ?? 'all',
      'vertical',
    ]);
    return ScrollEdgeFade(
      key: ValueKey(active),
      fadeStart: false,
      child: active == null || active == m.SearchKind.shows
          ? RestoredSingleChildScrollView(
              key: ValueKey(restorationKey),
              store: context.appRead.scrollMemory,
              restorationKey: restorationKey,
              padding: const EdgeInsets.fromLTRB(32, 24, 32, 200),
              child: _body(),
            )
          : _lazyCategory(active, restorationKey),
    );
  }

  Widget _moreButton(m.SearchKind k) {
    final l = context.l10n;
    return _res[k]?.more ?? false
        ? Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Btn(
              label: _busy.contains(k) ? l.stateLoadingShort : l.actionLoadMore,
              size: BtnSize.m,
              kind: BtnKind.secondary,
              enabled: !_busy.contains(k),
              onTap: () => _more(k),
            ),
          )
        : const SizedBox.shrink();
  }

  Widget _lazyCategory(m.SearchKind active, String restorationKey) {
    final r = _res;
    switch (active) {
      case m.SearchKind.tracks:
        final songs = _tracks(r[active]?.tracks ?? const []);
        final queueName = context.l10n.searchQueueName(widget.query);
        return _lazyList(
          restorationKey: restorationKey,
          padding: const EdgeInsets.fromLTRB(32, 24, 32, 200),
          itemCount: songs.length + 1,
          itemBuilder: (_, i) {
            if (i == songs.length) return _gutterInset(_moreButton(active));
            final t = songs[i];
            return FadeIn(
              delay: i * 25,
              child: _SongRow(
                track: t,
                list: songs,
                name: queueName,
                onPlay: () => widget.onHit(SearchHit.ofTrack(t.ref!)),
              ),
            );
          },
        );
      case m.SearchKind.albums:
        final albums = r[active]?.albums ?? const <m.Album>[];
        return LayoutBuilder(
          builder: (_, c) {
            final contentWidth = c.maxWidth > 80 ? c.maxWidth - 80 : 0.0;
            var columns = ((contentWidth + 16) / (124 + 16)).floor();
            if (columns < 1) columns = 1;
            final rows = (albums.length + columns - 1) ~/ columns;
            return _lazyList(
              restorationKey: restorationKey,
              itemCount: rows + 1,
              itemBuilder: (_, row) {
                if (row == rows) return _moreButton(active);
                final start = row * columns;
                final end = start + columns > albums.length
                    ? albums.length
                    : start + columns;
                return Padding(
                  padding: EdgeInsets.only(bottom: row == rows - 1 ? 0 : 20),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = start; i < end; i++) ...[
                        if (i > start) const SizedBox(width: 16),
                        _albumCard(albums[i], i),
                      ],
                    ],
                  ),
                );
              },
            );
          },
        );
      case m.SearchKind.artists:
        final artists = r[active]?.artists ?? const <m.Artist>[];
        return _lazyList(
          restorationKey: restorationKey,
          itemCount: artists.length + 1,
          itemBuilder: (_, i) => _narrowCategoryItem(
            i == artists.length ? _moreButton(active) : _artistRow(artists[i]),
          ),
        );
      case m.SearchKind.playlists:
        final lists = r[active]?.playlists ?? const <m.Playlist>[];
        return _lazyList(
          restorationKey: restorationKey,
          padding: const EdgeInsets.fromLTRB(32, 24, 32, 200),
          itemCount: lists.length + 1,
          itemBuilder: (_, i) {
            if (i == lists.length) {
              return _narrowCategoryItem(
                _gutterInset(_moreButton(active)),
                width: 616,
              );
            }
            return _narrowCategoryItem(_playlistRow(lists[i]), width: 616);
          },
        );
      case m.SearchKind.shows:
        return const SizedBox.shrink();
    }
  }

  Widget _lazyList({
    required String restorationKey,
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(40, 24, 40, 200),
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) => _RestoredLazyList(
    key: ValueKey(restorationKey),
    store: context.appRead.scrollMemory,
    restorationKey: restorationKey,
    padding: padding,
    itemCount: itemCount,
    itemBuilder: itemBuilder,
  );

  Widget _narrowCategoryItem(Widget child, {double width = 600}) => Align(
    alignment: Alignment.topLeft,
    child: SizedBox(width: width, child: child),
  );

  // Align non-row headings and sections with the inner 8px padding of hoverable rows.
  Widget _gutterInset(Widget child) =>
      Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: child);

  Widget _body() {
    final l = context.l10n;
    final r = _res;
    final songs = _tracks(r[m.SearchKind.tracks]?.tracks ?? const []);
    final albumResult = r[m.SearchKind.albums];
    final albums = albumResult?.albums ?? const <m.Album>[];
    final artists = r[m.SearchKind.artists]?.artists ?? const <m.Artist>[];
    final lists = r[m.SearchKind.playlists]?.playlists ?? const <m.Playlist>[];
    final nSongs = _count(m.SearchKind.tracks),
        nAlbums = _count(m.SearchKind.albums);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (songs.isNotEmpty) ...[
                _gutterInset(_header(l.tabSongs)),
                const SizedBox(height: 8),
                _songs(songs, 5),
                if (nSongs > 5)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                    child: _seeAll(
                      l.searchViewAllSongs(nSongs),
                      () => _selectTab(m.SearchKind.tracks),
                    ),
                  ),
                const SizedBox(height: 28),
              ],
              if (albums.isNotEmpty) ...[
                _gutterInset(_header(l.tabAlbums)),
                const SizedBox(height: 10),
                _gutterInset(
                  LayoutBuilder(
                    builder: (_, c) {
                      final previewLimit = ((c.maxWidth + 16) / (124 + 16))
                          .floor()
                          .clamp(1, 8);
                      final visibleCount = albums.length.clamp(0, previewLimit);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _albums(albums, visibleCount),
                          if (nAlbums > visibleCount ||
                              albumResult?.more == true)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: _seeAll(
                                l.searchViewAllAlbums(nAlbums),
                                () => _selectTab(m.SearchKind.albums),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
        if (artists.isNotEmpty || lists.isNotEmpty) ...[
          const SizedBox(width: 16),
          SizedBox(
            width: 444,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (artists.isNotEmpty) ...[
                  _gutterInset(
                    _header(
                      l.tabArtistSearch,
                      right: _seeAll(
                        l.searchAllCount(_count(m.SearchKind.artists)),
                        () => _selectTab(m.SearchKind.artists),
                        chevron: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _gutterInset(_artists(artists, 2)),
                  const SizedBox(height: 14),
                ],
                if (lists.isNotEmpty) ...[
                  _gutterInset(
                    _header(
                      l.tabPlaylists,
                      right: _seeAll(
                        l.searchAllCount(_count(m.SearchKind.playlists)),
                        () => _selectTab(m.SearchKind.playlists),
                        chevron: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _playlists(lists, 4),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _header(String title, {Widget? right}) => SizedBox(
    height: 32,
    child: Row(
      children: [
        tx(title, 18, w: w700, f: F.semi),
        const Spacer(),
        ?right,
      ],
    ),
  );

  Widget _seeAll(String label, VoidCallback onTap, {bool chevron = false}) =>
      Tap(
        onTap: onTap,
        builder: (_, h, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            tx(label, 13, w: w700, f: F.semi, c: h ? P.ink : P.muted),
            if (chevron) ...[
              const SizedBox(width: 4),
              Ico('chevron-right', size: 12, color: h ? P.ink : P.muted),
            ],
          ],
        ),
      );

  // ── Songs ──

  Widget _songs(List<Track> songs, int limit) {
    final shown = songs.take(limit).toList();
    return Column(
      children: [for (final (i, t) in shown.indexed) _songEntry(t, songs, i)],
    );
  }

  Widget _songEntry(Track t, List<Track> songs, int i) => FadeIn(
    delay: i * 25,
    child: _SongRow(
      track: t,
      list: songs,
      name: context.l10n.searchQueueName(widget.query),
      onPlay: () => widget.onHit(SearchHit.ofTrack(t.ref!)),
    ),
  );

  // ── Albums ──

  Widget _albums(List<m.Album> list, int limit) => Wrap(
    spacing: 16,
    runSpacing: 20,
    children: [for (final (i, a) in list.take(limit).indexed) _albumCard(a, i)],
  );

  Widget _albumCard(m.Album a, int i) {
    final app = context.appRead;
    final srcId = _sourceOf(a);
    return FadeIn(
      delay: i * 30,
      child: Tap(
        onTap: () {
          widget.onHit(
            SearchHit(
              kind: 'album',
              source: srcId,
              id: a.id,
              title: a.name,
              sub: a.artists.map((x) => x.name).join(', '),
              cover: a.imageUrl,
            ),
          );
          app.go(AppState.remoteRoute('album', srcId, a.id));
        },
        onMenu: (pos) =>
            showMenu(context, pos, remoteAlbumMenu(context, srcId, a)),
        builder: (_, h, _) => SizedBox(
          width: 124,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRSuperellipse(
                borderRadius: BorderRadius.circular(12),
                child: AnimatedScale(
                  scale: h ? 1.06 : 1,
                  duration: const Duration(milliseconds: 400),
                  curve: smooth,
                  child: Cover(a.imageUrl, w: 124, h: 124, r: 0),
                ),
              ),
              const SizedBox(height: 8),
              tx(a.name, 13, w: w700, f: F.semi),
              if (a.year != null) ...[
                const SizedBox(height: 2),
                tx('${a.year}', 12, w: w600, c: P.faint, tnum: true),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── Artists ──

  Future<void> _toggleFollow(Source s, m.Artist a) async {
    final on = _follow[a.id] ?? a.following;
    setState(() => _follow[a.id] = !on);
    try {
      await s.followArtist(a.id, !on);
    } catch (e) {
      if (mounted) setState(() => _follow[a.id] = on);
      showToast(errorText(e));
    }
  }

  Widget _artists(List<m.Artist> list, int limit) =>
      Column(children: [for (final a in list.take(limit)) _artistRow(a)]);

  Widget _artistRow(m.Artist a) {
    final app = context.app;
    final srcId = _sourceOf(a);
    final s = app.sources[srcId] ?? _src;
    final canFollow = s != null && s.can(Op.followArtist);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Tap(
        onTap: () {
          widget.onHit(
            SearchHit(
              kind: 'artist',
              source: srcId,
              id: a.id,
              title: a.name,
              cover: a.imageUrl,
            ),
          );
          app.go(AppState.remoteRoute('artist', srcId, a.id));
        },
        onMenu: (pos) => showMenu(
          context,
          pos,
          remoteArtistMenu(
            context,
            srcId,
            id: a.id,
            name: a.name,
            cover: a.imageUrl,
            following: _follow[a.id] ?? a.following,
            onToggleFollow: canFollow ? () => _toggleFollow(s, a) : null,
          ),
        ),
        builder: (_, h, p) => Row(
          children: [
            PressScale(
              pressed: p,
              hover: h,
              up: 1.06,
              child: Cover(a.imageUrl, w: 48, h: 48, r: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: tx(a.name, 15, w: w700, f: F.semi),
            ),
            if (canFollow)
              Builder(
                builder: (_) {
                  final on = _follow[a.id] ?? a.following;
                  return Btn(
                    label: on
                        ? context.l10n.actionFollowing
                        : context.l10n.actionFollow,
                    icon: on ? 'check' : null,
                    size: BtnSize.s,
                    kind: BtnKind.secondary,
                    onTap: () => _toggleFollow(s, a),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  // ── Playlists ──

  Widget _playlists(List<m.Playlist> list, int limit) =>
      Column(children: [for (final p in list.take(limit)) _playlistRow(p)]);

  Widget _playlistRow(m.Playlist p) {
    final app = context.appRead;
    final srcId = _sourceOf(p);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tap(
        onTap: () {
          widget.onHit(
            SearchHit(
              kind: 'playlist',
              source: srcId,
              id: p.id,
              title: p.name,
              sub: p.owner,
              cover: p.imageUrl,
            ),
          );
          app.go(AppState.remoteRoute('playlist', srcId, p.id));
        },
        onMenu: (pos) => showMenu(
          context,
          pos,
          remotePlaylistMenu(context, srcId, p, meta: _meta(p)),
        ),
        builder: (_, h, _) => AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: squircle(
            12,
            color: h ? P.surface : P.surface.withValues(alpha: 0),
          ),
          child: Row(
            children: [
              Cover(p.imageUrl, w: 44, h: 44, r: 8),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    tx(p.name, 15, w: w700, f: F.semi),
                    if (_meta(p).isNotEmpty) ...[
                      const SizedBox(height: 4),
                      tx(_meta(p), 13, w: w500, c: P.muted),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _meta(m.Playlist p) => p.owner.isNotEmpty
      ? p.owner
      : (p.trackCount > 0 ? L.countTracks(p.trackCount) : '');
}

class _RestoredLazyList extends StatefulWidget {
  const _RestoredLazyList({
    super.key,
    required this.store,
    required this.restorationKey,
    required this.padding,
    required this.itemCount,
    required this.itemBuilder,
  });

  final ScrollRestorationStore store;
  final String restorationKey;
  final EdgeInsetsGeometry padding;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_RestoredLazyList> createState() => _RestoredLazyListState();
}

class _RestoredLazyListState extends State<_RestoredLazyList> {
  late final RestoredScrollController _controller;

  @override
  void initState() {
    super.initState();
    _controller = RestoredScrollController(
      store: widget.store,
      restorationKey: widget.restorationKey,
    );
  }

  @override
  void didUpdateWidget(_RestoredLazyList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.retune(widget.restorationKey);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _controller,
    padding: widget.padding,
    itemCount: widget.itemCount,
    itemBuilder: widget.itemBuilder,
  );
}

/// A song row: cover (play on hover), title and artist, album, year, heart, duration.
class _SongRow extends StatelessWidget {
  const _SongRow({
    required this.track,
    required this.list,
    required this.name,
    required this.onPlay,
  });
  final Track track;
  final List<Track> list;
  final String name;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final t = track;
    final off = t.ref?.unavailable ?? false;
    final current = app.track.key == t.key;
    final liked = app.liked.contains(t.key);
    final year = t.ref?.album.year;
    void play() {
      if (off) return;
      if (current) return app.togglePlay();
      final ok = list.where((x) => !(x.ref?.unavailable ?? false)).toList();
      app.playList(ok, start: ok.indexOf(t), name: name);
      onPlay();
    }

    return Tap(
      onDoubleTap: play,
      onMenu: (p) => showMenu(context, p, trackMenu(context, t)),
      builder: (_, h, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: squircle(
          14,
          color: h || current ? P.surface : P.surface.withValues(alpha: 0),
        ),
        child: Opacity(
          opacity: off ? 0.4 : 1,
          child: Row(
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: Stack(
                  children: [
                    Cover(t.cover, w: 40, h: 40, r: 8),
                    if (h && !off)
                      Tap(
                        tip: current && app.playing
                            ? context.l10n.actionPause
                            : context.l10n.actionPlay,
                        onTap: play,
                        builder: (_, _, _) => Container(
                          alignment: Alignment.center,
                          decoration: squircle(8, color: ba(0.5)),
                          child: Ico(
                            current && app.playing ? 'pause' : 'play',
                            size: 16,
                            color: white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 5,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: tx(
                            t.title,
                            15,
                            w: w700,
                            f: F.semi,
                            c: current ? accent : P.ink,
                          ),
                        ),
                        if (t.ref?.source == NetEaseSource.sourceId ||
                            t.ref?.source == SodaSource.sourceId) ...[
                          const SizedBox(width: 6),
                          _SourceTag(t.ref!.source),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    LinkText(
                      joinLinks([artistLinks(app, t)]),
                      style: ts(13, w: w500, c: P.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: LinkText(
                  albumLinks(app, t),
                  style: ts(13, w: w500, c: P.muted),
                ),
              ),
              SizedBox(
                width: 80,
                child: tx(
                  year == null ? '' : '$year',
                  13,
                  w: w500,
                  c: P.faint,
                  tnum: true,
                ),
              ),
              if ((h && !off) || liked) ...[
                HeartSmall(liked: liked, onTap: () => app.toggleLike(t)),
                const SizedBox(width: 8),
              ],
              SizedBox(
                width: 40,
                child: tx(
                  t.dur,
                  13,
                  w: w500,
                  c: P.faint,
                  tnum: true,
                  align: TextAlign.right,
                ),
              ),
              const SizedBox(width: 2),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceTag extends StatelessWidget {
  const _SourceTag(this.sourceId);
  final String sourceId;

  @override
  Widget build(BuildContext context) {
    final isSoda = sourceId == SodaSource.sourceId;
    final color = isSoda ? const Color(0xFF00C896) : const Color(0xFFEC4141);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: squircle(5, color: color.withValues(alpha: 0.14)),
      child: tx(isSoda ? '汽水' : '网易', 10, w: w700, c: color),
    );
  }
}
