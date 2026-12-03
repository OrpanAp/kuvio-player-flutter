import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// =====================================================================
//  Everything the user can change about how the player looks and behaves.
//  Saved on the phone and restored at every start.
// =====================================================================
enum PowerMode { balanced, saver, performance }

const List<Color> kAccentChoices = [
  Color(0xFF9C7CFF), // violet (default)
  Color(0xFF7C9CFF), // blue
  Color(0xFF22D3EE), // cyan
  Color(0xFF3DFFB5), // mint
  Color(0xFFA3E635), // lime
  Color(0xFFFFD34E), // gold
  Color(0xFFFF9F43), // orange
  Color(0xFFFF6B6B), // coral
  Color(0xFFFF4FD8), // pink
  Color(0xFFE5E7EB), // silver
];

const List<Color> kIconChoices = [
  Colors.white,
  Color(0xFFD7D2FF),
  Color(0xFF9CF0FF),
  Color(0xFFB6FFD9),
  Color(0xFFFFE9A8),
  Color(0xFFFFC2E8),
];

const List<String> kVizStyleNames = ['Curve', 'Bars', 'Mirror', 'Dots', 'Ring'];

const List<String> kPaletteNames = [
  'Aurora',
  'Sunset',
  'Neon',
  'Rainbow',
  'Accent',
];

class UiPrefs extends ChangeNotifier {
  // ---- colours ----
  Color accent = kAccentChoices[0];
  Color iconColor = Colors.white;

  // ---- controls ----
  int playStyle = 0; // 0 filled, 1 ring, 2 plain
  int timeline = 0; // 0 thin, 1 medium, 2 bold
  bool showLock = true;
  bool showRotate = true;
  bool showBack5 = false;
  bool showFwd5 = false;
  bool showFit = true;
  bool showFullscreen = true;

  // ---- music curves ----
  bool vizOn = true;
  int vizStyle = 0; // see kVizStyleNames
  int vizPalette = 0; // see kPaletteNames

  // ---- power ----
  PowerMode power = PowerMode.balanced;
  bool bgVideoOff = true; // stop decoding the picture while the app is hidden

  // ---- equalizer ----
  bool eqOn = false;
  double eqPre = 0; // dB
  List<double> eqGains = List<double>.filled(10, 0.0); // dB per band
  String eqPreset = 'Flat';

  // palette colours for the curves
  List<Color> paletteColors([int? index]) {
    switch (index ?? vizPalette) {
      case 0:
        return const [Color(0xFF22D3EE), Color(0xFF7C4DFF), Color(0xFFFF4FD8)];
      case 1:
        return const [Color(0xFFFFD34E), Color(0xFFFF7A45), Color(0xFFFF3D81)];
      case 2:
        return const [Color(0xFF3DFFB5), Color(0xFF00D1FF), Color(0xFF4D6BFF)];
      case 3:
        return const [
          Color(0xFFFF4D4D),
          Color(0xFFFFD34E),
          Color(0xFF3DFF7A),
          Color(0xFF22D3EE),
          Color(0xFF6B6BFF),
          Color(0xFFFF4FD8),
        ];
      default:
        final h = HSVColor.fromColor(accent);
        return [
          h.withValue(1.0).withSaturation((h.saturation * 0.55).clamp(0.0, 1.0)).toColor(),
          accent,
          h.withValue(0.7).toColor(),
        ];
    }
  }

  // lower rates when saving power
  Duration get vizInterval => switch (power) {
        PowerMode.saver => const Duration(milliseconds: 66),
        PowerMode.balanced => const Duration(milliseconds: 40),
        PowerMode.performance => const Duration(milliseconds: 25),
      };

  // the curves under the timeline are switched off in battery saver
  bool get vizInVideo => vizOn && power != PowerMode.saver;

  // ---- save / load ----
  Timer? _saveTimer;
  static const _key = 'ui_prefs_v1';

  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_key);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      Color c(String k, Color d) => j[k] is int ? Color(j[k] as int) : d;
      bool b(String k, bool d) => j[k] is bool ? j[k] as bool : d;
      int n(String k, int d, int max) =>
          j[k] is int ? (j[k] as int).clamp(0, max) : d;
      accent = c('accent', accent);
      iconColor = c('iconColor', iconColor);
      playStyle = n('playStyle', playStyle, 2);
      timeline = n('timeline', timeline, 2);
      showLock = b('showLock', showLock);
      showRotate = b('showRotate', showRotate);
      showBack5 = b('showBack5', showBack5);
      showFwd5 = b('showFwd5', showFwd5);
      showFit = b('showFit', showFit);
      showFullscreen = b('showFullscreen', showFullscreen);
      vizOn = b('vizOn', vizOn);
      vizStyle = n('vizStyle', vizStyle, kVizStyleNames.length - 1);
      vizPalette = n('vizPalette', vizPalette, kPaletteNames.length - 1);
      power = PowerMode.values[n('power', power.index, 2)];
      bgVideoOff = b('bgVideoOff', bgVideoOff);
      eqOn = b('eqOn', eqOn);
      eqPre = (j['eqPre'] is num ? (j['eqPre'] as num).toDouble() : 0.0)
          .clamp(-12.0, 12.0)
          .toDouble();
      if (j['eqGains'] is List && (j['eqGains'] as List).length == 10) {
        eqGains = (j['eqGains'] as List)
            .map((e) => (e is num ? e.toDouble() : 0.0).clamp(-12.0, 12.0).toDouble())
            .toList();
      }
      eqPreset = j['eqPreset'] is String ? j['eqPreset'] as String : 'Flat';
      notifyListeners();
    } catch (_) {
      // damaged settings: keep the defaults
    }
  }

  Map<String, dynamic> _toJson() => {
        'accent': accent.toARGB32(),
        'iconColor': iconColor.toARGB32(),
        'playStyle': playStyle,
        'timeline': timeline,
        'showLock': showLock,
        'showRotate': showRotate,
        'showBack5': showBack5,
        'showFwd5': showFwd5,
        'showFit': showFit,
        'showFullscreen': showFullscreen,
        'vizOn': vizOn,
        'vizStyle': vizStyle,
        'vizPalette': vizPalette,
        'power': power.index,
        'bgVideoOff': bgVideoOff,
        'eqOn': eqOn,
        'eqPre': eqPre,
        'eqGains': eqGains,
        'eqPreset': eqPreset,
      };

  // change something, tell the screens, save shortly after
  void update(void Function() change) {
    change();
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () async {
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(_key, jsonEncode(_toJson()));
      } catch (_) {}
    });
  }

  void resetLook() => update(() {
        accent = kAccentChoices[0];
        iconColor = Colors.white;
        playStyle = 0;
        timeline = 0;
        showLock = true;
        showRotate = true;
        showBack5 = false;
        showFwd5 = false;
        showFit = true;
        showFullscreen = true;
        vizOn = true;
        vizStyle = 0;
        vizPalette = 0;
      });
}

final UiPrefs uiPrefs = UiPrefs();
