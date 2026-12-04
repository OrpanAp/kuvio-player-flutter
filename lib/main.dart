import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'package:audio_service/audio_service.dart' as svc;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_handler.dart';
import 'library.dart';
import 'eq.dart';
import 'playlists.dart';
import 'prefs.dart';
import 'resume_store.dart';
import 'system.dart';
import 'ts_clean.dart';
import 'ui.dart';

// false = use the phone's video hardware (smooth, low battery, needed for big
// 4K / tall screen-recording files). If a phone ever shows a BLACK picture,
// set this to true.
const bool kSoftwareRendering = false;

// One shared "brain" for the whole app.
final app = AppState();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(); // starts the FFmpeg/libmpv engine
  SystemControls.init(onPip: app.setPip);
  // saved playlists + colours & settings, loaded together (no colour flash at start)
  await Future.wait([playlistStore.load(), uiPrefs.load()]);
  runApp(const PlayerApp()); // first screen appears immediately
  SystemControls.onOpenFile = openExternalFile; // "Open with Kuvio" while the app is running
  unawaited(app.start().then((_) async {
    // "Open with Kuvio" that launched the app
    final p = await SystemControls.takeOpenFile();
    if (p != null) openExternalFile(p);
  })); // everything slow happens after it is on screen
}

class AppState extends ChangeNotifier {
  late final Player player = Player(
    configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
  );
  late final VideoController controller = VideoController(
    player,
    configuration: const VideoControllerConfiguration(
      enableHardwareAcceleration: !kSoftwareRendering,
    ),
  );
  final TsCleanServer server = TsCleanServer();

  // ---- remembered positions (local JSON file) ----
  final ResumeStore store = ResumeStore();
  // ticks every time a position is saved (the "Continue watching" card listens)
  final ValueNotifier<int> resumeTick = ValueNotifier<int>(0);
  int _resumeToken = 0; // cancels an older "jump to saved place" attempt
  MediaItem? _tracked; // the item whose position we are saving
  Duration _trackedPos = Duration.zero;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);

  // ---- library ----
  List<String> scannedPaths = [];
  final List<MediaItem> extraItems = []; // files added with "Add files"
  List<MediaItem> allItems = [];
  List<Collection> videoCollections = []; // 2+ related files
  List<MediaItem> singles = []; // one-off videos
  List<Collection> audioCollections = []; // albums = folders
  List<MediaItem> allVideos = [];
  String query = '';
  SortMode sortMode = SortMode.auto;
  String status = '';
  bool scanning = false;
  bool scanned = false; // true once the first scan has finished
  bool permissionDenied = false;

  // ---- playback ----
  List<MediaItem> queue = [];
  int index = -1;
  String lastError = '';
  final Set<MediaItem> repaired = {};
  final Map<String, MediaItem> _uriToItem = {};
  final Map<MediaItem, String> _itemUri = {};
  BoxFit fit = BoxFit.contain;
  double speed = 1.0;
  PlaylistMode loopMode = PlaylistMode.none;
  bool shuffle = false;
  Timer? _sleep;
  DateTime? sleepAt;
  bool audioMode = false; // video decoding off (saves battery)
  bool inPip = false; // floating window is showing
  PlayerAudioHandler? handler;
  bool _askedNotif = false;

  MediaItem? get currentItem =>
      (index >= 0 && index < queue.length) ? queue[index] : null;

  // Startup work, done AFTER the first screen is drawn (no black wait).
  Future<void> start() async {
    await store.load(); // saved video positions
    await store.pruneMissing(); // deleted files must not leave saved data behind
    resumeTick.value++;
    await applyEqualizer(); // the saved equalizer settings
    await initAudioService(); // notification + lock-screen controls
    await init();
  }

  Future<void> init() async {
    player.stream.playlist.listen((pl) {
      if (pl.medias.isEmpty || pl.index < 0 || pl.index >= pl.medias.length) {
        return;
      }
      final it = _uriToItem[pl.medias[pl.index].uri];
      if (it != null) {
        final i = queue.indexOf(it);
        if (i != index) {
          index = i;
          _updateNowPlaying();
          notifyListeners();
          _onItemChanged(it);
        }
      }
    });
    player.stream.error.listen((e) {
      lastError = e;
      notifyListeners();
      _dropCurrentIfMissing();
    });
    // remember the position every few seconds, and whenever playback pauses
    player.stream.position.listen((p) {
      if (_tracked == null || _tracked != currentItem) return;
      _trackedPos = p;
      final now = DateTime.now();
      if (player.state.playing &&
          now.difference(_lastSave) > const Duration(seconds: 5)) {
        _lastSave = now;
        _saveTracked(p);
      }
    });
    player.stream.playing.listen((playing) {
      if (!playing) {
        _flushTracked(live: true);
        notifyListeners(); // refresh the "Continue watching" card
      }
    });
    WidgetsBinding.instance.addObserver(_SaveOnLeave(this));
    // show the last scan instantly, then refresh in the background
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getStringList('paths_cache');
    if (cached != null && cached.isNotEmpty) {
      // never show a file that was deleted since the last scan
      final alive = await Future.wait(cached.map((p) => File(p).exists()));
      scannedPaths = [
        for (var i = 0; i < cached.length; i++)
          if (alive[i]) cached[i]
      ];
      _setItems();
    }
    await scan();
    if (!_askedNotif && !permissionDenied) {
      _askedNotif = true;
      await Permission.notification.request(); // needed on Android 13+
    }
  }

  // ---- notification / lock screen / headset buttons ----
  Future<void> initAudioService() async {
    try {
      handler = await svc.AudioService.init(
        builder: () => PlayerAudioHandler(player, stopAndClear),
        config: const svc.AudioServiceConfig(
          androidNotificationChannelId: 'app.kuvio.player.playback',
          androidNotificationChannelName: 'Playback',
          androidNotificationOngoing: true,
          androidNotificationIcon: 'drawable/ic_stat_kuvio',
        ),
      );
    } catch (e) {
      debugPrint('Notification controls unavailable: $e');
    }
  }

  void _updateNowPlaying() {
    final it = currentItem;
    final h = handler;
    if (it == null || h == null) return;
    h.active = true;
    h.setNow(it.path, it.displayTitle, it.folder);
  }

  // Stop everything and close the mini player / notification.
  Future<void> stopAndClear() async {
    _flushTracked(live: true);
    _tracked = null;
    queue = [];
    index = -1;
    lastError = '';
    repaired.clear();
    _uriToItem.clear();
    _itemUri.clear();
    handler?.deactivate();
    notifyListeners();
    await player.stop();
  }

  void setPip(bool v) {
    inPip = v;
    if (v) onAppForeground(); // the floating window needs the picture
    notifyListeners();
  }

  // ---- power: stop decoding the picture while the app is hidden ----
  Timer? _bgTimer;
  bool _videoStoppedForBg = false;

  void onAppBackground() {
    if (!uiPrefs.bgVideoOff || uiPrefs.power == PowerMode.performance) return;
    _bgTimer?.cancel();
    _bgTimer = Timer(const Duration(milliseconds: 1500), () async {
      if (inPip || audioMode || _videoStoppedForBg) return;
      _videoStoppedForBg = true;
      try {
        await (player.platform as dynamic).setProperty('vid', 'no');
      } catch (_) {}
    });
  }

  Future<void> onAppForeground() async {
    _bgTimer?.cancel();
    if (_videoStoppedForBg) {
      _videoStoppedForBg = false;
      if (!audioMode) {
        try {
          await (player.platform as dynamic).setProperty('vid', 'auto');
        } catch (_) {}
      }
    }
  }

  // ---- deleted files: forget them everywhere ----
  Future<void> _dropCurrentIfMissing() async {
    final it = currentItem;
    if (it == null) return;
    if (await File(it.path).exists()) return;
    store.remove(it.path);
    scannedPaths = scannedPaths.where((p) => p != it.path).toList();
    _setItems();
    resumeTick.value++;
    notifyListeners();
  }

  // called when the app comes back to the screen
  Future<void> refreshMissing() async {
    if (scannedPaths.isNotEmpty) {
      final ok = await Future.wait(scannedPaths.map((p) => File(p).exists()));
      if (ok.contains(false)) {
        scannedPaths = [
          for (var i = 0; i < scannedPaths.length; i++)
            if (ok[i]) scannedPaths[i]
        ];
        _setItems();
        try {
          final sp = await SharedPreferences.getInstance();
          await sp.setStringList('paths_cache', scannedPaths);
        } catch (_) {}
        notifyListeners();
      }
    }
    if (await store.pruneMissing() > 0) {
      resumeTick.value++;
      notifyListeners();
    }
  }

  Future<void> setAudioMode(bool on) async {
    audioMode = on;
    try {
      // 'vid' = which video track to decode; 'no' turns video off
      await (player.platform as dynamic).setProperty('vid', on ? 'no' : 'auto');
    } catch (_) {}
    notifyListeners();
  }

  // Asks permission, then finds EVERY video/audio file on the phone.
  Future<void> scan({bool fromButton = false}) async {
    scanning = true;
    notifyListeners();
    if (!await ensureMediaPermission()) {
      permissionDenied = true;
      scanning = false;
      status = 'Allow media access to find your videos ($permInfo)';
      notifyListeners();
      if (fromButton) await openAppSettings();
      return;
    }
    permissionDenied = false;
    status = 'Scanning your phone...';
    notifyListeners();
    final found = await Isolate.run(scanAllStorage);
    scannedPaths = found;
    // drop remembered positions of videos that no longer exist
    if (found.isNotEmpty) await store.prune(found.toSet());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('paths_cache', found);
    scanning = false;
    scanned = true;
    _setItems();
  }

  void _setItems() {
    allItems = [...scannedPaths.map(parseItem), ...extraItems];
    rebuild();
  }

  // Groups, filters and sorts everything for the screens.
  void rebuild() {
    final q = query.trim().toLowerCase();
    bool match(MediaItem i) =>
        q.isEmpty ||
        i.title.toLowerCase().contains(q) ||
        i.fileName.toLowerCase().contains(q) ||
        i.folder.toLowerCase().contains(q);

    final vids = allItems.where((i) => !i.isAudio && match(i)).toList();
    final auds = allItems.where((i) => i.isAudio && match(i)).toList();

    final cols = groupItems(vids, sortMode);
    videoCollections = cols.where((c) => c.items.length > 1).toList();
    singles = cols.where((c) => c.items.length == 1).expand((c) => c.items).toList()
      ..sort((a, b) => compareItems(a, b, sortMode));
    audioCollections = groupItems(auds, sortMode);
    allVideos = [...vids]..sort((a, b) => compareItems(a, b, sortMode));
    status = '${vids.length} video(s) · ${auds.length} audio file(s)';
    notifyListeners();
  }

  void setQuery(String q) {
    query = q;
    rebuild();
  }

  void setSort(SortMode m) {
    sortMode = m;
    rebuild();
  }

  // ---- playing ----
  Future<void> play(List<MediaItem> q, int start) async {
    if (q.isEmpty) return;
    _flushTracked(live: true); // save where the previous video was left
    _resumeToken++; // cancel any older "jump to saved place"
    if (shuffle) {
      shuffle = false;
      await player.setShuffle(false);
    }
    queue = q;
    index = start;
    lastError = '';
    _uriToItem.clear();
    _itemUri.clear();
    repaired.clear();
    notifyListeners();

    // check all files at the same time (much faster than one by one)
    final sources = await Future.wait(q.map((it) async {
      if (!it.isAudio && await needsTsMode(it.path)) {
        repaired.add(it);
        return await server.urlFor(it.path); // cleaned live
      }
      return it.path;
    }));
    final first = q[start];
    final saved = store.resumeFor(first.path); // null = start from the beginning
    final medias = <Media>[];
    for (var k = 0; k < q.length; k++) {
      // the video you continue opens AT the saved place (no waiting and jumping)
      final m = (k == start && saved != null)
          ? Media(sources[k], start: saved)
          : Media(sources[k]);
      _uriToItem[m.uri] = q[k];
      _itemUri[q[k]] = m.uri;
      medias.add(m);
    }
    await player.open(Playlist(medias, index: start), play: true);
    _tracked = first;
    _trackedPos = saved ?? Duration.zero;
    store.setLast(first.path);
    if (saved != null) {
      // safety net: if it did not start at the saved place, jump there
      unawaited(Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (currentItem == first &&
            player.state.position + const Duration(seconds: 8) < saved) {
          _seekWhenReady(first, saved);
        }
      }));
    }
    _updateNowPlaying();
    notifyListeners();
  }

  // ---- saved position helpers ----
  final Map<MediaItem, Duration> _knownDur = {}; // real length of each video

  void _saveTracked(Duration pos) {
    final it = _tracked;
    if (it == null) return;
    final d = player.state.duration;
    if (d > Duration.zero) _knownDur[it] = d;
    store.update(it.path, pos, _knownDur[it] ?? Duration.zero);
    resumeTick.value++;
  }

  // [live] = read the position from the player right now (the same video is
  // still loaded); otherwise use the last position we saw for it.
  void _flushTracked({bool live = false}) {
    final it = _tracked;
    if (it == null) return;
    var dur = _knownDur[it] ?? Duration.zero;
    if (live && it == currentItem) {
      _trackedPos = player.state.position;
      final d = player.state.duration;
      if (d > Duration.zero) {
        dur = d;
        _knownDur[it] = d;
      }
    }
    // never guess a length: a wrong one could wrongly mark the video as finished
    if (dur > Duration.zero) store.update(it.path, _trackedPos, dur);
    store.flush();
    resumeTick.value++;
  }

  Future<void> _onItemChanged(MediaItem it) async {
    final old = _tracked;
    if (old != null && old != it) {
      final d = _knownDur[old];
      if (d != null) store.update(old.path, _trackedPos, d);
    }
    _tracked = it;
    _trackedPos = Duration.zero;
    store.setLast(it.path);
    final saved = store.resumeFor(it.path);
    if (saved != null) await _seekWhenReady(it, saved);
    resumeTick.value++;
  }

  // Jumps to the saved place and CHECKS that it worked. The new video needs a
  // moment to load, and a jump sent too early is lost - so it retries.
  Future<void> _seekWhenReady(MediaItem it, Duration saved) async {
    final token = ++_resumeToken;
    final end = DateTime.now().add(const Duration(seconds: 12));
    try {
      while (DateTime.now().isBefore(end)) {
        if (token != _resumeToken || currentItem != it) return; // user moved on
        final d = player.state.duration;
        if (d > saved + const Duration(seconds: 10)) {
          await player.seek(saved);
          await Future.delayed(const Duration(milliseconds: 500));
          if (token != _resumeToken || currentItem != it) return;
          final p = player.state.position;
          if ((p - saved).abs() < const Duration(seconds: 6)) {
            _knownDur[it] = player.state.duration;
            return; // landed on the saved place
          }
        } else {
          await Future.delayed(const Duration(milliseconds: 250));
        }
      }
      debugPrint('[resume] gave up jumping to $saved in ${it.fileName}');
    } catch (e) {
      debugPrint('[resume] error: $e');
    }
  }

  // The video to offer as "Continue watching": the one you touched most
  // recently that still has a saved place and still exists.
  MediaItem? get continueItem {
    final byPath = {for (final i in allItems) i.path: i};
    final p = store.latestPath(byPath.containsKey);
    return p == null ? null : byPath[p];
  }

  // Tap one file -> the queue is every file in the same folder, in order.
  Future<void> playFromFolder(List<MediaItem> list, int i) async {
    final it = list[i];
    final same = list.where((x) => x.folderPath == it.folderPath).toList()
      ..sort((a, b) => compareItems(a, b, sortMode));
    final at = same.indexWhere((x) => x.path == it.path);
    await play(same, at < 0 ? 0 : at);
  }

  Future<void> jumpTo(MediaItem it) async {
    final uri = _itemUri[it];
    if (uri == null) return;
    final i = player.state.playlist.medias.indexWhere((m) => m.uri == uri);
    if (i >= 0) await player.jump(i);
  }

  // ---- player options ----
  void setSpeed(double v) {
    speed = v;
    player.setRate(v);
    notifyListeners();
  }

  void cycleFit() {
    fit = switch (fit) {
      BoxFit.contain => BoxFit.cover,
      BoxFit.cover => BoxFit.fill,
      _ => BoxFit.contain,
    };
    notifyListeners();
  }

  void cycleLoop() {
    loopMode = switch (loopMode) {
      PlaylistMode.none => PlaylistMode.loop,
      PlaylistMode.loop => PlaylistMode.single,
      PlaylistMode.single => PlaylistMode.none,
    };
    player.setPlaylistMode(loopMode);
    notifyListeners();
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    player.setShuffle(shuffle);
    notifyListeners();
  }

  Future<void> playShuffled(List<MediaItem> q) async {
    await play(q, 0);
    shuffle = true;
    await player.setShuffle(true);
    notifyListeners();
  }

  void setSleep(int? minutes) {
    _sleep?.cancel();
    sleepAt = null;
    if (minutes != null) {
      sleepAt = DateTime.now().add(Duration(minutes: minutes));
      _sleep = Timer(Duration(minutes: minutes), () {
        player.pause();
        sleepAt = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> loadSubtitleFile() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = res?.files.single.path;
    if (path != null) await player.setSubtitleTrack(SubtitleTrack.uri(path));
  }

  // Files from the system picker (e.g. SD card). Returns them sorted.
  Future<List<MediaItem>> pickFiles() async {
    final res = await FilePicker.platform
        .pickFiles(allowMultiple: true, type: FileType.media);
    if (res == null) return [];
    final items = res.paths.whereType<String>().map(parseItem).toList()
      ..sort((a, b) => compareItems(a, b, sortMode));
    extraItems.addAll(items);
    _setItems();
    return items;
  }

  @override
  void dispose() {
    server.close();
    player.dispose();
    super.dispose();
  }
}

// Saves the playing position when the app goes to the background / closes.
class _SaveOnLeave with WidgetsBindingObserver {
  final AppState a;
  _SaveOnLeave(this.a);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) a._flushTracked(live: true);
    if (state == AppLifecycleState.paused) {
      a.onAppBackground();
    } else if (state == AppLifecycleState.resumed) {
      a.onAppForeground();
      a.refreshMissing();
    }
  }
}
