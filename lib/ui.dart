import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'library.dart';
import 'main.dart';
import 'player_page.dart';
import 'playlists.dart';
import 'thumbs.dart';

// =====================================================================
//  Helpers
// =====================================================================
const kAccent = Color(0xFF9C7CFF);

Color hueColor(String key, double light, [double shift = 0]) {
  final h = key.codeUnits.fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff);
  return HSLColor.fromAHSL(1, ((h % 360) + shift) % 360, 0.55, light).toColor();
}

// A name that tells videos apart: "Episode 2 · Series name" (episodes) or the
// normal title. The long series name alone made every episode look the same.
String shortLabel(MediaItem it) =>
    it.isEpisode ? '${it.episodeLabel} · ${it.title}' : it.displayTitle;

// Lets us open the player from outside a screen (for "Open with Kuvio").
final navigatorKey = GlobalKey<NavigatorState>();

// A file another app asked us to play: go back to the home screen, then play it.
void openExternalFile(String path) {
  final nav = navigatorKey.currentState;
  if (nav == null) return;
  nav.popUntil((r) => r.isFirst);
  nav.push(MaterialPageRoute(builder: (_) => const PlayerPage()));
  app.play([parseItem(path)], 0);
}

void openPlayer(BuildContext context) {
  Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => const PlayerPage()));
}

void startPlaying(BuildContext context, List<MediaItem> q, int i,
    {bool folderOnly = false}) {
  openPlayer(context);
  if (folderOnly) {
    app.playFromFolder(q, i);
  } else {
    app.play(q, i);
  }
}

// =====================================================================
//  App + theme
// =====================================================================
class PlayerApp extends StatelessWidget {
  const PlayerApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF7C4DFF),
      brightness: Brightness.dark,
    );
    return MaterialApp(
      navigatorKey: navigatorKey,
      title: 'Kuvio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF0B0B10),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0B0B10),
          surfaceTintColor: Colors.transparent,
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: Color(0xFF14141C),
        ),
      ),
      home: const HomeShell(),
    );
  }
}

// =====================================================================
//  Home: Library / Music / All videos
// =====================================================================
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int tab = 0;
  bool searching = false;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Library', 'Music', 'All videos', 'Playlists'];
    return Scaffold(
      appBar: AppBar(
        title: searching
            ? TextField(
                controller: search,
                autofocus: true,
                onChanged: app.setQuery,
                decoration: const InputDecoration(
                  hintText: 'Search videos, shows, folders…',
                  border: InputBorder.none,
                ),
              )
            : Text(titles[tab],
                style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: searching ? 'Close search' : 'Search',
            icon: Icon(searching ? Icons.close_rounded : Icons.search_rounded),
            onPressed: () {
              setState(() {
                searching = !searching;
                if (!searching) {
                  search.clear();
                  app.setQuery('');
                }
              });
            },
          ),
          PopupMenuButton<SortMode>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort_rounded),
            onSelected: app.setSort,
            itemBuilder: (_) => [
              CheckedPopupMenuItem<SortMode>(
                value: SortMode.auto,
                checked: app.sortMode == SortMode.auto,
                child: const Text('Auto: episode / number, then name'),
              ),
              CheckedPopupMenuItem<SortMode>(
                value: SortMode.nameAsc,
                checked: app.sortMode == SortMode.nameAsc,
                child: const Text('Name A → Z'),
              ),
              CheckedPopupMenuItem<SortMode>(
                value: SortMode.nameDesc,
                checked: app.sortMode == SortMode.nameDesc,
                child: const Text('Name Z → A'),
              ),
            ],
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'scan') {
                app.scan(fromButton: true);
              } else if (v == 'files') {
                final items = await app.pickFiles();
                if (items.isNotEmpty && mounted) {
                  startPlaying(context, items, 0);
                }
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem<String>(value: 'scan', child: Text('Rescan phone')),
              PopupMenuItem<String>(value: 'files', child: Text('Add files…')),
            ],
          ),
        ],
      ),
      body: switch (tab) {
        0 => const LibraryTab(),
        1 => const MusicTab(),
        2 => const AllTab(),
        _ => const PlaylistsTab(),
      },
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(),
          NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.video_library_outlined),
                selectedIcon: Icon(Icons.video_library),
                label: 'Library',
              ),
              NavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music),
                label: 'Music',
              ),
              NavigationDestination(
                icon: Icon(Icons.folder_outlined),
                selectedIcon: Icon(Icons.folder),
                label: 'All videos',
              ),
              NavigationDestination(
                icon: Icon(Icons.queue_music_outlined),
                selectedIcon: Icon(Icons.queue_music),
                label: 'Playlists',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class StatusBar extends StatelessWidget {
  const StatusBar({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 3,
              child: app.scanning ? const LinearProgressIndicator(minHeight: 3) : null,
            ),
            const SizedBox(height: 6),
            Text(app.status,
                style: TextStyle(fontSize: 12, color: Colors.white.withAlpha(140))),
            const ContinueCard(),
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                app.permissionDenied
                    ? Icons.lock_outline_rounded
                    : Icons.video_library_outlined,
                size: 64,
                color: kAccent,
              ),
              const SizedBox(height: 16),
              Text(
                (app.scanning || (!app.scanned && !app.permissionDenied))
                    ? 'Looking for videos on your phone…'
                    : app.permissionDenied
                        ? 'Allow access to your media to see your videos'
                        : 'Nothing found yet',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              if ((app.scanning || (!app.scanned && !app.permissionDenied)))
                const CircularProgressIndicator()
              else
                FilledButton.icon(
                  onPressed: () => app.scan(fromButton: true),
                  icon: Icon(app.permissionDenied
                      ? Icons.lock_open_rounded
                      : Icons.refresh_rounded),
                  label: Text(app.permissionDenied ? 'Allow access' : 'Scan again'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- Library tab: automatic collections (grouped by name) ----
class LibraryTab extends StatelessWidget {
  const LibraryTab({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final cols = app.videoCollections;
        final singles = app.singles;
        if (cols.isEmpty && singles.isEmpty) return const EmptyState();
        final extra = singles.isEmpty ? 0 : 1;
        return CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: StatusBar()),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.2,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    if (i < cols.length) {
                      return CollectionCard(collection: cols[i]);
                    }
                    return CollectionCard(
                      collection: Collection('other', 'Other videos', singles),
                      whole: false,
                    );
                  },
                  childCount: cols.length + extra,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class CollectionCard extends StatelessWidget {
  final Collection collection;
  final bool whole;
  const CollectionCard({super.key, required this.collection, this.whole = true});

  @override
  Widget build(BuildContext context) {
    final c = collection;
    final n = c.items.length;
    final cover = c.items.isEmpty ? null : c.items.first;
    final hasPic = cover != null && !cover.isAudio;
    const shadow = [Shadow(color: Colors.black87, blurRadius: 6)];
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // colour behind everything (shows until the picture is ready)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [hueColor(c.key, 0.34), hueColor(c.key, 0.12, 45)],
              ),
            ),
          ),
          if (hasPic) ThumbImage(item: cover, width: 400),
          if (hasPic)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withAlpha(90),
                    Colors.black.withAlpha(225),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: Colors.black.withAlpha(hasPic ? 110 : 40),
                  child: Text(
                    c.name.isEmpty ? '?' : c.name[0].toUpperCase(),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                const Spacer(),
                Text(
                  c.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700, shadows: shadow),
                ),
                const SizedBox(height: 2),
                Text(
                  '$n ${n == 1 ? 'file' : 'files'}',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withAlpha(200),
                      shadows: shadow),
                ),
              ],
            ),
          ),
          // taps and ripple live in the card's own layer
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CollectionPage(collection: c, whole: whole),
                )),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---- Music tab: albums = folders ----
class MusicTab extends StatelessWidget {
  const MusicTab({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final cols = app.audioCollections;
        if (cols.isEmpty) {
          return const Center(child: Text('No music found'));
        }
        return ListView.builder(
          itemCount: cols.length,
          itemBuilder: (context, i) {
            final c = cols[i];
            return ListTile(
              leading: MusicArt(item: c.items.first, size: 52, radius: 14),
              title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${c.items.length} songs'),
              onLongPress: () => showAddToPlaylistSheet(
                  context, c.items.map((e) => e.path).toList()),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CollectionPage(collection: c),
              )),
            );
          },
        );
      },
    );
  }
}

// ---- All videos tab: flat list ----
class AllTab extends StatelessWidget {
  const AllTab({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final list = app.allVideos;
        if (list.isEmpty) return const EmptyState();
        return ListView.builder(
          itemCount: list.length,
          itemBuilder: (context, i) {
            final it = list[i];
            return ListTile(
              leading: VideoThumb(
                  item: it, width: 92, height: 52, playing: app.currentItem == it),
              title: Text(it.displayTitle,
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(it.folder, maxLines: 1, overflow: TextOverflow.ellipsis),
              selected: app.currentItem == it,
              onLongPress: () => showAddToPlaylistSheet(context, [it.path]),
              onTap: () => startPlaying(context, list, i, folderOnly: true),
            );
          },
        );
      },
    );
  }
}

// =====================================================================
//  Collection page (e.g. "Avengers"): sections per show/season
// =====================================================================
class _Row {
  final String? header;
  final MediaItem? item;
  final int index;
  const _Row.header(this.header)
      : item = null,
        index = -1;
  const _Row.item(this.item, this.index) : header = null;
}

class CollectionPage extends StatelessWidget {
  final Collection collection;
  final bool whole; // true: tapping plays the whole collection as a playlist
  const CollectionPage({super.key, required this.collection, this.whole = true});

  @override
  Widget build(BuildContext context) {
    final c = collection;
    final rows = <_Row>[];
    String? last;
    for (var i = 0; i < c.items.length; i++) {
      final it = c.items[i];
      if (it.isEpisode) {
        final h = it.season != null ? '${it.title} · Season ${it.season}' : it.title;
        if (h != last) {
          rows.add(_Row.header(h));
          last = h;
        }
      } else {
        last = null;
      }
      rows.add(_Row.item(it, i));
    }

    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => Scaffold(
        body: CustomScrollView(
          slivers: [
            SliverAppBar(
              pinned: true,
              expandedHeight: 170,
              actions: [
                IconButton(
                  tooltip: 'Add all to a playlist',
                  icon: const Icon(Icons.playlist_add_rounded),
                  onPressed: () => showAddToPlaylistSheet(
                      context, c.items.map((e) => e.path).toList()),
                ),
              ],
              flexibleSpace: FlexibleSpaceBar(
                title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                background: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [hueColor(c.key, 0.34), hueColor(c.key, 0.12, 45)],
                    ),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => whole
                            ? startPlaying(context, c.items, 0)
                            : startPlaying(context, [c.items.first], 0),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(whole ? 'Play all (${c.items.length})' : 'Play first'),
                      ),
                    ),
                    if (whole) ...[
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: () {
                          openPlayer(context);
                          app.playShuffled(c.items);
                        },
                        icon: const Icon(Icons.shuffle_rounded),
                        label: const Text('Shuffle'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, n) {
                  final r = rows[n];
                  if (r.header != null) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Text(
                        r.header!,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: kAccent),
                      ),
                    );
                  }
                  final it = r.item!;
                  final playing = app.currentItem == it;
                  return ListTile(
                    leading: it.isAudio
                        ? MusicArt(item: it, size: 48, radius: 13, playing: playing)
                        : VideoThumb(
                            item: it,
                            width: 84,
                            height: 48,
                            playing: playing,
                            badge: it.isEpisode && it.number != null
                                ? '${it.number}'
                                : null,
                          ),
                    title: Text(
                      it.isEpisode ? it.episodeLabel : it.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(it.folder,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12)),
                    selected: playing,
                    onLongPress: () => showAddToPlaylistSheet(context, [it.path]),
                    onTap: () => whole
                        ? startPlaying(context, c.items, r.index)
                        : startPlaying(context, [it], 0),
                  );
                },
                childCount: rows.length,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
        bottomNavigationBar: const MiniPlayer(),
      ),
    );
  }
}

// =====================================================================
//  Mini player (bottom bar while something is playing)
// =====================================================================
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final it = app.currentItem;
        if (it == null) return const SizedBox.shrink();
        // Swipe sideways OR tap the X to stop and close the mini player.
        return Dismissible(
          key: ValueKey('mini-${it.path}'),
          direction: DismissDirection.horizontal,
          onDismissed: (_) => app.stopAndClear(),
          child: Material(
          color: const Color(0xFF1C1C28),
          child: InkWell(
            onTap: () => openPlayer(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
              child: Row(
                children: [
                  ItemThumb(item: it, height: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(shortLabel(it),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(it.isEpisode ? it.title : it.folder,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11, color: Colors.white.withAlpha(140))),
                      ],
                    ),
                  ),
                  StreamBuilder<bool>(
                    stream: app.player.stream.playing,
                    initialData: app.player.state.playing,
                    builder: (context, snap) => IconButton(
                      icon: Icon(snap.data == true
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded),
                      onPressed: app.player.playOrPause,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next_rounded),
                    onPressed: app.player.next,
                  ),
                  IconButton(
                    tooltip: 'Stop and close',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: app.stopAndClear,
                  ),
                ],
              ),
            ),
          ),
        ),
        );
      },
    );
  }
}

Widget _chip(BuildContext context, IconData icon, String label,
    VoidCallback onTap,
    {bool active = false}) {
  return Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ActionChip(
      avatar: Icon(icon, size: 18, color: active ? kAccent : null),
      label: Text(label),
      onPressed: onTap,
      side: BorderSide(color: active ? kAccent : Colors.white.withAlpha(30)),
    ),
  );
}

class QuickActions extends StatelessWidget {
  const QuickActions({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final loopLabel = switch (app.loopMode) {
          PlaylistMode.none => 'Repeat off',
          PlaylistMode.loop => 'Repeat all',
          PlaylistMode.single => 'Repeat one',
        };
        final fitLabel = switch (app.fit) {
          BoxFit.cover => 'Fill',
          BoxFit.fill => 'Stretch',
          _ => 'Fit',
        };
        return SizedBox(
          height: 58,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            children: [
              _chip(context, Icons.speed_rounded, '${app.speed}x',
                  () => speedSheet(context),
                  active: app.speed != 1.0),
              _chip(context, Icons.audiotrack_rounded, 'Audio',
                  () => trackSheet(context, true)),
              _chip(context, Icons.closed_caption_rounded, 'Subtitles',
                  () => trackSheet(context, false)),
              _chip(context, Icons.aspect_ratio_rounded, fitLabel, app.cycleFit),
              _chip(context, Icons.repeat_rounded, loopLabel, app.cycleLoop,
                  active: app.loopMode != PlaylistMode.none),
              _chip(context, Icons.shuffle_rounded,
                  app.shuffle ? 'Shuffle on' : 'Shuffle', app.toggleShuffle,
                  active: app.shuffle),
              _chip(context, Icons.bedtime_outlined,
                  app.sleepAt == null ? 'Sleep timer' : 'Sleep timer on',
                  () => sleepSheet(context),
                  active: app.sleepAt != null),
            ],
          ),
        );
      },
    );
  }
}

void speedSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final v in const [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
              ChoiceChip(
                label: Text('${v}x'),
                selected: app.speed == v,
                onSelected: (_) {
                  app.setSpeed(v);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    ),
  );
}

String trackName(dynamic t) {
  final id = t.id.toString();
  if (id == 'auto') return 'Auto';
  if (id == 'no') return 'Off';
  final title = t.title as String?;
  final lang = t.language as String?;
  final parts = [
    if (title != null && title.isNotEmpty) title,
    if (lang != null && lang.isNotEmpty) lang,
  ];
  return parts.isEmpty ? 'Track $id' : parts.join(' · ');
}

void trackSheet(BuildContext context, bool audio) {
  final tracks = app.player.state.tracks;
  final List<dynamic> list = audio ? tracks.audio : tracks.subtitle;
  final dynamic current =
      audio ? app.player.state.track.audio : app.player.state.track.subtitle;
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(audio ? 'Audio track' : 'Subtitles',
                style: Theme.of(ctx).textTheme.titleMedium),
          ),
          for (final t in list)
            ListTile(
              leading: Icon(t.id == current.id
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off),
              title: Text(trackName(t)),
              onTap: () {
                if (audio) {
                  app.player.setAudioTrack(t);
                } else {
                  app.player.setSubtitleTrack(t);
                }
                Navigator.pop(ctx);
              },
            ),
          if (!audio)
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('Load subtitle file…'),
              onTap: () {
                Navigator.pop(ctx);
                app.loadSubtitleFile();
              },
            ),
        ],
      ),
    ),
  );
}

void sleepSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final m in const [15, 30, 45, 60, 90])
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text('Stop playing after $m minutes'),
              onTap: () {
                app.setSleep(m);
                Navigator.pop(ctx);
              },
            ),
          ListTile(
            leading: const Icon(Icons.timer_off_outlined),
            title: const Text('Turn off'),
            onTap: () {
              app.setSleep(null);
              Navigator.pop(ctx);
            },
          ),
        ],
      ),
    ),
  );
}

class QueueList extends StatelessWidget {
  const QueueList({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final q = app.queue;
        return ListView.builder(
          itemCount: q.length,
          itemBuilder: (context, i) {
            final it = q[i];
            final playing = i == app.index;
            return ListTile(
              dense: true,
              selected: playing,
              leading: SizedBox(
                width: 28,
                child: Center(
                  child: playing
                      ? const Icon(Icons.graphic_eq_rounded, color: kAccent)
                      : Text('${i + 1}'),
                ),
              ),
              title: Text(it.isEpisode ? it.episodeLabel : it.displayTitle,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  app.store.entry(it.path) != null
                      ? 'Resumes at ${fmtDuration(Duration(milliseconds: app.store.entry(it.path)!.posMs))}'
                      : (it.isEpisode ? it.title : it.folder),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11)),
              onLongPress: () => showAddToPlaylistSheet(context, [it.path]),
              onTap: () => app.jumpTo(it),
            );
          },
        );
      },
    );
  }
}

// "Continue watching": the video you were watching last, at the saved place.
// It is a const widget, so it must listen for changes ITSELF - otherwise
// Flutter never rebuilds it and it shows the first value forever.
class ContinueCard extends StatelessWidget {
  const ContinueCard({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, app.resumeTick]),
      builder: (context, _) {
        final it = app.continueItem;
        final e = it == null ? null : app.store.entry(it.path);
        if (it == null || e == null || e.durMs <= 0) {
          return const SizedBox.shrink();
        }
        final pos = Duration(milliseconds: e.posMs);
        final dur = Duration(milliseconds: e.durMs);
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              // look the video up again now: the list may have been rebuilt
              final i = app.allItems.indexWhere((x) => x.path == it.path);
              if (i < 0) {
                app.store.remove(it.path);
                app.resumeTick.value++;
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('That video is no longer on your phone')));
                return;
              }
              startPlaying(context, app.allItems, i, folderOnly: true);
            },
            child: Ink(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: Colors.white.withAlpha(16),
                border: Border.all(color: kAccent.withAlpha(110)),
              ),
              child: Row(
                children: [
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      VideoThumb(
                          item: it,
                          width: 86,
                          height: 50,
                          radius: 10,
                          showProgress: false),
                      Container(
                        decoration: BoxDecoration(
                          color: Colors.black.withAlpha(120),
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(2),
                        child: const Icon(Icons.play_arrow_rounded, size: 24),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Continue watching',
                            style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withAlpha(150))),
                        Text(shortLabel(it),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: (e.posMs / e.durMs).clamp(0.0, 1.0).toDouble(),
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        const SizedBox(height: 4),
                        Text('${fmtDuration(pos)} / ${fmtDuration(dur)}',
                            style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withAlpha(150))),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
