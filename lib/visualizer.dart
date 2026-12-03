import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'main.dart';
import 'prefs.dart';
import 'system.dart';

// =====================================================================
//  Music frequency curves.
//  The Android side measures the real music (32 pitch bands); this engine
//  smooths the numbers and the painters below draw them in 5 styles.
//  If the file's audio can't be analysed, a soft animation is shown instead.
// =====================================================================
class VizEngine extends ChangeNotifier with WidgetsBindingObserver {
  static const int n = 32;
  final List<double> levels = List<double>.filled(n, 0.0); // what is drawn
  bool approximate = false; // true = animation, not the real music

  Timer? _timer;
  int _users = 0;
  String? _path;
  String? _failedPath;
  bool _nativeMissing = false;
  bool _busy = false;
  int _misses = 0;
  DateTime _lastGood = DateTime.now();
  double _ref = 0.55; // auto gain so quiet and loud songs both fill the curves

  // every widget that shows curves calls attach() / detach()
  void attach() {
    _users++;
    if (_users == 1) {
      WidgetsBinding.instance.addObserver(this);
      _startTimer();
    }
  }

  void detach() {
    _users = math.max(0, _users - 1);
    if (_users == 0) {
      WidgetsBinding.instance.removeObserver(this);
      _timer?.cancel();
      _timer = null;
      _path = null;
      SystemControls.spectrumStop(); // stops the background analysis (saves power)
    }
  }

  void restartTimer() {
    if (_users > 0) _startTimer();
  }

  // nobody can see the curves while the app is hidden: stop everything
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_users == 0) return;
    if (state == AppLifecycleState.resumed) {
      _startTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _timer?.cancel();
      _timer = null;
      _path = null;
      SystemControls.spectrumStop();
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(uiPrefs.vizInterval, (_) => _tick());
  }

  Future<void> _tick() async {
    if (_busy) return;
    _busy = true;
    try {
      final it = app.currentItem;
      final playing = app.player.state.playing && it != null;
      List<double>? target;
      if (playing) {
        final posMs = app.player.state.position.inMilliseconds;
        if (!_nativeMissing && _failedPath != it.path) {
          if (_path != it.path) {
            _path = it.path;
            _misses = 0;
            _lastGood = DateTime.now();
            final ok = await SystemControls.spectrumStart(it.path, posMs);
            if (!ok) _nativeMissing = true;
          }
          final bytes = await SystemControls.spectrumGet(posMs);
          if (bytes != null && bytes.length == n) {
            _misses = 0;
            _lastGood = DateTime.now();
            approximate = false;
            target = [for (final b in bytes) b / 255.0];
          } else if (DateTime.now().difference(_lastGood) >
              const Duration(milliseconds: 1400)) {
            // not ready, or the position jumped (seek): start the analysis again
            _misses++;
            _lastGood = DateTime.now();
            if (_misses >= 4) {
              _failedPath = it.path; // this audio format can't be analysed
            } else {
              await SystemControls.spectrumStart(it.path, posMs);
            }
          }
        }
        if (target == null && (_nativeMissing || _failedPath == it.path)) {
          approximate = true;
          target = _soft(posMs);
        }
        if (target != null) target = _shape(target);
      }
      // smooth rise and fall
      var moved = false;
      for (var i = 0; i < n; i++) {
        final t = target == null ? 0.0 : target[i];
        final cur = levels[i];
        final next = t > cur ? cur + (t - cur) * 0.62 : cur + (t - cur) * 0.16;
        if ((next - cur).abs() > 0.002) moved = true;
        levels[i] = next < 0.004 ? 0.0 : next;
      }
      if (moved) notifyListeners();
    } catch (_) {
      // never let the curves disturb playback
    } finally {
      _busy = false;
    }
  }

  // automatic gain + a little contrast so peaks stand out
  List<double> _shape(List<double> v) {
    var peak = 0.0;
    for (final x in v) {
      if (x > peak) peak = x;
    }
    _ref = math.max(0.5, math.max(peak, _ref * 0.994));
    return [
      for (final x in v) math.pow((x / _ref).clamp(0.0, 1.0), 1.5).toDouble()
    ];
  }

  // soft, music-like movement (only used when the real analysis isn't possible)
  List<double> _soft(int posMs) {
    final t = posMs / 1000.0;
    return [
      for (var i = 0; i < n; i++)
        (0.34 +
                0.3 * math.sin(t * (1.7 + i * 0.13) + i * 0.9) *
                    math.sin(t * 0.8 + i * 0.4) +
                0.2 * math.sin(t * 3.1 + i * 1.7)) *
            (1.0 - i / (n * 1.6))
    ].map((e) => e.clamp(0.04, 1.0).toDouble()).toList();
  }
}

final VizEngine viz = VizEngine();

// ---------------------------------------------------------------------
//  Painter
// ---------------------------------------------------------------------
class VizPainter extends CustomPainter {
  final VizEngine engine;
  final int style;
  final List<Color> colors;
  final bool strip; // thin strip under the timeline (ring becomes a curve)
  VizPainter(this.engine, this.style, this.colors, {this.strip = false})
      : super(repaint: engine);

  Color _at(double t) {
    final p = t.clamp(0.0, 1.0) * (colors.length - 1);
    final i = p.floor().clamp(0, colors.length - 2);
    return Color.lerp(colors[i], colors[i + 1], p - i)!;
  }

  Shader _hGradient(Rect r, {int alpha = 255}) => ui.Gradient.linear(
        r.centerLeft,
        r.centerRight,
        [for (var i = 0; i < 6; i++) _at(i / 5).withAlpha(alpha)],
        [for (var i = 0; i < 6; i++) i / 5],
      );

  @override
  void paint(Canvas canvas, Size size) {
    final v = engine.levels;
    final n = v.length;
    final r = Offset.zero & size;
    switch (strip && style == 4 ? 0 : style) {
      case 0:
        _curve(canvas, size, v, r);
      case 1:
        _bars(canvas, size, v, r);
      case 2:
        _mirror(canvas, size, v, r);
      case 3:
        _dots(canvas, size, v, r);
      default:
        _ring(canvas, size, v, n);
    }
  }

  // smooth filled curve (Catmull-Rom through the 32 points)
  void _curve(Canvas c, Size s, List<double> v, Rect r) {
    final n = v.length;
    final pts = <Offset>[
      for (var i = 0; i < n; i++)
        Offset(i / (n - 1) * s.width, s.height - (v[i] * 0.92 + 0.02) * s.height)
    ];
    final path = Path()..moveTo(pts[0].dx, pts[0].dy);
    for (var i = 0; i < n - 1; i++) {
      final p0 = pts[math.max(0, i - 1)];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = pts[math.min(n - 1, i + 2)];
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    final fill = Path.from(path)
      ..lineTo(s.width, s.height)
      ..lineTo(0, s.height)
      ..close();
    c.drawPath(
      fill,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, s.height * 0.1),
          Offset(0, s.height),
          [Colors.white.withAlpha(70), Colors.white.withAlpha(0)],
        )
        ..blendMode = BlendMode.srcOver,
    );
    c.drawPath(
      fill,
      Paint()
        ..shader = _hGradient(r, alpha: 90)
        ..style = PaintingStyle.fill,
    );
    c.drawPath(
      path,
      Paint()
        ..shader = _hGradient(r, alpha: 70)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strip ? 5 : 9
        ..strokeJoin = StrokeJoin.round,
    );
    c.drawPath(
      path,
      Paint()
        ..shader = _hGradient(r)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strip ? 1.8 : 3
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void _bars(Canvas c, Size s, List<double> v, Rect r) {
    final n = v.length;
    final slot = s.width / n;
    final w = slot * 0.62;
    final paint = Paint()..shader = _hGradient(r);
    for (var i = 0; i < n; i++) {
      final h = math.max(2.0, v[i] * s.height * 0.94);
      final x = i * slot + (slot - w) / 2;
      c.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, s.height - h, w, h), Radius.circular(w / 2)),
        paint,
      );
    }
  }

  void _mirror(Canvas c, Size s, List<double> v, Rect r) {
    final n = v.length;
    final slot = s.width / n;
    final w = slot * 0.6;
    final mid = s.height / 2;
    final paint = Paint()..shader = _hGradient(r);
    for (var i = 0; i < n; i++) {
      final h = math.max(2.0, v[i] * s.height * 0.92);
      final x = i * slot + (slot - w) / 2;
      c.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, mid - h / 2, w, h), Radius.circular(w / 2)),
        paint,
      );
    }
  }

  void _dots(Canvas c, Size s, List<double> v, Rect r) {
    final n = v.length;
    final slot = s.width / n;
    final d = math.max(2.0, math.min(slot * 0.55, s.height / 7));
    final rows = math.max(2, (s.height / (d * 1.55)).floor());
    final paint = Paint()..shader = _hGradient(r);
    final off = Paint()..color = Colors.white.withAlpha(18);
    for (var i = 0; i < n; i++) {
      final lit = (v[i] * rows).round();
      final cx = i * slot + slot / 2;
      for (var k = 0; k < rows; k++) {
        final cy = s.height - d / 2 - k * (s.height - d) / math.max(1, rows - 1);
        final on = k < lit || k == 0;
        c.drawCircle(
          Offset(cx, cy),
          d / 2,
          on ? paint : off,
        );
      }
    }
  }

  void _ring(Canvas c, Size s, List<double> v, int n) {
    final center = s.center(Offset.zero);
    final base = math.min(s.width, s.height) * 0.22;
    final reach = math.min(s.width, s.height) * 0.26;
    final spokes = n * 2; // mirrored so the ring is symmetric
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(3, base * 0.07);
    for (var i = 0; i < spokes; i++) {
      final k = i < n ? i : spokes - 1 - i;
      final a = -math.pi / 2 + i / spokes * 2 * math.pi;
      final len = 4 + v[k] * reach;
      final p0 = center + Offset(math.cos(a), math.sin(a)) * base;
      final p1 = center + Offset(math.cos(a), math.sin(a)) * (base + len);
      paint.color = _at(k / (n - 1));
      c.drawLine(p0, p1, paint);
    }
    c.drawCircle(
      center,
      base - 6,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white.withAlpha(40),
    );
  }

  @override
  bool shouldRepaint(covariant VizPainter old) =>
      old.style != style || old.colors != colors || old.strip != strip;
}

// ---------------------------------------------------------------------
//  Widgets
// ---------------------------------------------------------------------

// thin strip under the timeline (video mode)
class VizStrip extends StatefulWidget {
  final double height;
  final bool active; // false while the controls are hidden (saves power)
  const VizStrip({super.key, required this.height, this.active = true});
  @override
  State<VizStrip> createState() => _VizStripState();
}

class _VizStripState extends State<VizStrip> {
  bool _on = false;

  void _sync() {
    if (widget.active && !_on) {
      _on = true;
      viz.attach();
    } else if (!widget.active && _on) {
      _on = false;
      viz.detach();
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant VizStrip old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    if (_on) viz.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final colors = uiPrefs.paletteColors();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          // tap the curves to switch to the next style
          onTap: () => uiPrefs.update(
              () => uiPrefs.vizStyle = (uiPrefs.vizStyle + 1) % kVizStyleNames.length),
          child: SizedBox(
            height: widget.height,
            width: double.infinity,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: RepaintBoundary(
                key: ValueKey('${uiPrefs.vizStyle}-${uiPrefs.vizPalette}-${uiPrefs.accent.toARGB32()}'),
                child: CustomPaint(
                  painter: VizPainter(viz, uiPrefs.vizStyle, colors, strip: true),
                  size: Size.infinite,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// covers the whole picture area in audio mode
class VizPanel extends StatefulWidget {
  const VizPanel({super.key});
  @override
  State<VizPanel> createState() => _VizPanelState();
}

class _VizPanelState extends State<VizPanel> {
  @override
  void initState() {
    super.initState();
    viz.attach();
  }

  @override
  void dispose() {
    viz.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final colors = uiPrefs.paletteColors();
        final it = app.currentItem;
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, 0.2),
                  radius: 1.1,
                  colors: [
                    colors[colors.length ~/ 2].withAlpha(60),
                    const Color(0xFF07070B),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 60, 16, 90),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                child: RepaintBoundary(
                  key: ValueKey('${uiPrefs.vizStyle}-${uiPrefs.vizPalette}-${uiPrefs.accent.toARGB32()}'),
                  child: CustomPaint(
                    painter: VizPainter(viz, uiPrefs.vizStyle, colors),
                    size: Size.infinite,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 100,
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      it == null
                          ? ''
                          : (it.isEpisode ? it.episodeLabel : it.displayTitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    if (viz.approximate)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('Animated curves for this file',
                            style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withAlpha(120))),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
