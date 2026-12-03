import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

// =====================================================================
//  Remembers where you stopped in each video.
//  Stored as a small JSON file in the app's private storage:
//     <app files>/resume_cache.json
//  It is only read/written by this app and removed together with the app.
// =====================================================================
class ResumeEntry {
  final int posMs;
  final int durMs;
  final int size; // file size in bytes, to notice a replaced file
  final int updatedMs;
  const ResumeEntry(this.posMs, this.durMs, this.size, this.updatedMs);

  Map<String, dynamic> toJson() =>
      {'pos': posMs, 'dur': durMs, 'size': size, 'updated': updatedMs};

  static ResumeEntry? fromJson(dynamic j) {
    if (j is! Map) return null;
    final p = j['pos'], d = j['dur'], s = j['size'], u = j['updated'];
    if (p is! int || d is! int) return null;
    return ResumeEntry(p, d, s is int ? s : 0, u is int ? u : 0);
  }
}

class ResumeStore {
  static const _minSave = Duration(seconds: 5); // ignore the first seconds
  static const _minLength = Duration(seconds: 30); // ignore tiny clips
  static const _endMargin = Duration(seconds: 10); // "finished" window
  static const _maxEntries = 500;

  final Map<String, ResumeEntry> _m = {};
  String? lastPath; // the video played most recently
  File? _file;
  Timer? _debounce;
  bool _writing = false;
  bool _again = false;

  // ---- load ----
  Future<void> load() async {
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}/resume_cache.json');
      if (!await _file!.exists()) return;
      final j = jsonDecode(await _file!.readAsString());
      if (j is! Map) return;
      lastPath = j['last'] is String ? j['last'] as String : null;
      final items = j['items'];
      if (items is Map) {
        items.forEach((k, v) {
          final e = ResumeEntry.fromJson(v);
          if (k is String && e != null) _m[k] = e;
        });
      }
    } catch (_) {
      // damaged file: start clean instead of crashing
      _m.clear();
      lastPath = null;
    }
  }

  // ---- read ----
  ResumeEntry? entry(String path) => _m[path];

  // Where to continue this file, or null to start from the beginning.
  Duration? resumeFor(String path) {
    final e = _m[path];
    if (e == null) return null;
    // the file was replaced by a different one -> forget the old position
    try {
      if (e.size > 0 && File(path).lengthSync() != e.size) {
        _m.remove(path);
        _scheduleWrite();
        return null;
      }
    } catch (_) {
      return null; // file not readable right now; keep the data
    }
    final pos = Duration(milliseconds: e.posMs);
    final dur = Duration(milliseconds: e.durMs);
    if (pos < _minSave || pos > dur - _endMargin) return null;
    return pos;
  }

  // the video you touched most recently that still has a saved position
  String? latestPath(bool Function(String path) exists) {
    String? best;
    var bestMs = -1;
    _m.forEach((k, v) {
      if (v.updatedMs > bestMs && exists(k)) {
        best = k;
        bestMs = v.updatedMs;
      }
    });
    return best;
  }

  void remove(String path) {
    if (_m.remove(path) != null) _scheduleWrite();
  }

  // ---- write ----
  void setLast(String path) {
    if (lastPath == path) return;
    lastPath = path;
    _scheduleWrite();
  }

  void update(String path, Duration pos, Duration dur) {
    if (dur < _minLength) return;
    lastPath = path;
    if (pos >= dur - _endMargin) {
      // watched to the end: next time start from the beginning
      if (_m.remove(path) != null) _scheduleWrite();
      return;
    }
    if (pos < _minSave) return; // do not erase a good position by restarting
    var size = 0;
    try {
      size = File(path).lengthSync();
    } catch (_) {}
    _m[path] = ResumeEntry(pos.inMilliseconds, dur.inMilliseconds, size,
        DateTime.now().millisecondsSinceEpoch);
    if (_m.length > _maxEntries) {
      final old = _m.entries.toList()
        ..sort((a, b) => a.value.updatedMs.compareTo(b.value.updatedMs));
      for (final o in old.take(_m.length - _maxEntries)) {
        _m.remove(o.key);
      }
    }
    _scheduleWrite();
  }

  // Forget every video whose file is gone. Called at startup and whenever the
  // app returns to the screen, so a deleted file never leaves saved data behind.
  Future<int> pruneMissing() async {
    var removed = 0;
    for (final p in _m.keys.toList()) {
      try {
        if (!await File(p).exists()) {
          _m.remove(p);
          removed++;
        }
      } catch (_) {}
    }
    final last = lastPath;
    if (last != null) {
      try {
        if (!await File(last).exists()) lastPath = null;
      } catch (_) {}
    }
    if (removed > 0) await flush();
    return removed;
  }

  // After a scan: forget videos that are gone (or were replaced).
  // [found] = every file the scan just discovered.
  Future<int> prune(Set<String> found) async {
    var removed = 0;
    for (final p in _m.keys.toList()) {
      final e = _m[p]!;
      var keep = true;
      try {
        final f = File(p);
        // files outside the scan (e.g. added with "Add files") must still exist
        if (!found.contains(p) && !await f.exists()) {
          keep = false;
        } else if (e.size > 0 && await f.length() != e.size) {
          keep = false;
        }
      } catch (_) {
        keep = false;
      }
      if (!keep) {
        _m.remove(p);
        removed++;
      }
    }
    if (lastPath != null && !_m.containsKey(lastPath)) lastPath = null;
    if (removed > 0) await flush();
    return removed;
  }

  // ---- saving to the file (safe: write a temp file, then swap) ----
  void _scheduleWrite() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 800), flush);
  }

  Future<void> flush() async {
    _debounce?.cancel();
    final f = _file;
    if (f == null) return;
    if (_writing) {
      _again = true;
      return;
    }
    _writing = true;
    try {
      do {
        _again = false;
        final data = jsonEncode({
          'version': 1,
          'last': lastPath,
          'items': _m.map((k, v) => MapEntry(k, v.toJson())),
        });
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(data, flush: true);
        await tmp.rename(f.path);
      } while (_again);
    } catch (_) {
      // storage problem: playback must never break because of this
    } finally {
      _writing = false;
    }
  }
}
