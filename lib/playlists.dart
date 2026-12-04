import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library.dart';
import 'main.dart';
import 'thumbs.dart';
import 'ui.dart';

// =====================================================================
//  Data: your own playlists (saved on the phone) + automatic folder lists
// =====================================================================
class UserPlaylist {
  UserPlaylist(this.id, this.name, [List<String>? paths]) : paths = paths ?? [];
  final String id;
  String name;
  final List<String> paths; // file paths, in playing order

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'paths': paths};

  static UserPlaylist fromJson(Map<String, dynamic> j) => UserPlaylist(
        j['id'] as String,
        j['name'] as String,
        (j['paths'] as List).whereType<String>().toList(),
      );
}

// A folder on the phone, shown as a ready-made playlist.
class FolderList {
  const FolderList(this.path, this.name, this.items);
  final String path, name;
  final List<MediaItem> items;
}

final playlistStore = PlaylistStore();

class PlaylistStore extends ChangeNotifier {
  final List<UserPlaylist> lists = [];

  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString('playlists_v1');
      if (raw != null) {
        final decoded = (jsonDecode(raw) as List)
            .map((e) => UserPlaylist.fromJson(Map<String, dynamic>.from(e as Map)));
        lists
          ..clear()
          ..addAll(decoded);
      }
    } catch (_) {
      // unreadable data: start with no playlists
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
          'playlists_v1', jsonEncode(lists.map((p) => p.toJson()).toList()));
    } catch (_) {}
  }

  void _changed() {
    notifyListeners();
    _save();
  }

  UserPlaylist create(String name, [Iterable<String> paths = const []]) {
    final clean = name.trim();
    final p = UserPlaylist(
      DateTime.now().microsecondsSinceEpoch.toString(),
      clean.isEmpty ? 'New playlist' : clean,
    );
    for (final x in paths) {
      if (!p.paths.contains(x)) p.paths.add(x);
    }
    lists.add(p);
    _changed();
    return p;
  }

  void rename(UserPlaylist p, String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    p.name = clean;
    _changed();
  }

  void delete(UserPlaylist p) {
    lists.remove(p);
    _changed();
  }

  // Returns how many files were really added (duplicates are skipped).
  int add(UserPlaylist p, Iterable<String> paths) {
    var n = 0;
    for (final x in paths) {
      if (!p.paths.contains(x)) {
        p.paths.add(x);
        n++;
      }
    }
    if (n > 0) _changed();
    return n;
  }

  void removeAt(UserPlaylist p, int i) {
    if (i < 0 || i >= p.paths.length) return;
    p.paths.removeAt(i);
    _changed();
  }

  void move(UserPlaylist p, int from, int to) {
    if (to > from) to -= 1;
    if (from < 0 || from >= p.paths.length) return;
    to = to.clamp(0, p.paths.length - 1);
    final x = p.paths.removeAt(from);
    p.paths.insert(to, x);
    _changed();
  }

  // One entry per saved path, same order. null = the file is gone.
  List<MediaItem?> entries(UserPlaylist p) {
    final byPath = {for (final i in app.allItems) i.path: i};
    return [
      for (final path in p.paths)
        byPath[path] ?? (File(path).existsSync() ? parseItem(path) : null)
    ];
  }
}

// Every folder that has videos or songs, as a ready-made playlist.
List<FolderList> folderLists() {
  final map = <String, List<MediaItem>>{};
  for (final it in app.allItems) {
    final f = it.folderPath;
    if (f.isEmpty) continue;
    (map[f] ??= []).add(it);
  }
  final out = <FolderList>[];
  map.forEach((path, items) {
    final sorted = [...items]
      ..sort((a, b) => compareItems(a, b, app.sortMode));
    out.add(FolderList(path, path.split('/').last, sorted));
  });
  out.sort((a, b) =>
      naturalCompare(a.name.toLowerCase(), b.name.toLowerCase()));
  return out;
}

// =====================================================================
//  Small helpers: ask for a name, "Add to playlist" sheet
// =====================================================================
Future<UserPlaylist?> askNewPlaylist(BuildContext context,
    {List<String> paths = const [], String initialName = ''}) async {
  final c = TextEditingController(text: initialName);
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('New playlist'),
      content: TextField(
        controller: c,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(hintText: 'Playlist name'),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text),
            child: const Text('Create')),
      ],
    ),
  );
  if (name == null) return null;
  return playlistStore.create(name, paths);
}

Future<void> showAddToPlaylistSheet(
    BuildContext context, List<String> paths) async {
  if (paths.isEmpty) return;
  final messenger = ScaffoldMessenger.of(context);
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ListenableBuilder(
        listenable: playlistStore,
        builder: (ctx, _) => ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Add to playlist',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              ListTile(
                leading: const Icon(Icons.add_rounded, color: kAccent),
                title: const Text('New playlist…'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final p = await askNewPlaylist(context, paths: paths);
                  if (p != null) {
                    messenger.showSnackBar(
                        SnackBar(content: Text('Added to ${p.name}')));
                  }
                },
              ),
              for (final p in playlistStore.lists)
                ListTile(
                  leading: const Icon(Icons.queue_music_rounded),
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${p.paths.length} items'),
                  onTap: () {
                    final n = playlistStore.add(p, paths);
                    Navigator.pop(ctx);
                    messenger.showSnackBar(SnackBar(
                      content: Text(n == 0
                          ? 'Already in ${p.name}'
                          : 'Added $n to ${p.name}'),
                    ));
                  },
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

// =====================================================================
//  Playlists tab: your playlists first, then the folders
// =====================================================================
class PlaylistsTab extends StatelessWidget {
  const PlaylistsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, playlistStore]),
      builder: (context, _) {
        final lists = playlistStore.lists;
        final folders = folderLists();
        return ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: FilledButton.icon(
                onPressed: () => askNewPlaylist(context),
                icon: const Icon(Icons.playlist_add_rounded),
                label: const Text('New playlist'),
              ),
            ),
            _sectionTitle('My playlists'),
            if (lists.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  'No playlists yet. Tap "New playlist", or press and hold '
                  'any video or song and choose Add to playlist.',
                  style: TextStyle(color: Colors.white.withAlpha(150)),
                ),
              ),
            for (final p in lists)
              ListTile(
                leading: _coverOf(playlistStore.entries(p).whereType<MediaItem>(),
                    hueColor(p.id, 0.34), Icons.queue_music_rounded),
                title:
                    Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${p.paths.length} items'),
                trailing: IconButton(
                  tooltip: 'Play',
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: () {
                    final q = playlistStore.entries(p).whereType<MediaItem>().toList();
                    if (q.isNotEmpty) startPlaying(context, q, 0);
                  },
                ),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PlaylistPage(playlist: p))),
              ),
            _sectionTitle('Folders'),
            if (folders.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text('No folders found yet.',
                    style: TextStyle(color: Colors.white.withAlpha(150))),
              ),
            for (final f in folders)
              ListTile(
                leading: _coverOf(f.items, hueColor(f.path, 0.30), Icons.folder_rounded),
                title:
                    Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    '${f.items.length} ${f.items.length == 1 ? 'file' : 'files'}'),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) async {
                    final paths = f.items.map((e) => e.path).toList();
                    if (v == 'save') {
                      final p = await askNewPlaylist(context,
                          paths: paths, initialName: f.name);
                      if (p != null && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text('Saved as playlist "${p.name}"')));
                      }
                    } else if (v == 'add') {
                      showAddToPlaylistSheet(context, paths);
                    } else if (v == 'play') {
                      startPlaying(context, f.items, 0);
                    } else if (v == 'shuffle') {
                      openPlayer(context);
                      app.playShuffled(f.items);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'play', child: Text('Play folder')),
                    PopupMenuItem(value: 'shuffle', child: Text('Shuffle folder')),
                    PopupMenuItem(
                        value: 'save', child: Text('Save as playlist')),
                    PopupMenuItem(
                        value: 'add', child: Text('Add to a playlist…')),
                  ],
                ),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CollectionPage(
                      collection: Collection(f.path, f.name, f.items)),
                )),
              ),
          ],
        );
      },
    );
  }

  // Picture of the first file inside; a plain icon if the list is empty.
  Widget _coverOf(Iterable<MediaItem> items, Color color, IconData icon) {
    if (items.isEmpty) {
      return CircleAvatar(
        radius: 24,
        backgroundColor: color,
        child: Icon(icon),
      );
    }
    return ItemThumb(item: items.first, height: 48, square: true);
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(t,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: kAccent)),
      );
}

// =====================================================================
//  One playlist: play, shuffle, reorder, remove, add
// =====================================================================
class PlaylistPage extends StatelessWidget {
  const PlaylistPage({super.key, required this.playlist});
  final UserPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, playlistStore]),
      builder: (context, _) {
        if (!playlistStore.lists.contains(playlist)) {
          return const Scaffold(); // deleted
        }
        final entries = playlistStore.entries(playlist);
        final playable = entries.whereType<MediaItem>().toList();
        return Scaffold(
          appBar: AppBar(
            title: Text(playlist.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'rename') {
                    final c = TextEditingController(text: playlist.name);
                    final name = await showDialog<String>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Rename playlist'),
                        content: TextField(
                          controller: c,
                          autofocus: true,
                          onSubmitted: (x) => Navigator.pop(ctx, x),
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('Cancel')),
                          FilledButton(
                              onPressed: () => Navigator.pop(ctx, c.text),
                              child: const Text('Save')),
                        ],
                      ),
                    );
                    if (name != null) playlistStore.rename(playlist, name);
                  } else if (v == 'delete') {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete playlist?'),
                        content: Text(
                            '"${playlist.name}" will be removed. Your videos and songs are not deleted.'),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('Cancel')),
                          FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Delete')),
                        ],
                      ),
                    );
                    if (ok == true) {
                      playlistStore.delete(playlist);
                      if (context.mounted) Navigator.of(context).pop();
                    }
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Rename')),
                  PopupMenuItem(value: 'delete', child: Text('Delete playlist')),
                ],
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => showAddItemsSheet(context, playlist),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add'),
          ),
          bottomNavigationBar: const MiniPlayer(),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: playable.isEmpty
                            ? null
                            : () => startPlaying(context, playable, 0),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text('Play all (${playable.length})'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: playable.isEmpty
                          ? null
                          : () {
                              openPlayer(context);
                              app.playShuffled(playable);
                            },
                      icon: const Icon(Icons.shuffle_rounded),
                      label: const Text('Shuffle'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            'This playlist is empty.\nTap Add, or press and hold any video or song and choose Add to playlist.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white.withAlpha(150)),
                          ),
                        ),
                      )
                    : ReorderableListView.builder(
                        padding: const EdgeInsets.only(bottom: 96),
                        buildDefaultDragHandles: false,
                        itemCount: entries.length,
                        onReorder: (a, b) => playlistStore.move(playlist, a, b),
                        itemBuilder: (context, i) {
                          final it = entries[i];
                          final path = playlist.paths[i];
                          final playing = it != null && app.currentItem == it;
                          return Dismissible(
                            key: ValueKey(path),
                            direction: DismissDirection.endToStart,
                            background: Container(
                              color: Colors.red.withAlpha(160),
                              alignment: Alignment.centerRight,
                              padding: const EdgeInsets.only(right: 20),
                              child: const Icon(Icons.delete_outline_rounded),
                            ),
                            onDismissed: (_) => playlistStore.removeAt(playlist, i),
                            child: ListTile(
                              selected: playing,
                              leading: it == null
                                  ? const Icon(Icons.error_outline_rounded)
                                  : ItemThumb(item: it, height: 46, playing: playing),
                              title: Text(
                                it?.displayTitle ?? path.split('/').last,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: it == null
                                    ? TextStyle(color: Colors.white.withAlpha(110))
                                    : null,
                              ),
                              subtitle: Text(
                                it == null ? 'File not found' : it.folder,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: ReorderableDragStartListener(
                                index: i,
                                child: const Padding(
                                  padding: EdgeInsets.all(8),
                                  child: Icon(Icons.drag_handle_rounded),
                                ),
                              ),
                              onTap: () {
                                if (it == null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                          content: Text(
                                              'This file is not on your phone any more. Swipe it left to remove it.')));
                                  return;
                                }
                                startPlaying(
                                    context, playable, playable.indexOf(it));
                              },
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---- "Add" button inside a playlist: tick the files you want ----
Future<void> showAddItemsSheet(BuildContext context, UserPlaylist p) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _AddItemsSheet(playlist: p),
  );
}

class _AddItemsSheet extends StatefulWidget {
  const _AddItemsSheet({required this.playlist});
  final UserPlaylist playlist;
  @override
  State<_AddItemsSheet> createState() => _AddItemsSheetState();
}

class _AddItemsSheetState extends State<_AddItemsSheet> {
  final selected = <String>{};
  String q = '';

  @override
  Widget build(BuildContext context) {
    final already = widget.playlist.paths.toSet();
    final needle = q.trim().toLowerCase();
    final items = app.allItems.where((it) {
      if (needle.isEmpty) return true;
      return it.displayTitle.toLowerCase().contains(needle) ||
          it.fileName.toLowerCase().contains(needle) ||
          it.folder.toLowerCase().contains(needle);
    }).toList()
      ..sort((a, b) => naturalCompare(
          a.displayTitle.toLowerCase(), b.displayTitle.toLowerCase()));
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.8,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => q = v),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: 'Search videos and songs',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, i) {
                  final it = items[i];
                  final inList = already.contains(it.path);
                  return CheckboxListTile(
                    dense: true,
                    value: inList || selected.contains(it.path),
                    onChanged: inList
                        ? null
                        : (v) => setState(() {
                              if (v == true) {
                                selected.add(it.path);
                              } else {
                                selected.remove(it.path);
                              }
                            }),
                    title: Text(it.displayTitle,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(inList ? 'Already in playlist' : it.folder,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () {
                          playlistStore.add(widget.playlist, selected);
                          Navigator.pop(context);
                        },
                  child: Text('Add ${selected.length} to playlist'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
