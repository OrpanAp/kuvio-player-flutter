import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'library.dart';
import 'main.dart';
import 'ui.dart' show hueColor, kAccent;

// =====================================================================
//  Thumbnails (videos) and cover art (music)
//  The pictures are made by the Android side (MainActivity.kt), saved in
//  the phone cache, and remembered here while the app runs.
// =====================================================================
class Thumbs {
  static const MethodChannel _ch = MethodChannel('my_player/system');
  static final Map<String, Future<Uint8List?>> _mem = {};

  static Future<Uint8List?> _get(String kind, String path, int w) {
    final key = '$kind|$w|$path';
    final hit = _mem.remove(key);
    if (hit != null) {
      _mem[key] = hit; // most recently used goes last
      return hit;
    }
    final f = _load(kind, path, w);
    _mem[key] = f;
    if (_mem.length > 300) _mem.remove(_mem.keys.first);
    return f;
  }

  // Pictures are made only when the phone is not busy: not while a video
  // is playing and not while the library is being scanned.
  static bool get _busy {
    if (app.scanning) return true;
    final it = app.currentItem;
    return it != null && !it.isAudio && app.player.state.playing;
  }

  static Future<void> _idle() async {
    while (_busy) {
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  static Future<Uint8List?> _load(String kind, String path, int w) async {
    try {
      await _idle();
      final native = await _ch
          .invokeMethod<Uint8List>(kind == 'v' ? 'thumb' : 'audioArt', [path, w])
          .timeout(const Duration(seconds: 15), onTimeout: () => null);
      if (native != null || kind != 'v') return native;
      // Android could not read a picture from this video (for example .mkv or
      // 10-bit files). Backup: ask the same video engine the player uses.
      final shot = await _MpvShot.grab(path);
      if (shot == null) return null;
      return await _ch.invokeMethod<Uint8List>('thumbStore', [path, w, shot]);
    } catch (_) {
      return null; // Android part not installed: the generated look is used
    }
  }

  // One size for every video picture, so a file is only worked on once.
  static Future<Uint8List?> video(String path, {int width = 480}) =>
      _get('v', path, 480);

  // Cover picture of a song, or null if there is none.
  static Future<Uint8List?> art(String path, {int width = 400}) =>
      _get('a', path, width <= 300 ? 300 : 600);
}

// Backup thumbnail maker: opens the video paused, jumps to 10% and takes a
// screenshot. One video at a time, using one hidden player that is reused.
class _MpvShot {
  static Player? _p;
  static VideoController? _c;
  static Future<void> _tail = Future<void>.value();

  static Future<Uint8List?> grab(String path) {
    final done = Completer<Uint8List?>();
    _tail = _tail.then((_) async {
      try {
        await Thumbs._idle();
        done.complete(await _grab(path));
      } catch (_) {
        if (!done.isCompleted) done.complete(null);
      } finally {
        await release();
      }
    });
    return done.future;
  }

  static Future<Uint8List?> _grab(String path) async {
    final name = path.split('/').last;
    var p = _p;
    if (p == null) {
      p = Player(
          configuration: const PlayerConfiguration(logLevel: MPVLogLevel.error));
      _c = VideoController(p); // gives the hidden player a picture to capture
      _p = p;
    }
    debugPrint('KuvioThumb: backup start $name');
    await p.stop();
    await p.open(Media(path), play: false);
    // wait (max 8 seconds) until the video knows its length
    final t0 = DateTime.now();
    while (p.state.duration == Duration.zero &&
        DateTime.now().difference(t0) < const Duration(seconds: 8)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final dur = p.state.duration;
    if (dur == Duration.zero) {
      debugPrint('KuvioThumb: backup could not open $name');
      return null;
    }
    await p.seek(Duration(milliseconds: (dur.inMilliseconds * 0.10).round()));
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        final b = await p.screenshot(format: 'image/jpeg');
        if (b != null && b.isNotEmpty) {
          debugPrint('KuvioThumb: backup ok $name (${b.length} bytes)');
          return b;
        }
      } catch (e) {
        debugPrint('KuvioThumb: screenshot error for $name: $e');
      }
    }
    debugPrint('KuvioThumb: backup gave no picture for $name');
    return null;
  }

  static Future<void> release() async {
    try {
      await _p?.stop(); // frees the video decoder for the real player
    } catch (_) {}
  }
}

// The video picture only. Fades in over whatever is behind it.
class ThumbImage extends StatelessWidget {
  const ThumbImage({super.key, required this.item, this.width = 480});
  final MediaItem item;
  final int width;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: Thumbs.video(item.path, width: width),
      builder: (context, snap) {
        final b = snap.data;
        return AnimatedOpacity(
          opacity: b == null ? 0 : 1,
          duration: const Duration(milliseconds: 220),
          child: b == null
              ? const SizedBox.expand()
              : Image.memory(b,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium),
        );
      },
    );
  }
}

// ---- Video thumbnail with a play look while loading, a progress line
// ---- (how much you watched) and an optional small badge (episode number).
class VideoThumb extends StatelessWidget {
  const VideoThumb({
    super.key,
    required this.item,
    this.width = 96,
    this.height = 54,
    this.radius = 10,
    this.badge,
    this.playing = false,
    this.showProgress = true,
  });
  final MediaItem item;
  final double width, height, radius;
  final String? badge;
  final bool playing, showProgress;

  @override
  Widget build(BuildContext context) {
    final e = showProgress ? app.store.entry(item.path) : null;
    final frac = (e != null && e.durMs > 0)
        ? (e.posMs / e.durMs).clamp(0.0, 1.0).toDouble()
        : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [hueColor(item.key, 0.34), hueColor(item.key, 0.12, 45)],
                ),
              ),
              child: Center(
                child: Icon(Icons.play_arrow_rounded,
                    size: math.min(width, height) * 0.5,
                    color: Colors.white.withAlpha(110)),
              ),
            ),
            ThumbImage(item: item, width: (width * 3).round().clamp(160, 720)),
            if (playing)
              Container(
                color: Colors.black.withAlpha(150),
                child: const Icon(Icons.graphic_eq_rounded, color: kAccent),
              ),
            if (badge != null)
              Positioned(
                left: 4,
                top: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.black.withAlpha(170),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(badge!,
                      style: const TextStyle(
                          fontSize: 10, fontWeight: FontWeight.w700)),
                ),
              ),
            if (frac > 0.01 && frac < 0.98)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: frac,
                  minHeight: 3,
                  backgroundColor: Colors.black.withAlpha(120),
                  color: kAccent,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---- Music icon: the real cover if there is one, otherwise a
// ---- premium generated cover (two-tone colour, rings, soft light).
class MusicArt extends StatelessWidget {
  const MusicArt({
    super.key,
    required this.item,
    this.size = 48,
    this.radius = 12,
    this.playing = false,
  });
  final MediaItem item;
  final double size, radius;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    // songs of one album share a colour
    final seed = item.folder.isEmpty ? item.key : item.folder;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(90),
            blurRadius: size * 0.18,
            offset: Offset(0, size * 0.06),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white.withAlpha(30)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _PremiumArt(seed: seed),
            FutureBuilder<Uint8List?>(
              future: Thumbs.art(item.path,
                  width: (size * 3).round().clamp(160, 800)),
              builder: (context, snap) {
                final b = snap.data;
                return AnimatedOpacity(
                  opacity: b == null ? 0 : 1,
                  duration: const Duration(milliseconds: 220),
                  child: b == null
                      ? const SizedBox.expand()
                      : Image.memory(b,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          filterQuality: FilterQuality.medium),
                );
              },
            ),
            if (playing)
              Container(
                color: Colors.black.withAlpha(140),
                child: Icon(Icons.graphic_eq_rounded,
                    color: kAccent, size: size * 0.5),
              ),
          ],
        ),
      ),
    );
  }
}

class _PremiumArt extends StatelessWidget {
  const _PremiumArt({required this.seed});
  final String seed;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final s = box.biggest.shortestSide;
      return Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [hueColor(seed, 0.46), hueColor(seed, 0.14, 55)],
              ),
            ),
          ),
          CustomPaint(painter: _ArtPainter()),
          Center(
            child: Icon(
              Icons.music_note_rounded,
              size: s * 0.46,
              color: Colors.white.withAlpha(235),
              shadows: [
                Shadow(
                  color: Colors.black.withAlpha(110),
                  blurRadius: s * 0.12,
                  offset: Offset(0, s * 0.04),
                ),
              ],
            ),
          ),
        ],
      );
    });
  }
}

// Thin rings (like a record) and a soft light from the top-left corner.
class _ArtPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final m = size.shortestSide;
    final center = Offset(size.width / 2, size.height / 2);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(0.6, m * 0.012)
      ..color = Colors.white.withAlpha(24);
    for (final f in const [0.26, 0.36, 0.46, 0.56]) {
      canvas.drawCircle(center, m * f, ring);
    }
    final rect = Offset.zero & size;
    final gloss = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.7, -0.8),
        radius: 0.9,
        colors: [Colors.white.withAlpha(70), Colors.white.withAlpha(0)],
      ).createShader(rect);
    canvas.drawRect(rect, gloss);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// One call for "the right picture for this file": a song gets its cover,
// a video gets its thumbnail. [square] makes videos square too.
class ItemThumb extends StatelessWidget {
  const ItemThumb({
    super.key,
    required this.item,
    this.height = 44,
    this.square = false,
    this.playing = false,
  });
  final MediaItem item;
  final double height;
  final bool square, playing;

  @override
  Widget build(BuildContext context) {
    if (item.isAudio) {
      return MusicArt(item: item, size: height, radius: height * 0.26, playing: playing);
    }
    return VideoThumb(
      item: item,
      width: square ? height : height * 16 / 9,
      height: height,
      radius: height * 0.2,
      playing: playing,
      showProgress: !square,
    );
  }
}
