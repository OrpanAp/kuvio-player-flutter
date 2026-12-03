import 'dart:async';

import 'package:media_kit/media_kit.dart';

import 'main.dart';
import 'prefs.dart';

// =====================================================================
//  10-band equalizer. The settings are turned into an audio filter that
//  the player applies to everything it plays.
// =====================================================================
const List<int> kEqFreqs = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

const Map<String, List<double>> kEqPresets = {
  'Flat': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  'Bass boost': [6, 5, 4, 2, 0, 0, 0, 0, 0, 0],
  'Treble boost': [0, 0, 0, 0, 0, 1, 2, 4, 5, 6],
  'Vocal': [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1],
  'Rock': [5, 4, 2, -1, -2, -1, 2, 4, 5, 5],
  'Pop': [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2],
  'Jazz': [3, 2, 1, 2, -1, -1, 0, 1, 2, 3],
  'Classical': [4, 3, 2, 1, 0, 0, 0, 1, 3, 4],
  'Electronic': [5, 4, 1, 0, -2, 2, 1, 2, 4, 5],
  'Loudness': [6, 4, 0, 0, -1, 0, 0, -1, 4, 6],
};

String? _eqGraph() {
  if (!uiPrefs.eqOn) return null;
  final parts = <String>[];
  if (uiPrefs.eqPre.abs() > 0.05) {
    parts.add('volume=${uiPrefs.eqPre.toStringAsFixed(1)}dB');
  }
  for (var i = 0; i < kEqFreqs.length; i++) {
    final g = uiPrefs.eqGains[i];
    if (g.abs() > 0.05) {
      parts.add('equalizer=f=${kEqFreqs[i]}:t=o:w=1:g=${g.toStringAsFixed(1)}');
    }
  }
  if (parts.isEmpty) return null;
  // a limiter at the end keeps boosted sound from crackling
  parts.add('alimiter=limit=0.95');
  return parts.join(',');
}

Future<void> applyEqualizer() async {
  try {
    final pl = app.player.platform;
    if (pl is NativePlayer) {
      final g = _eqGraph();
      await pl.setProperty('af', g == null ? '' : 'lavfi=[$g]');
    }
  } catch (_) {}
}

Timer? _eqTimer;
// while a slider is being dragged: apply a moment after the last move
void applyEqualizerSoon() {
  _eqTimer?.cancel();
  _eqTimer = Timer(const Duration(milliseconds: 220), applyEqualizer);
}
