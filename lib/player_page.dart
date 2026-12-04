import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'prefs.dart';
import 'settings_ui.dart';
import 'visualizer.dart';

import 'library.dart';
import 'main.dart';
import 'system.dart';
import 'thumbs.dart';
import 'ui.dart';

// Volume scale used by the player: 0.0 - 1.0 is the phone's own volume,
// 1.0 - 3.0 keeps the phone at maximum and boosts the player gain (100% - 300%).
const double kMaxBoost = 3.0;

enum OrientationMode { auto, landscape, portrait }

String fmtDuration(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  final m = two(d.inMinutes.remainder(60));
  final s = two(d.inSeconds.remainder(60));
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

// =====================================================================
//  FULL PLAYER
//  Modes: windowed (portrait) / fullscreen (landscape) / floating (PiP)
//         / audio mode (video off).
//  Controls: -10s +10s, -5s +5s, prev/next, big seek bar, rotate, lock,
//            fit, gestures (double-tap, swipe, long-press 2x).
// =====================================================================
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  OrientationMode orient = OrientationMode.auto;
  bool locked = false;
  // Set by the fullscreen / back buttons: force an orientation only until the
  // phone is physically turned that way, then give control back to the sensor.
  bool _forced = false;
  StreamSubscription<bool>? _playSub;
  int _rot = 0; // display rotation; changing it rebuilds the video surface
  bool _forceLandscape = false;
  bool controlsVisible = true;
  Timer? _hide;

  bool _lastLandscape = false;
  bool _isLandscape = false;
  bool? _lastAutoPip;
  Size _area = const Size(400, 225);

  double _vol = 0.5, _bright = 0.5;

  // centre pop-up (volume / brightness / seek / messages)
  IconData _indIcon = Icons.info_outline_rounded;
  String? _indText;
  double? _indValue;
  Timer? _indTimer;

  // "+10s / -10s" flash on double tap
  String? _flash;
  Alignment _flashAlign = Alignment.center;
  Timer? _flashTimer;

  // gesture state
  Offset _tapPos = Offset.zero;
  int _dragKind = 0; // 0 none, 1 seek, 2 brightness, 3 volume
  double _hdx = 0, _vAccum = 0, _levelStart = 0;
  Duration _seekStart = Duration.zero, _seekTarget = Duration.zero;
  bool _boosting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemControls.onPhysicalOrientation = _onPhysical;
    SystemControls.watchOrientation(true);
    SystemControls.onPipAction = _onPipAction;
    SystemControls.setPipPlaying(app.player.state.playing);
    _playSub = app.player.stream.playing.listen(SystemControls.setPipPlaying);
    _syncRotation();
    _loadLevels();
    _allowBoost();
    _applyOrientation();
    _scheduleHide();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemControls.onPhysicalOrientation = null;
    SystemControls.onPipAction = null;
    _playSub?.cancel();
    SystemControls.watchOrientation(false);
    _hide?.cancel();
    _indTimer?.cancel();
    _flashTimer?.cancel();
    SystemControls.setAutoPip(false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pref('auto');
    super.dispose();
  }

  Future<void> _loadLevels() async {
    final v = await SystemControls.getVolume();
    final b = await SystemControls.getBrightness();
    if (!mounted) return;
    final pv = app.player.state.volume / 100; // > 1.0 means boosted
    _vol = (pv > 1.0 ? pv : (v ?? pv)).clamp(0.0, kMaxBoost).toDouble();
    _bright = b ?? 0.5;
  }

  // ---------- orientation ----------
  // Ask Android directly for the orientation (so BOTH landscape sides work);
  // fall back to Flutter's own call if the native part is missing.
  void _pref(String mode) {
    SystemControls.setOrientation(mode).then((ok) {
      if (ok) return;
      SystemChrome.setPreferredOrientations(switch (mode) {
        'landscape' => [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        'portrait' => [DeviceOrientation.portraitUp],
        _ => DeviceOrientation.values,
      });
    });
  }

  void _applyOrientation() {
    if (_forced && orient == OrientationMode.auto) {
      _pref(_forceLandscape ? 'landscape' : 'portrait');
      return;
    }
    _pref(switch (orient) {
      OrientationMode.auto => 'auto',
      OrientationMode.landscape => 'landscape',
      OrientationMode.portrait => 'portrait',
    });
  }

  String _orientLabel() => switch (orient) {
        OrientationMode.auto => 'Auto-rotate',
        OrientationMode.landscape => 'Landscape (locked)',
        OrientationMode.portrait => 'Portrait (locked)',
      };

  // The phone was physically turned. If it now matches what the button forced,
  // release the force so normal auto-rotate takes over again.
  void _onPhysical(String bucket) {
    if (!_forced || !mounted) return;
    if ((bucket == 'landscape') == _forceLandscape) {
      _forced = false;
      _applyOrientation();
    }
  }

  // buttons of the floating window
  void _onPipAction(String code) {
    switch (code) {
      case 'back':
        _seekBy(-10);
      case 'fwd':
        _seekBy(10);
      case 'toggle':
        app.player.playOrPause();
    }
  }

  void _forceTo(bool landscape) {
    _forced = true;
    _forceLandscape = landscape;
    _applyOrientation();
  }

  void _cycleOrientation() {
    _forced = false;
    setState(() {
      orient = switch (orient) {
        OrientationMode.auto => OrientationMode.landscape,
        OrientationMode.landscape => OrientationMode.portrait,
        OrientationMode.portrait => OrientationMode.auto,
      };
    });
    _applyOrientation();
    _showIndicator(Icons.screen_rotation_rounded, 'Rotation: ${_orientLabel()}');
    _scheduleHide();
  }

  // Fullscreen button: landscape <-> portrait
  void _toggleFullscreen() {
    if (orient != OrientationMode.auto) {
      // user chose a manual lock: the button just flips between the two locks
      setState(() => orient =
          _isLandscape ? OrientationMode.portrait : OrientationMode.landscape);
      _applyOrientation();
    } else {
      _forceTo(!_isLandscape);
    }
    _scheduleHide();
  }

  void _onBack() {
    if (_isLandscape) {
      if (orient == OrientationMode.auto) {
        _forceTo(false);
      } else {
        setState(() => orient = OrientationMode.portrait);
        _applyOrientation();
      }
    } else {
      Navigator.of(context).pop();
    }
  }

  // Hide status/navigation bars in landscape, show them in portrait.
  // Android can bring the bars back when the screen turns 180 degrees
  // (landscape-left <-> landscape-right) WITHOUT our "landscape" flag
  // changing, so we re-apply the mode on every rotation, not only on change.
  void _applySystemUi() {
    if (!mounted) return;
    SystemChrome.setEnabledSystemUIMode(
      _isLandscape ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  @override
  void didChangeMetrics() {
    // after the rotation animation has settled
    WidgetsBinding.instance.addPostFrameCallback((_) => _applySystemUi());
    Future.delayed(const Duration(milliseconds: 350), _applySystemUi);
    Future.delayed(const Duration(milliseconds: 250), _syncRotation);
  }

  // Landscape-left <-> landscape-right is a 180 degree turn that Flutter does
  // not treat as a size change, so the video texture keeps its old rotation
  // (upside-down picture). A new key forces a fresh video surface.
  Future<void> _syncRotation() async {
    final r = await SystemControls.getRotation();
    if (!mounted || r == null || r == _rot) return;
    setState(() => _rot = r);
  }

  void _syncUi(bool landscape) {
    if (landscape != _lastLandscape) {
      _lastLandscape = landscape;
      WidgetsBinding.instance.addPostFrameCallback((_) => _applySystemUi());
    }
  }

  // Floating window only makes sense for video, not audio.
  void _syncAutoPip(bool videoShown) {
    if (_lastAutoPip != videoShown) {
      _lastAutoPip = videoShown;
      SystemControls.setAutoPip(videoShown);
    }
  }

  // ---------- show / hide controls ----------
  void _show() {
    setState(() => controlsVisible = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && app.player.state.playing) {
        setState(() => controlsVisible = false);
      }
    });
  }

  void _toggle() {
    if (controlsVisible) {
      setState(() => controlsVisible = false);
    } else {
      _show();
    }
  }

  // ---------- small helpers ----------
  void _showIndicator(IconData icon, String text, {double? value}) {
    _indTimer?.cancel();
    setState(() {
      _indIcon = icon;
      _indText = text;
      _indValue = value;
    });
    _indTimer = Timer(const Duration(milliseconds: 1000), () {
      if (mounted) setState(() => _indText = null);
    });
  }

  void _flashText(String text, Alignment where) {
    _flashTimer?.cancel();
    setState(() {
      _flash = text;
      _flashAlign = where;
    });
    _flashTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  void _seekBy(int seconds) {
    final p = app.player;
    var t = p.state.position + Duration(seconds: seconds);
    final d = p.state.duration;
    if (t < Duration.zero) t = Duration.zero;
    if (d > Duration.zero && t > d) t = d;
    p.seek(t);
  }

  // mpv limits volume to 130% by default; lift the limit to 300%.
  Future<void> _allowBoost() async {
    try {
      final pl = app.player.platform;
      if (pl is NativePlayer) {
        await pl.setProperty('volume-max', '${(kMaxBoost * 100).round()}');
      }
    } catch (_) {}
  }

  void _applyVolume(double level) {
    if (level > 1.0) {
      SystemControls.setVolume(1.0); // phone at maximum, player does the boost
      app.player.setVolume(level * 100);
      return;
    }
    app.player.setVolume(100);
    SystemControls.setVolume(level).then((ok) {
      if (!ok) app.player.setVolume(level * 100); // fallback: player volume
    });
  }

  void _setLocked(bool v) {
    setState(() => locked = v);
    if (v) {
      _pref(_isLandscape ? 'landscape' : 'portrait');
      _showIndicator(Icons.lock_rounded, 'Controls and rotation locked');
      _scheduleHide();
    } else {
      _applyOrientation();
      _showIndicator(Icons.lock_open_rounded, 'Unlocked');
      _show();
    }
  }

  Future<void> _enterPip() async {
    final ok = await SystemControls.enterPip();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Floating window needs the Android setup step (setup_android.ps1)'),
      ));
    }
  }

  // ---------- gestures ----------
  void _onDoubleTap() {
    if (locked) return;
    final w = _area.width;
    if (_tapPos.dx < w * 0.35) {
      _seekBy(-10);
      _flashText('⏪ 10s', Alignment.centerLeft);
    } else if (_tapPos.dx > w * 0.65) {
      _seekBy(10);
      _flashText('10s ⏩', Alignment.centerRight);
    } else {
      app.player.playOrPause();
    }
  }

  Widget _gestureLayer() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      onDoubleTapDown: (d) => _tapPos = d.localPosition,
      onDoubleTap: _onDoubleTap,
      onLongPressStart: (_) {
        if (locked) return;
        _boosting = true;
        app.player.setRate(2.0);
        _showIndicator(Icons.fast_forward_rounded, '2x speed');
      },
      onLongPressEnd: (_) {
        if (_boosting) {
          _boosting = false;
          app.player.setRate(app.speed);
        }
      },
      // drag left/right = seek
      onHorizontalDragStart: (d) {
        if (locked) return;
        _dragKind = 1;
        _hdx = 0;
        _seekStart = app.player.state.position;
        _seekTarget = _seekStart;
      },
      onHorizontalDragUpdate: (d) {
        if (locked || _dragKind != 1) return;
        _hdx += d.delta.dx;
        final secs = _hdx / _area.width * 120; // full-width swipe = 2 minutes
        var t = _seekStart + Duration(milliseconds: (secs * 1000).round());
        final total = app.player.state.duration;
        if (t < Duration.zero) t = Duration.zero;
        if (total > Duration.zero && t > total) t = total;
        _seekTarget = t;
        final sign = secs >= 0 ? '+' : '-';
        _showIndicator(
          secs >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
          '${fmtDuration(t)} / ${fmtDuration(total)}\n$sign${secs.abs().round()}s',
        );
      },
      onHorizontalDragEnd: (_) {
        if (_dragKind == 1) app.player.seek(_seekTarget);
        _dragKind = 0;
      },
      // drag up/down: left half = brightness, right half = volume
      onVerticalDragStart: (d) {
        if (locked) return;
        _dragKind = d.localPosition.dx < _area.width / 2 ? 2 : 3;
        _vAccum = 0;
        _levelStart = _dragKind == 2
            ? _bright
            : (_vol <= 1.0 ? _vol : 1.0 + (_vol - 1.0) / 2.0); // swipe units
      },
      onVerticalDragUpdate: (d) {
        if (locked || (_dragKind != 2 && _dragKind != 3)) return;
        _vAccum += d.delta.dy;
        final raw = _levelStart - _vAccum / (_area.height * 0.7);
        final level = _dragKind == 2
            ? raw.clamp(0.0, 1.0).toDouble()
            // above 100% the swipe moves twice as fast: full boost = 2 swipe units
            : (raw <= 1.0 ? raw : 1.0 + (raw - 1.0) * 2.0)
                .clamp(0.0, kMaxBoost)
                .toDouble();
        if (_dragKind == 2) {
          _bright = level;
          SystemControls.setBrightness(level);
          _showIndicator(Icons.brightness_6_rounded, '${(level * 100).round()}%',
              value: level);
        } else {
          _vol = level;
          _applyVolume(level);
          _showIndicator(
            level == 0
                ? Icons.volume_off_rounded
                : level > 1.0
                    ? Icons.graphic_eq_rounded
                    : Icons.volume_up_rounded,
            level > 1.0
                ? 'Boost ${(level * 100).round()}%'
                : '${(level * 100).round()}%',
            value: (level / kMaxBoost).clamp(0.0, 1.0).toDouble(),
          );
        }
      },
      onVerticalDragEnd: (_) => _dragKind = 0,
    );
  }

  // ---------- buttons ----------
  // ---------- controls (clean layout, colours from the user's settings) ----------
  Widget _topBar(EdgeInsets pad, bool compact) {
    final item = app.currentItem;
    final ic = uiPrefs.iconColor;
    final title = item == null ? '' : shortLabel(item);
    final sub = item == null ? '' : (item.isEpisode ? item.title : item.folder);
    final s = compact ? 21.0 : 23.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          pad.left + 6, pad.top + (compact ? 2 : 8), pad.right + 6, 0),
      child: Row(
        children: [
          _CtlButton(
              icon: Icons.arrow_back_rounded,
              tip: 'Back',
              size: s,
              color: ic,
              onTap: _onBack),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: compact ? 14 : 16,
                        fontWeight: FontWeight.w700,
                        color: ic)),
                if (!compact && sub.isNotEmpty)
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: ic.withAlpha(150))),
              ],
            ),
          ),
          _CtlButton(
            icon: app.audioMode ? Icons.videocam_rounded : Icons.headphones_rounded,
            tip: app.audioMode ? 'Show video' : 'Audio mode (video off)',
            size: s,
            color: app.audioMode ? uiPrefs.accent : ic,
            onTap: () {
              app.setAudioMode(!app.audioMode);
              _scheduleHide();
            },
          ),
          _CtlButton(
            icon: Icons.auto_graph_rounded,
            tip: 'Music curves: tap = next style, hold = on / off',
            size: s,
            color: uiPrefs.vizOn ? uiPrefs.accent : ic.withAlpha(150),
            onTap: () {
              uiPrefs.update(() {
                if (!uiPrefs.vizOn) {
                  uiPrefs.vizOn = true;
                } else {
                  uiPrefs.vizStyle =
                      (uiPrefs.vizStyle + 1) % kVizStyleNames.length;
                }
              });
              _showIndicator(Icons.auto_graph_rounded,
                  'Curves: ${kVizStyleNames[uiPrefs.vizStyle]}');
              _scheduleHide();
            },
            onLongPress: () {
              uiPrefs.update(() => uiPrefs.vizOn = !uiPrefs.vizOn);
              _showIndicator(Icons.auto_graph_rounded,
                  uiPrefs.vizOn ? 'Curves on' : 'Curves off');
            },
          ),
          _CtlButton(
              icon: Icons.picture_in_picture_alt_rounded,
              tip: 'Floating window',
              size: s,
              color: ic,
              onTap: _enterPip),
          _CtlButton(
              icon: Icons.more_vert_rounded,
              tip: 'More',
              size: s,
              color: ic,
              onTap: () => _optionsSheet(context)),
        ],
      ),
    );
  }

  Widget _playButton(bool compact) {
    final d = compact ? 54.0 : 70.0;
    final accent = uiPrefs.accent;
    final style = uiPrefs.playStyle;
    final onAccent = ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
        ? Colors.white
        : const Color(0xFF14141C);
    return StreamBuilder<bool>(
      stream: app.player.stream.playing,
      initialData: app.player.state.playing,
      builder: (context, snap) {
        final playing = snap.data == true;
        final iconColor = style == 0 ? onAccent : accent;
        return _PressScale(
          onTap: () {
            app.player.playOrPause();
            _scheduleHide();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            width: d,
            height: d,
            decoration: switch (style) {
              0 => BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent,
                  boxShadow: [
                    BoxShadow(
                        color: accent.withAlpha(110),
                        blurRadius: 22,
                        spreadRadius: 1),
                  ],
                ),
              1 => BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black.withAlpha(60),
                  border: Border.all(color: accent, width: 2.2),
                ),
              _ => const BoxDecoration(shape: BoxShape.circle),
            },
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                transitionBuilder: (child, anim) => ScaleTransition(
                  scale: anim,
                  child: RotationTransition(
                    turns: Tween<double>(begin: 0.88, end: 1.0).animate(anim),
                    child: child,
                  ),
                ),
                child: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  key: ValueKey(playing),
                  size: d * (style == 2 ? 0.8 : 0.56),
                  color: iconColor,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _centerRow(bool compact) {
    final ic = uiPrefs.iconColor;
    final s = compact ? 27.0 : 33.0;
    final gap = SizedBox(width: compact ? 8 : 14);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CtlButton(
            icon: Icons.skip_previous_rounded,
            size: s,
            color: ic,
            tip: 'Previous',
            onTap: () {
              app.player.previous();
              _scheduleHide();
            }),
        gap,
        _CtlButton(
            icon: Icons.replay_10_rounded,
            size: s,
            color: ic,
            tip: 'Back 10 seconds',
            onTap: () {
              _seekBy(-10);
              _scheduleHide();
            }),
        SizedBox(width: compact ? 12 : 20),
        _playButton(compact),
        SizedBox(width: compact ? 12 : 20),
        _CtlButton(
            icon: Icons.forward_10_rounded,
            size: s,
            color: ic,
            tip: 'Forward 10 seconds',
            onTap: () {
              _seekBy(10);
              _scheduleHide();
            }),
        gap,
        _CtlButton(
            icon: Icons.skip_next_rounded,
            size: s,
            color: ic,
            tip: 'Next',
            onTap: () {
              app.player.next();
              _scheduleHide();
            }),
      ],
    );
  }

  Widget _bottomArea(EdgeInsets pad, bool landscape, bool compact) {
    final ic = uiPrefs.iconColor;
    final s = compact ? 21.0 : 24.0;
    final inAudio = app.audioMode || (app.currentItem?.isAudio ?? false);
    final showViz = uiPrefs.vizInVideo && !inAudio;
    Widget util(IconData i, String tip, VoidCallback f, {bool active = false}) =>
        _CtlButton(
          icon: i,
          tip: tip,
          size: s,
          color: active ? uiPrefs.accent : ic,
          onTap: () {
            f();
            _scheduleHide();
          },
        );
    final fitLabel = switch (app.fit) {
      BoxFit.cover => 'Fill (crop)',
      BoxFit.fill => 'Stretch',
      _ => 'Fit',
    };
    final left = <Widget>[
      if (uiPrefs.showLock)
        util(Icons.lock_open_rounded, 'Lock controls and rotation',
            () => _setLocked(true)),
      if (uiPrefs.showRotate)
        util(Icons.screen_rotation_rounded, 'Rotation: ${_orientLabel()}',
            _cycleOrientation,
            active: orient != OrientationMode.auto),
    ];
    final back5 = uiPrefs.showBack5
        ? util(Icons.replay_5_rounded, 'Back 5 seconds', () => _seekBy(-5))
        : null;
    final fwd5 = uiPrefs.showFwd5
        ? util(Icons.forward_5_rounded, 'Forward 5 seconds', () => _seekBy(5))
        : null;
    final right = <Widget>[
      if (uiPrefs.showFit)
        util(Icons.aspect_ratio_rounded, 'Picture: $fitLabel', () {
          app.cycleFit();
          _showIndicator(
              Icons.aspect_ratio_rounded,
              fitLabel == 'Fit'
                  ? 'Fill (crop)'
                  : fitLabel == 'Fill (crop)'
                      ? 'Stretch'
                      : 'Fit');
        }),
      if (uiPrefs.showFullscreen)
        util(
          landscape ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
          landscape ? 'Exit fullscreen' : 'Fullscreen',
          _toggleFullscreen,
        ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(
          pad.left + (compact ? 10 : 16),
          0,
          pad.right + (compact ? 10 : 16),
          pad.bottom + (landscape ? 8 : 2)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // order, top to bottom: curves, timeline, buttons
          if (showViz)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: VizStrip(height: compact ? 24 : 38, active: controlsVisible),
            ),
          _SeekBar(onInteract: _scheduleHide, compact: compact),
          // ONE row under the curves: lock + rotate on the left, the play
          // buttons in the middle, fit + fullscreen on the right.
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ...left,
                Expanded(
                  child: Center(
                    // if the screen is narrow the middle buttons shrink a little
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (back5 != null) back5,
                          _centerRow(compact),
                          if (fwd5 != null) fwd5,
                        ],
                      ),
                    ),
                  ),
                ),
                ...right,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lockedLayer(EdgeInsets pad) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: pad.left + 16),
        child: IconButton.filledTonal(
          tooltip: 'Unlock',
          iconSize: 30,
          padding: const EdgeInsets.all(14),
          onPressed: () => _setLocked(false),
          icon: const Icon(Icons.lock_rounded),
        ),
      ),
    );
  }

  Widget _buttonLayer(bool landscape) {
    final pad = MediaQuery.of(context).padding;
    final vis = controlsVisible;
    const curve = Curves.easeOutCubic;
    Widget reveal(Widget child, Offset hidden) => AnimatedSlide(
          offset: vis ? Offset.zero : hidden,
          duration: const Duration(milliseconds: 280),
          curve: curve,
          child: AnimatedOpacity(
            opacity: vis ? 1 : 0,
            duration: const Duration(milliseconds: 220),
            child: child,
          ),
        );
    return IgnorePointer(
      ignoring: !vis,
      child: locked
          ? AnimatedOpacity(
              opacity: vis ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: _lockedLayer(pad),
            )
          : IconTheme(
              data: IconThemeData(color: uiPrefs.iconColor),
              child: DefaultTextStyle.merge(
                style: TextStyle(color: uiPrefs.iconColor),
                child: Column(
                  children: [
                    reveal(_topBar(pad, !landscape), const Offset(0, -0.3)),
                    // the play buttons now live in the bottom area, under the curves
                    const Expanded(child: SizedBox.shrink()),
                    reveal(_bottomArea(pad, landscape, !landscape),
                        const Offset(0, 0.25)),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _indicators() {
    return Stack(
      children: [
        if (_indText != null)
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(190),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_indIcon, size: 34),
                  const SizedBox(height: 6),
                  Text(_indText!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
                  if (_indValue != null) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      width: 130,
                      child: LinearProgressIndicator(
                        value: _indValue,
                        minHeight: 5,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        if (_flash != null)
          Align(
            alignment: _flashAlign,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 44),
              child: Text(_flash!,
                  style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      shadows: [Shadow(blurRadius: 8)])),
            ),
          ),
      ],
    );
  }

  Widget _videoStack(bool landscape) {
    final item = app.currentItem;
    final showAudioPanel = app.audioMode || (item?.isAudio ?? false);
    _syncAutoPip(!showAudioPanel);
    return LayoutBuilder(builder: (context, c) {
      _area = c.biggest;
      return Stack(
        children: [
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black,
              child: showAudioPanel
                  ? (uiPrefs.vizOn ? const VizPanel() : const AudioPanel())
                  : Video(
                      key: ValueKey('video-rot-$_rot'),
                      controller: app.controller,
                      fit: app.fit,
                      controls: NoVideoControls,
                    ),
            ),
          ),
          // dark gradient behind the buttons so they stay readable
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: controlsVisible && !locked ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xB8000000),
                        Color(0x00000000),
                        Color(0x00000000),
                        Color(0xE6000000),
                      ],
                      stops: [0, 0.3, 0.52, 1],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(child: _gestureLayer()),
          Positioned.fill(child: _buttonLayer(landscape)),
          Positioned.fill(
            child: IgnorePointer(
              child: StreamBuilder<bool>(
                stream: app.player.stream.buffering,
                initialData: app.player.state.buffering,
                builder: (_, snap) => Center(
                  child: AnimatedOpacity(
                    opacity: snap.data == true ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: const SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(child: IgnorePointer(child: _indicators())),
        ],
      );
    });
  }

  // ---------- volume booster slider (100% - 300%) ----------
  void _boostSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Volume ${(_vol * 100).round()}%',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
                Slider(
                  min: 0,
                  max: kMaxBoost,
                  divisions: 30,
                  value: _vol.clamp(0.0, kMaxBoost).toDouble(),
                  label: '${(_vol * 100).round()}%',
                  onChanged: (v) {
                    setSheet(() => _vol = v);
                    setState(() {});
                    _applyVolume(v);
                  },
                ),
                Text(
                  _vol > 1.0
                      ? 'Boosted above 100%: loud sounds may distort.'
                      : '100% and below uses the phone volume.',
                  style: TextStyle(
                      fontSize: 12, color: Colors.white.withAlpha(150)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------- options sheet (also used in fullscreen) ----------
  void _optionsSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.speed_rounded),
              title: Text('Playback speed (${app.speed}x)'),
              onTap: () {
                Navigator.pop(ctx);
                speedSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.audiotrack_rounded),
              title: const Text('Audio track'),
              onTap: () {
                Navigator.pop(ctx);
                trackSheet(context, true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.closed_caption_rounded),
              title: const Text('Subtitles'),
              onTap: () {
                Navigator.pop(ctx);
                trackSheet(context, false);
              },
            ),
            ListTile(
              leading: const Icon(Icons.repeat_rounded),
              title: const Text('Repeat mode'),
              onTap: () {
                app.cycleLoop();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.shuffle_rounded),
              title: Text(app.shuffle ? 'Shuffle: on' : 'Shuffle: off'),
              onTap: () {
                app.toggleShuffle();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.graphic_eq_rounded),
              title: Text('Volume booster (${(_vol * 100).round()}%)'),
              onTap: () {
                Navigator.pop(ctx);
                _boostSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.palette_rounded),
              title: const Text('Customize player'),
              onTap: () {
                Navigator.pop(ctx);
                showCustomizeSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.equalizer_rounded),
              title: Text(uiPrefs.eqOn ? 'Equalizer (on)' : 'Equalizer'),
              onTap: () {
                Navigator.pop(ctx);
                showEqSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.battery_saver_rounded),
              title: Text('Power: ${powerLabel(uiPrefs.power)}'),
              onTap: () {
                Navigator.pop(ctx);
                showPowerSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('Sleep timer'),
              onTap: () {
                Navigator.pop(ctx);
                sleepSheet(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, uiPrefs]),
      builder: (context, _) {
        final landscape =
            MediaQuery.of(context).orientation == Orientation.landscape;
        _isLandscape = landscape;
        _syncUi(landscape);

        // Floating window: show only the picture
        if (app.inPip) {
          return Scaffold(
            backgroundColor: Colors.black,
            body: SizedBox.expand(
              child: Video(
                key: ValueKey('pip-rot-$_rot'),
                controller: app.controller,
                fit: BoxFit.contain,
                controls: NoVideoControls,
              ),
            ),
          );
        }

        // Fullscreen
        if (landscape) {
          return Scaffold(
            backgroundColor: Colors.black,
            body: SizedBox.expand(child: _videoStack(true)),
          );
        }

        // Windowed
        final item = app.currentItem;
        return Scaffold(
          body: Column(
            children: [
              SafeArea(
                bottom: false,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _videoStack(false),
                ),
              ),
              if (item != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      item.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              if (app.lastError.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(app.lastError,
                      style: const TextStyle(
                          color: Colors.redAccent, fontSize: 12)),
                ),
              const QuickActions(),
              const Divider(height: 1),
              const Expanded(child: QueueList()),
            ],
          ),
        );
      },
    );
  }
}

// =====================================================================
//  Seek bar: tall touch area, thick track, big thumb
// =====================================================================
class _SeekBar extends StatefulWidget {
  final VoidCallback onInteract;
  final bool compact;
  const _SeekBar({required this.onInteract, this.compact = false});
  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? drag; // milliseconds while the finger is down

  @override
  Widget build(BuildContext context) {
    const timeStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final track = const [2.5, 4.0, 6.0][uiPrefs.timeline];
        final thumb = const [5.0, 6.5, 8.0][uiPrefs.timeline];
        return StreamBuilder<Duration>(
          stream: app.player.stream.duration,
          initialData: app.player.state.duration,
          builder: (context, ds) {
            final total = ds.data ?? Duration.zero;
            return StreamBuilder<Duration>(
              stream: app.player.stream.position,
              initialData: app.player.state.position,
              builder: (context, ps) {
                final pos = ps.data ?? Duration.zero;
                final max = total.inMilliseconds > 0
                    ? total.inMilliseconds.toDouble()
                    : 1.0;
                final value = (drag ?? pos.inMilliseconds.toDouble())
                    .clamp(0.0, max)
                    .toDouble();
                final ic = uiPrefs.iconColor;
                return SizedBox(
                  height: widget.compact ? 28 : 38,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text(
                            fmtDuration(Duration(milliseconds: value.round())),
                            style: timeStyle.copyWith(color: ic.withAlpha(215))),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: track,
                            activeTrackColor: uiPrefs.accent,
                            inactiveTrackColor: Colors.white.withAlpha(46),
                            thumbColor: uiPrefs.accent,
                            overlayColor: uiPrefs.accent.withAlpha(40),
                            trackShape: const RoundedRectSliderTrackShape(),
                            thumbShape: RoundSliderThumbShape(
                                enabledThumbRadius: drag != null ? thumb + 2.5 : thumb,
                                elevation: 0,
                                pressedElevation: 0),
                            overlayShape:
                                const RoundSliderOverlayShape(overlayRadius: 16),
                          ),
                          child: Slider(
                            min: 0,
                            max: max,
                            value: value,
                            onChangeStart: (_) => widget.onInteract(),
                            onChanged: (v) {
                              setState(() => drag = v);
                              widget.onInteract();
                            },
                            onChangeEnd: (v) {
                              app.player.seek(Duration(milliseconds: v.round()));
                              setState(() => drag = null);
                            },
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 44,
                        child: Text(fmtDuration(total),
                            textAlign: TextAlign.end,
                            style: timeStyle.copyWith(color: ic.withAlpha(215))),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

// A button that gently shrinks while pressed (feels alive and premium).
class _PressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _PressScale({required this.child, required this.onTap, this.onLongPress});
  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool down = false;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => down = true),
      onTapUp: (_) => setState(() => down = false),
      onTapCancel: () => setState(() => down = false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: down ? 0.88 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

// Icon button with a fixed, comfortable touch area so every icon lines up.
class _CtlButton extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color color;
  final String? tip;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _CtlButton({
    required this.icon,
    required this.size,
    required this.color,
    required this.onTap,
    this.tip,
    this.onLongPress,
  });
  @override
  Widget build(BuildContext context) {
    final btn = _PressScale(
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        width: math.max(40, size + 14),
        height: math.max(40, size + 14),
        child: Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: Icon(icon, key: ValueKey(icon), size: size, color: color),
          ),
        ),
      ),
    );
    return tip == null ? btn : Tooltip(message: tip!, child: btn);
  }
}

// What is shown instead of the picture in audio mode and for music files.
class AudioPanel extends StatelessWidget {
  const AudioPanel({super.key});
  @override
  Widget build(BuildContext context) {
    final it = app.currentItem;
    final key = it?.key ?? 'audio';
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [hueColor(key, 0.30), hueColor(key, 0.10, 45)],
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          it == null
              ? Icon(Icons.headphones_rounded,
                  size: 64, color: Colors.white.withAlpha(200))
              : MusicArt(item: it, size: 180, radius: 32),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              it?.displayTitle ?? '',
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 4),
          Text('Audio mode',
              style: TextStyle(fontSize: 12, color: Colors.white.withAlpha(150))),
        ],
      ),
    );
  }
}
