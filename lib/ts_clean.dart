import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

// =====================================================================
//  FEATURE 4 - BROKEN / DISGUISED FILE FIXING (done live, no copy made)
//
//  Some downloaded videos are MPEG-TS streams glued together from many
//  small pieces, and every piece has a fake picture (junk bytes) in
//  front of it. Players get confused by the junk in the middle.
//
//  Our fix: a tiny web server INSIDE the app (only reachable from this
//  phone) reads the original file and hands the player the same video
//  with the junk skipped. Nothing is written to disk and the original
//  file is never changed.
// =====================================================================

// A "good" piece of the file: bytes [orig, orig+len) of the original file
// land at [clean, clean+len) of the cleaned stream.
class _Seg {
  final int clean, orig, len;
  _Seg(this.clean, this.orig, this.len);
}

// Scans a file and returns a flat list: [cleanTotal, clean,orig,len, ...].
// Returns [] if the file is not an MPEG-TS stream.
// Runs in a background isolate so the screen never freezes.
List<int> buildTsMap(String path) {
  final raf = File(path).openSync();
  try {
    final len = raf.lengthSync();
    var buf = Uint8List(0);
    var bufStart = 0;

    int at(int p) {
      if (p < 0 || p >= len) return -1;
      if (p < bufStart || p >= bufStart + buf.length) {
        raf.setPositionSync(p);
        buf = raf.readSync(1 << 20); // read 1 MB at a time
        bufStart = p;
        if (buf.isEmpty) return -1;
      }
      return buf[p - bufStart];
    }

    // MPEG-TS = a 0x47 marker byte every 188 bytes.
    bool synced(int p) =>
        at(p) == 0x47 && at(p + 188) == 0x47 && at(p + 376) == 0x47;

    var pos = 0;
    while (pos < 8192 && !synced(pos)) {
      pos++;
    }
    if (pos >= 8192) return []; // not a TS file

    final out = <int>[0];
    var clean = 0;
    var segStart = pos;
    while (pos < len) {
      if (at(pos) == 0x47) {
        pos += 188;
        continue;
      }
      // Marker missing = junk starts here. Save the good piece so far...
      if (pos > segStart) {
        out.addAll([clean, segStart, pos - segStart]);
        clean += pos - segStart;
      }
      // ...then skip forward until the markers line up again.
      var j = pos;
      while (j < len && !synced(j)) {
        j++;
      }
      if (j >= len) {
        segStart = len;
        pos = len;
        break;
      }
      segStart = j;
      pos = j;
    }
    final end = math.min(pos, len);
    final good = ((end - segStart) ~/ 188) * 188;
    if (good > 0) {
      out.addAll([clean, segStart, good]);
      clean += good;
    }
    out[0] = clean;
    return out;
  } finally {
    raf.closeSync();
  }
}

// Quick check (reads only 4 KB): is this file a TS stream pretending to
// be something else (or a TS stream with junk in front)?
Future<bool> needsTsMode(String path) async {
  try {
    final raf = await File(path).open();
    final b = await raf.read(8192 + 564);
    await raf.close();
    if (b.length > 8 && String.fromCharCodes(b.sublist(4, 8)) == 'ftyp') {
      return false; // a real MP4/MOV -> play normally
    }
    for (var i = 0; i < 8192 && i + 564 < b.length; i++) {
      if (b[i] == 0x47 &&
          b[i + 188] == 0x47 &&
          b[i + 376] == 0x47 &&
          b[i + 564] == 0x47) {
        return true;
      }
    }
    return false;
  } catch (_) {
    return false; // web URL or unreadable -> play normally
  }
}

class _Entry {
  final String path;
  int total = 0;
  List<_Seg> segs = [];
  Future<void>? ready;
  _Entry(this.path);
}

class TsCleanServer {
  HttpServer? _server;
  final Map<int, _Entry> _entries = {};
  final Map<String, int> _ids = {};

  // Gives back a local web address that serves the cleaned video.
  Future<String> urlFor(String path) async {
    if (_server == null) {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s.listen(_handle);
      _server = s;
    }
    final id = _ids.putIfAbsent(path, () => _ids.length);
    _entries.putIfAbsent(id, () => _Entry(path));
    return 'http://127.0.0.1:${_server!.port}/f/$id/clean.ts';
  }

  Future<void> close() async => _server?.close(force: true);

  Future<void> _load(_Entry e) async {
    final p = e.path;
    final flat = await Isolate.run(() => buildTsMap(p));
    if (flat.isEmpty) {
      final l = await File(p).length();
      e.total = l;
      e.segs = [_Seg(0, 0, l)];
    } else {
      e.total = flat[0];
      final s = <_Seg>[];
      for (var i = 1; i + 2 < flat.length; i += 3) {
        s.add(_Seg(flat[i], flat[i + 1], flat[i + 2]));
      }
      e.segs = s;
    }
  }

  _Seg _segFor(List<_Seg> s, int off) {
    var lo = 0, hi = s.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (s[mid].clean <= off) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return s[lo];
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    RandomAccessFile? raf;
    try {
      final e = _entries[int.parse(req.uri.pathSegments[1])]!;
      e.ready ??= _load(e);
      await e.ready;
      final total = e.total;
      if (total <= 0) {
        res.statusCode = 404;
        await res.close();
        return;
      }

      var start = 0, end = total - 1;
      final range = req.headers.value('range');
      if (range != null) {
        final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
        if (m != null) {
          final a = m[1]!, b = m[2]!;
          if (a.isNotEmpty) start = int.parse(a);
          if (a.isNotEmpty && b.isNotEmpty) end = int.parse(b);
          if (a.isEmpty && b.isNotEmpty) start = total - int.parse(b);
          if (end > total - 1) end = total - 1;
          if (start < 0 || start > end) {
            res.statusCode = 416;
            res.headers.set('Content-Range', 'bytes */$total');
            await res.close();
            return;
          }
          res.statusCode = 206;
          res.headers.set('Content-Range', 'bytes $start-$end/$total');
        }
      }
      res.headers.set('Accept-Ranges', 'bytes');
      res.headers.contentType = ContentType('video', 'mp2t');
      res.contentLength = end - start + 1;
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }

      raf = await File(e.path).open();
      var cur = start;
      while (cur <= end) {
        final seg = _segFor(e.segs, cur);
        final inSeg = cur - seg.clean;
        final n = math.min(math.min(seg.len - inSeg, end - cur + 1), 1 << 20);
        await raf.setPosition(seg.orig + inSeg);
        res.add(await raf.read(n));
        await res.flush();
        cur += n;
      }
      await res.close();
    } catch (_) {
      // The player closed the connection (e.g. while seeking). Normal.
      try {
        await res.close();
      } catch (_) {}
    } finally {
      await raf?.close();
    }
  }
}

