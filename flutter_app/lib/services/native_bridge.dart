import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform bridge to native Android capabilities:
/// Voice Recorder, TTS (with completion events for Jarvis Mode), PNG Share Sheet, 24/7 Watchdog, Home Widget.
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('karl_duet/native');
  static bool _handlerRegistered = false;
  static final Map<String, Completer<void>> _ttsWaiters = {};
  static int _uttSeq = 0;
  static void Function(String text)? _onWakeWordHeard;
  static void Function(bool active, String reason)? _onWakeWordState;

  static bool get isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void _ensureHandler() {
    if (_handlerRegistered || !isAndroid) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onTtsDone') {
        final id = (call.arguments ?? '').toString();
        final c = _ttsWaiters.remove(id);
        if (c != null && !c.isCompleted) c.complete();
      } else if (call.method == 'onWakeWordHeard') {
        final text = (call.arguments ?? '').toString().trim();
        if (text.isNotEmpty) {
          _onWakeWordHeard?.call(text);
        }
      } else if (call.method == 'onWakeWordState') {
        // Native turned wake-word off by itself (mic permission revoked, recognizer keeps failing)
        final args = call.arguments is Map ? call.arguments as Map : const {};
        _onWakeWordState?.call(args['active'] == true, (args['reason'] ?? '').toString());
      }
    });
  }

  /// Start always-active Android on-device Wake-Word ('Hey Jarvis') continuous listener.
  /// Native pauses itself after every phrase it hands to [onHeard]; the caller must answer with
  /// [pauseWakeWord] (false to keep listening, true while it handles the phrase).
  static Future<bool> startWakeWord(
    void Function(String text) onHeard, {
    void Function(bool active, String reason)? onState,
  }) async {
    if (!isAndroid) return false;
    _ensureHandler();
    _onWakeWordHeard = onHeard;
    _onWakeWordState = onState;
    try {
      final ok = await _channel.invokeMethod<bool>('startWakeWord');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopWakeWord() async {
    _onWakeWordHeard = null;
    _onWakeWordState = null;
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('stopWakeWord');
    } catch (_) {}
  }

  static Future<void> pauseWakeWord(bool paused) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('pauseWakeWord', {'paused': paused});
    } catch (_) {}
  }

  static Future<bool> startVoiceRecording() async {
    if (!isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('startRecording');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<Uint8List?> stopVoiceRecording() async {
    if (!isAndroid) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('stopRecording');
    } catch (_) {
      return null;
    }
  }

  static Future<void> speak(String text) async {
    if (!isAndroid || text.trim().isEmpty) return;
    _ensureHandler();
    try {
      await _channel.invokeMethod<bool>('speak', {'text': text.trim(), 'utteranceId': 'kd_oneoff'});
    } catch (_) {}
  }

  /// Speak [text] and await Android TTS utterance completion (powers Hands-Free Jarvis loop).
  static Future<void> speakAndWait(String text) async {
    if (!isAndroid || text.trim().isEmpty) return;
    _ensureHandler();
    _uttSeq++;
    final id = 'kd_jarvis_$_uttSeq';
    final completer = Completer<void>();
    _ttsWaiters[id] = completer;
    try {
      final started = await _channel.invokeMethod<bool>('speak', {
        'text': text.trim(),
        'utteranceId': id,
      });
      if (started != true) {
        _ttsWaiters.remove(id);
        return;
      }
      await completer.future.timeout(const Duration(seconds: 35), onTimeout: () {
        _ttsWaiters.remove(id);
      });
    } catch (_) {
      _ttsWaiters.remove(id);
    }
  }

  static Future<void> stopSpeaking() async {
    if (!isAndroid) return;
    for (final c in _ttsWaiters.values) {
      if (!c.isCompleted) c.complete();
    }
    _ttsWaiters.clear();
    try {
      await _channel.invokeMethod<void>('stopSpeaking');
    } catch (_) {}
  }

  /// Opens an https link in the user's browser (Google sign-in must not run in a WebView).
  static Future<bool> openUrl(String url) async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openUrl', {'url': url}) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> shareImageBytes(
    Uint8List pngBytes, {
    String filename = 'karl_duet_card.png',
    String caption = '',
  }) async {
    if (!isAndroid || pngBytes.isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('shareImage', {
        'bytes': pngBytes,
        'filename': filename,
        'caption': caption,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setWatchdogEnabled(bool enabled) async {
    if (!isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('setWatchdog', {'enabled': enabled});
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isWatchdogRunning() async {
    if (!isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('isWatchdogRunning');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> updateHomeWidget({
    required int actNow,
    required int pending,
    required int followups,
    required int noiseCrushed,
    required String shiftMode,
    required bool online,
  }) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('updateWidget', {
        'act_now': actNow,
        'pending': pending,
        'followups': followups,
        'noise_crushed': noiseCrushed,
        'shift_mode': shiftMode,
        'online': online,
      });
    } catch (_) {}
  }

  /// Loudness of the voice recording in progress, 0 (silence) to 1 (very
  /// loud). Reads MediaRecorder.getMaxAmplitude, so it only moves while a
  /// voice recording is running. Drives the Jarvis orb while it listens.
  static Future<double> getMicLevel() async {
    if (!isAndroid) return 0;
    try {
      final level = await _channel.invokeMethod<double>('getMicLevel');
      return (level ?? 0).clamp(0.0, 1.0);
    } catch (_) {
      return 0;
    }
  }

  /// Optional test hook so widget/unit tests can assert native device actions without Android.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(Map<String, dynamic> action)? debugDeviceActionHandler;

  /// Execute an Iron Man Jarvis native Android device action (Spotify, Maps, Food, Alarm, Flashlight, Open App).
  static Future<Map<String, dynamic>> executeDeviceAction(Map<String, dynamic> action) async {
    final override = debugDeviceActionHandler;
    if (override != null) {
      return await override(action);
    }
    if (!isAndroid) {
      return const {'ok': false, 'message': 'Device actions run natively on Android.'};
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('executeDeviceAction', action);
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {'ok': false, 'message': 'No response from Android.'};
    } catch (e) {
      return {'ok': false, 'message': 'Device action error: $e'};
    }
  }
}
