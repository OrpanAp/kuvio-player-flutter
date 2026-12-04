import 'package:flutter/services.dart';

// Talks to the small piece of Android code we added in MainActivity.kt:
// system volume, screen brightness, and the floating (picture-in-picture)
// window. If that Android step was not done, every call just returns
// false/null and the app keeps working without those extras.
class SystemControls {
  static const MethodChannel _ch = MethodChannel('my_player/system');

  // Physical phone orientation reported by the Android sensor:
  // 'portrait' or 'landscape' (null while unknown / flat on a table).
  static void Function(String bucket)? onPhysicalOrientation;

  // A video/song another app asked Kuvio to open ("Open with"): its file path.
  static void Function(String path)? onOpenFile;

  // At start-up: the file that launched the app, if any.
  static Future<String?> takeOpenFile() async {
    try {
      return await _ch.invokeMethod<String>('takeOpenFile');
    } catch (_) {
      return null;
    }
  }

  // Buttons pressed inside the floating window: 'back', 'toggle', 'fwd'.
  static void Function(String code)? onPipAction;

  // Tell Android whether to show Play or Pause in the floating window.
  static Future<void> setPipPlaying(bool playing) async {
    try {
      await _ch.invokeMethod<void>('setPipPlaying', playing);
    } catch (_) {}
  }

  static void init({required void Function(bool inPip) onPip}) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'pip') onPip(call.arguments == true);
      if (call.method == 'pipAction') {
        onPipAction?.call(call.arguments as String);
      }
      if (call.method == 'openFile') {
        onOpenFile?.call(call.arguments as String);
      }
      if (call.method == 'orient') {
        onPhysicalOrientation?.call(call.arguments as String);
      }
      return null;
    });
  }

  // mode: 'auto' (all 4 directions), 'landscape' (both sides), 'portrait'.
  // Sets Android's requestedOrientation directly. Returns false if the
  // native side is not installed (then the caller falls back to Flutter).
  static Future<bool> setOrientation(String mode) async {
    try {
      await _ch.invokeMethod<void>('setOrientation', mode);
      return true;
    } catch (_) {
      return false;
    }
  }

  // Android display rotation: 0, 1 (90), 2 (180), 3 (270).
  static Future<int?> getRotation() async {
    try {
      return await _ch.invokeMethod<int>('getRotation');
    } catch (_) {
      return null;
    }
  }

  static Future<void> watchOrientation(bool on) async {
    try {
      await _ch.invokeMethod<void>(on ? 'startOrient' : 'stopOrient');
    } catch (_) {}
  }

  static Future<double?> getVolume() async {
    try {
      return await _ch.invokeMethod<double>('getVolume');
    } catch (_) {
      return null;
    }
  }

  static Future<bool> setVolume(double v) async {
    try {
      await _ch.invokeMethod<void>('setVolume', v);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<double?> getBrightness() async {
    try {
      return await _ch.invokeMethod<double>('getBrightness');
    } catch (_) {
      return null;
    }
  }

  static Future<bool> setBrightness(double v) async {
    try {
      await _ch.invokeMethod<void>('setBrightness', v);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> enterPip() async {
    try {
      await _ch.invokeMethod<void>('enterPip');
      return true;
    } catch (_) {
      return false;
    }
  }

  // When true, pressing Home while a video plays opens the floating window.
  static Future<void> setAutoPip(bool on) async {
    try {
      await _ch.invokeMethod<void>('setAutoPip', on);
    } catch (_) {}
  }

  // ---- music-curve analysis (done in Android code, see SpectrumEngine.kt) ----
  // Starts analysing this file from positionMs. false = Android part not installed.
  static Future<bool> spectrumStart(String path, int positionMs) async {
    try {
      return (await _ch.invokeMethod<bool>('spectrumStart', [path, positionMs])) ??
          false;
    } catch (_) {
      return false;
    }
  }

  // The loudness bands for this moment of the song, or null if not ready yet.
  static Future<Uint8List?> spectrumGet(int positionMs) async {
    try {
      return await _ch.invokeMethod<Uint8List>('spectrumGet', positionMs);
    } catch (_) {
      return null;
    }
  }

  static Future<void> spectrumStop() async {
    try {
      await _ch.invokeMethod<void>('spectrumStop');
    } catch (_) {}
  }
}
