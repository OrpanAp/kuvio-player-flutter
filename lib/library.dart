import 'dart:io';
import 'dart:math' as math;
import 'package:permission_handler/permission_handler.dart';

// =====================================================================
//  File types, phone-wide scanning, permission
// =====================================================================
const audioExt = {'mp3', 'aac', 'flac', 'wav', 'ogg', 'opus', 'm4a', 'wma'};
bool isAudio(String path) =>
    audioExt.contains(path.split('.').last.toLowerCase());

const videoExt = {
  'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'wmv', 'm4v', 'ts', 'm2ts',
  '3gp', 'mpg', 'mpeg', 'ogv', 'vob', 'mts',
};


// Scans the WHOLE phone (internal storage + SD card) for audio/video.
// Runs in a background isolate so the screen never freezes.
List<String> scanAllStorage() {
  final roots = <String>[];
  if (Directory('/storage/emulated/0').existsSync()) {
    roots.add('/storage/emulated/0');
  }
  try {
    for (final e in Directory('/storage').listSync(followLinks: false)) {
      final n = e.path.split('/').last;
      if (e is Directory && n != 'emulated' && n != 'self') roots.add(e.path);
    }
  } catch (_) {} // SD card / USB drives, if present

  final out = <String>[];
  void walk(Directory d, int depth) {
    if (depth > 10) return;
    List<FileSystemEntity> items;
    try {
      items = d.listSync(followLinks: false);
    } catch (_) {
      return; // folder we may not read
    }
    for (final e in items) {
      final name = e.path.split('/').last;
      if (name.startsWith('.')) continue; // hidden stuff
      if (e is Directory) {
        if (depth == 0 && name == 'Android') continue; // other apps' data
        walk(e, depth + 1);
      } else if (e is File) {
        final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
        if (videoExt.contains(ext)) {
          out.add(e.path);
        } else if (audioExt.contains(ext)) {
          // skip tiny audio files (ringtones, notification sounds)
          try {
            if (e.lengthSync() >= 150 * 1024) out.add(e.path);
          } catch (_) {}
        }
      }
    }
  }

  for (final r in roots) {
    walk(Directory(r), 0);
  }
  return out;
}

// Android needs your permission before an app may list your media files.
String permInfo = ''; // what Android answered, shown on screen for debugging

Future<bool> ensureMediaPermission() async {
  if (!Platform.isAndroid) return true;
  final r = await [Permission.videos, Permission.audio, Permission.storage]
      .request();
  permInfo = r.entries
      .map((e) => '${e.key.toString().split('.').last}: ${e.value.name}')
      .join(', ');
  return r.values.any((s) => s.isGranted || s.isLimited);
}

// ---- Feature 13: "natural" sort so Episode 2 comes before Episode 10 ----
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+|\D+)');
  final pa = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final pb = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final nx = int.tryParse(pa[i]), ny = int.tryParse(pb[i]);
    final c = (nx != null && ny != null)
        ? nx.compareTo(ny)
        : pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}


// =====================================================================
//  NAME-BASED LIBRARY: read the file name -> title, season, episode
//  so "Avengers Endgame", "The Avengers (2012)" ... land in ONE collection
//  and "Show S01E02" files are ordered by season and episode.
// =====================================================================

enum SortMode { auto, nameAsc, nameDesc }

final _tech = RegExp(
  r'\b(?:[xh]\.?26[45]|ddp?\d(?:\.\d)?|aac\d?(?:\.\d)?|\d{3,4}p|web[- ]?dl|web[- ]?rip|blu[- ]?ray|br[- ]?rip|bd[- ]?rip|dvd[- ]?rip|hdtv|remux|hevc|10bit|8bit|hdr10?|uhd|4k)\b',
  caseSensitive: false,
);
const _junk = {
  'bluray', 'web', 'dvd', 'dvdrip', 'avc', 'ac3', 'dts', 'proper', 'repack',
  'extended', 'unrated', 'dubbed', 'subbed', 'subdub', 'dub', 'sub', 'eng',
  'english', 'multi', 'dual', 'audio', 'anime', 'yify', 'yts', 'rarbg',
  'ettv', 'anichi', 'hindi', 'esub', 'esubs', 'amzn', 'nf', 'hmax',
  'complete',
};
const _weak = {
  'my', 'our', 'your', 'his', 'her', 'new', 'old', 'one', 'two', 'big',
  'little', 'great', 'mr', 'mrs', 'dr',
};
const _articles = {'the', 'a', 'an'};

class MediaItem {
  final String path, fileName, title, key;
  final bool isAudio, isEpisode;
  final int? season, number, year;

  const MediaItem({
    required this.path,
    required this.fileName,
    required this.title,
    required this.key,
    required this.isAudio,
    required this.isEpisode,
    this.season,
    this.number,
    this.year,
  });

  String get folder {
    final p = path.split('/');
    return p.length > 1 ? p[p.length - 2] : '';
  }

  String get folderPath {
    final i = path.lastIndexOf('/');
    return i > 0 ? path.substring(0, i) : '';
  }

  // Title without a leading "The/A/An" -> used for alphabetical order.
  String get sortTitle {
    final t = title.toLowerCase();
    for (final a in const ['the ', 'a ', 'an ']) {
      if (t.startsWith(a) && t.length > a.length) return t.substring(a.length);
    }
    return t;
  }

  // Full name, used in flat lists and the mini player.
  String get displayTitle {
    if (isAudio) return title;
    if (isEpisode) {
      final n = (number ?? 0).toString().padLeft(2, '0');
      final s = season;
      return s != null
          ? '$title · S${s.toString().padLeft(2, '0')}E$n'
          : '$title · Ep $n';
    }
    final num = number != null ? ' $number' : '';
    final yr = year != null ? ' ($year)' : '';
    return '$title$num$yr';
  }

  // Short name, used inside a series/season section.
  String get episodeLabel => isEpisode ? 'Episode $number' : displayTitle;
}

String _cleanText(String s) {
  s = s.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), ' ');
  s = s.replaceAll('_', ' ');
  s = s.replaceAllMapped(RegExp(r'(?<=\w)\.(?=\w)'), (m) => ' ');
  s = s.replaceAll(_tech, ' ');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _stripJunk(String t) {
  final words = t.split(' ').where((w) {
    final k = w.toLowerCase().replaceAll(RegExp(r'^[-–—]+|[-–—]+$'), '');
    return !_junk.contains(k);
  }).toList();
  return words.join(' ').replaceAll(RegExp(r'[\s\-–—:,.]+$'), '').trim();
}

String _keyFor(String title) {
  var w = title.split(' ').where((x) => x.isNotEmpty).toList();
  if (w.length > 1 && _articles.contains(w[0].toLowerCase())) {
    w = w.sublist(1);
  }
  final norm = w
      .map((x) => x.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
      .where((x) => x.isNotEmpty)
      .toList();
  if (norm.isEmpty) return title.toLowerCase();
  final f = norm[0];
  if (f.length < 3 || _weak.contains(f) || int.tryParse(f) != null) {
    return norm.take(2).join(' ');
  }
  return f;
}

MediaItem parseItem(String path) {
  final parts = path.split('/');
  final fileName = parts.last;
  final dot = fileName.lastIndexOf('.');
  final base = dot > 0 ? fileName.substring(0, dot) : fileName;
  final parent = parts.length > 1 ? parts[parts.length - 2] : '';

  // ---- music: album = folder, track number from the start of the name
  if (isAudio(path)) {
    final tm = RegExp(r'^(\d{1,3})[\s._\-]+').firstMatch(base);
    var t = base.replaceAll('_', ' ');
    int? track;
    if (tm != null) {
      track = int.parse(tm[1]!);
      t = t.substring(tm.end);
    }
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    return MediaItem(
      path: path,
      fileName: fileName,
      title: t.isEmpty ? base : t,
      key: 'a:${parent.toLowerCase()}',
      isAudio: true,
      isEpisode: false,
      number: track,
    );
  }

  // ---- video
  int? year;
  final ym = RegExp(r'[\(\[]((?:19|20)\d{2})[\)\]]').firstMatch(base);
  if (ym != null) year = int.parse(ym[1]!);

  final s = _cleanText(base);
  int? season, number, cut;
  var isEp = false;

  final pats = [
    RegExp(r'\bS(\d{1,2})\s*E(\d{1,4})\b', caseSensitive: false),
    RegExp(r'\bSeason\s*(\d{1,2})\W{0,3}(?:Episode|Ep|E)\.?\s*(\d{1,4})\b',
        caseSensitive: false),
    RegExp(r'\b(\d{1,2})x(\d{2,3})\b', caseSensitive: false),
  ];
  for (final p in pats) {
    final m = p.firstMatch(s);
    if (m != null) {
      season = int.parse(m[1]!);
      number = int.parse(m[2]!);
      cut = m.start;
      isEp = true;
      break;
    }
  }
  if (!isEp) {
    final m = RegExp(r'\b(?:Episode|Ep|E)\.?\s*(\d{1,4})\b',
            caseSensitive: false)
        .firstMatch(s);
    final ms = RegExp(r'\bSeason\s*(\d{1,2})\b', caseSensitive: false)
        .firstMatch(s);
    if (m != null) {
      number = int.parse(m[1]!);
      isEp = true;
      cut = m.start;
      if (ms != null) {
        season = int.parse(ms[1]!);
        cut = math.min(m.start, ms.start);
      }
    }
  }
  if (!isEp) {
    // anime style: "Show Name - 12"
    final m = RegExp(r'\s-\s(\d{1,3})(?:v\d)?(?:\s|$)').firstMatch(s);
    if (m != null) {
      number = int.parse(m[1]!);
      isEp = true;
      cut = m.start;
    }
  }

  var title = cut != null ? s.substring(0, cut) : s;
  if (!isEp) {
    // movies: cut at the year, then read a sequel number ("Iron Man 2")
    final m = RegExp(r'\b(?:19|20)\d{2}\b').firstMatch(title);
    if (m != null && m.start > 0) {
      year ??= int.parse(m[0]!);
      title = title.substring(0, m.start);
    }
    title = title.trim();
    final m2 = RegExp(r'\b(?:Part|Pt|Vol|Volume)\.?\s*(\d{1,2})$|\s(\d{1,2})$',
            caseSensitive: false)
        .firstMatch(title);
    if (m2 != null && m2.start > 0) {
      number = int.parse((m2[1] ?? m2[2])!);
      title = title.substring(0, m2.start);
    }
  }
  title = _stripJunk(title);
  if (title.isEmpty) {
    title = _stripJunk(_cleanText(parent));
    if (title.isEmpty) title = base;
  }

  return MediaItem(
    path: path,
    fileName: fileName,
    title: title,
    key: _keyFor(title),
    isAudio: false,
    isEpisode: isEp,
    season: season,
    number: number,
    year: year,
  );
}

// ---- sorting: default = numbers (season, episode / sequel), then name ----
int compareItems(MediaItem a, MediaItem b, SortMode mode) {
  switch (mode) {
    case SortMode.nameAsc:
      return naturalCompare(
          a.displayTitle.toLowerCase(), b.displayTitle.toLowerCase());
    case SortMode.nameDesc:
      return -naturalCompare(
          a.displayTitle.toLowerCase(), b.displayTitle.toLowerCase());
    case SortMode.auto:
      if (a.isAudio && b.isAudio) {
        // songs: track number first, then name
        final c = (a.number ?? 9999).compareTo(b.number ?? 9999);
        if (c != 0) return c;
        return naturalCompare(a.fileName.toLowerCase(), b.fileName.toLowerCase());
      }
      var c = naturalCompare(a.sortTitle, b.sortTitle);
      if (c != 0) return c;
      c = (a.season ?? 0).compareTo(b.season ?? 0);
      if (c != 0) return c;
      c = (a.number ?? 0).compareTo(b.number ?? 0);
      if (c != 0) return c;
      c = (a.year ?? 0).compareTo(b.year ?? 0);
      if (c != 0) return c;
      return naturalCompare(a.fileName.toLowerCase(), b.fileName.toLowerCase());
  }
}

// ---- collections (= automatic playlists by name) ----
class Collection {
  final String key, name;
  final List<MediaItem> items;
  const Collection(this.key, this.name, this.items);
}

List<String> _toks(String t) {
  var w = t
      .split(' ')
      .where((x) => x.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').isNotEmpty)
      .toList();
  if (w.length > 1 && _articles.contains(w[0].toLowerCase())) {
    w = w.sublist(1);
  }
  return w;
}

// Name = the words every file has in common ("Avengers"), or the full
// title when all files are the same show.
String _collectionName(List<MediaItem> its) {
  final first = its.first;
  if (first.isAudio) return first.folder.isEmpty ? 'Music' : first.folder;
  final t0 = first.title.toLowerCase();
  if (its.every((i) => i.title.toLowerCase() == t0)) return first.title;
  final tl = its.map((i) => _toks(i.title)).toList();
  final shortest = tl.reduce((a, b) => a.length <= b.length ? a : b);
  final pref = <String>[];
  for (var i = 0; i < shortest.length; i++) {
    final w = shortest[i].toLowerCase();
    if (tl.every((t) => t[i].toLowerCase() == w)) {
      pref.add(shortest[i]);
    } else {
      break;
    }
  }
  return pref.isEmpty ? first.title : pref.join(' ');
}

List<Collection> groupItems(List<MediaItem> items, SortMode mode) {
  final map = <String, List<MediaItem>>{};
  for (final it in items) {
    (map[it.key] ??= []).add(it);
  }
  final out = <Collection>[];
  map.forEach((k, list) {
    list.sort((a, b) => compareItems(a, b, mode));
    out.add(Collection(k, _collectionName(list), list));
  });
  out.sort((a, b) =>
      naturalCompare(a.name.toLowerCase(), b.name.toLowerCase()));
  return mode == SortMode.nameDesc ? out.reversed.toList() : out;
}
