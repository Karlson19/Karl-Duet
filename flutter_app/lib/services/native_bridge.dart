import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the phone made of one spoken question.
class HeardTurn {
  final String text;

  /// The recording, for the server's Whisper when the phone found no words in it.
  final Uint8List? wav;
  const HeardTurn(this.text, [this.wav]);
}

/// A question being listened to right now. [heard] completes at the first pause, on
/// [NativeBridge.finishListening], or with no words on [NativeBridge.cancelListening].
class ListeningTurn {
  final Future<HeardTurn> heard;
  const ListeningTurn(this.heard);
}

enum WakeStart { on, needsMic, unsupported }

enum TypeResult { done, noField, password, noHands }

/// Platform bridge to native Android: the ear (wake word, questions, dictation), TTS, the hands that
/// type and press in other apps, PNG share sheet, background service and home widget.
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('karl_duet/native');
  static bool _handlerRegistered = false;
  static final Map<String, Completer<void>> _ttsWaiters = {};
  static final Map<int, Completer<HeardTurn>> _turns = {};
  static int _uttSeq = 0;
  static int _turnSeq = 0;

  /// A finished phrase while the wake word or dictation is on.
  static void Function(String text, bool inCall)? onPhrase;

  /// Words so far, while somebody is still talking.
  static void Function(String text, bool inCall)? onPartial;

  /// Android switched listening off by itself (permission revoked, recognizer keeps failing).
  static void Function(String reason)? onWakeStopped;

  /// What the user has allowed: mic, hands, notifications, onDeviceSpeech.
  static void Function(Map<String, bool> abilities)? onAbilities;

  /// The assistant button was pressed. [inApp]: Karl Duet itself is open.
  static void Function(bool inApp)? onCalled;

  /// News about the natural voice: its state, or how far the download is.
  static void Function(Map<String, dynamic> state)? onVoicePack;

  /// The result of something that had to wait for a permission prompt.
  static void Function(Map<String, dynamic> result)? onActionResult;

  static bool get isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Map<String, bool> _flags(dynamic raw) =>
      raw is Map ? raw.map((k, v) => MapEntry(k.toString(), v == true)) : const {};

  static void _ensureHandler() {
    if (_handlerRegistered || !isAndroid) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments is Map ? call.arguments as Map : const {};
      switch (call.method) {
        case 'onTtsDone':
          final c = _ttsWaiters.remove((call.arguments ?? '').toString());
          if (c != null && !c.isCompleted) c.complete();
        case 'onTurn':
          _turns
              .remove(args['id'])
              ?.complete(HeardTurn((args['text'] ?? '').toString().trim(), args['wav'] as Uint8List?));
        case 'onPhrase':
          final text = (args['text'] ?? '').toString().trim();
          if (text.isNotEmpty) onPhrase?.call(text, args['inCall'] == true);
        case 'onPartial':
          onPartial?.call((args['text'] ?? '').toString().trim(), args['inCall'] == true);
        case 'onWakeWordState':
          if (args['active'] != true) onWakeStopped?.call((args['reason'] ?? '').toString());
        case 'onCalled':
          onCalled?.call(args['inApp'] == true);
        case 'onVoicePack':
          onVoicePack?.call(args.map((k, v) => MapEntry(k.toString(), v)));
        case 'onAbilities':
          onAbilities?.call(_flags(args));
        case 'onDeviceActionResult':
          onActionResult?.call(args.map((k, v) => MapEntry(k.toString(), v)));
      }
    });
  }

  static Future<T?> _call<T>(String method, [Object? args]) async {
    if (!isAndroid) return null;
    _ensureHandler();
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  // --- Ear ---

  /// Listens all the time for "Hey Jarvis", on the phone only. Phrases arrive through [onPhrase].
  static Future<WakeStart> startWakeWord() async => switch (await _call<String>('startWakeWord')) {
        'ok' => WakeStart.on,
        'mic' => WakeStart.needsMic,
        _ => WakeStart.unsupported,
      };

  static Future<void> stopWakeWord() => _call<bool>('stopWakeWord');

  /// Listens for one question. With [hold] it runs until [finishListening] instead of the first
  /// pause. Null when the microphone isn't available (Android may be asking for permission).
  static Future<ListeningTurn?> listen({bool hold = false}) async {
    final id = ++_turnSeq;
    final done = Completer<HeardTurn>();
    _turns[id] = done;
    if (await _call<bool>('ask', {'id': id, 'hold': hold}) == true) return ListeningTurn(done.future);
    _turns.remove(id);
    return null;
  }

  static Future<void> holdListening(bool on) => _call<void>('holdAsk', {'on': on});

  static Future<void> finishListening() => _call<void>('finishAsk');

  static Future<void> cancelListening() => _call<void>('cancelAsk');

  /// Loudness of the microphone, 0 (silence) to 1 (very loud). Drives the Jarvis orb.
  static Future<double> getMicLevel() async => (await _call<double>('getMicLevel') ?? 0).clamp(0.0, 1.0);

  /// Names worth expecting: clients, systems, colleagues.
  static Future<void> setVocabulary(List<String> terms) => _call<void>('setVocabulary', {'terms': terms});

  // --- Hands ---

  static Future<void> setDictating(bool on) => _call<void>('setDictating', {'on': on});

  /// Types at the cursor in whatever app is open.
  static Future<TypeResult> typeText(String text) async => switch (await _call<String>('typeText', {'text': text})) {
        'done' => TypeResult.done,
        'no_field' => TypeResult.noField,
        'password' => TypeResult.password,
        _ => TypeResult.noHands,
      };

  static Future<bool> eraseBack(int count) async => await _call<bool>('eraseBack', {'count': count}) ?? false;

  /// Fills the title box of the note being written. False when there is none.
  static Future<bool> setNoteTitle(String title) async => await _call<bool>('setNoteTitle', {'title': title}) ?? false;

  /// Saves and closes the note being written.
  static Future<bool> closeEditor() async => await _call<bool>('closeEditor') ?? false;

  // --- Working other apps ---

  static Map<String, dynamic> _map(dynamic raw) =>
      raw is Map ? raw.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{};

  /// What the open app shows, as a numbered list.
  static Future<Map<String, dynamic>> readScreen() async => _map(await _call<dynamic>('readScreen'));

  /// Presses, types or scrolls. Comes back with "ask" when the user has to agree first.
  static Future<Map<String, dynamic>> actOnScreen(Map<String, dynamic> step) async =>
      _map(await _call<dynamic>('actOnScreen', step));

  /// The app the user is looking at; '' on the home screen and in this app.
  static Future<String> frontApp() async => await _call<String>('frontApp') ?? '';

  static Future<List<String>> installedApps() async =>
      (await _call<List<dynamic>>('installedApps') ?? const []).map((e) => e.toString()).toList();

  /// The small Jarvis bar shown over other apps. Empty [text] hides it; nothing shows inside this app.
  static Future<void> pill(String text, {bool listening = false}) =>
      _call<void>('pill', {'text': text, 'listening': listening});

  /// A short tick and tone that means "go ahead, I'm listening".
  static Future<void> cue() => _call<void>('cue');

  static Future<Map<String, bool>> abilities() async => _flags(await _call<dynamic>('abilities'));

  /// Opens the Android settings page where the user switches on [which]: hands, notifications or app.
  static Future<bool> openAbilitySettings(String which) async =>
      await _call<bool>('openAbilitySettings', {'which': which}) ?? false;

  /// Whether music, a video or a podcast is playing.
  static Future<bool> musicPlaying() async => await _call<bool>('musicPlaying') ?? false;

  static Future<void> setRestWithScreen(bool on) => _call<void>('restWithScreen', {'on': on});

  /// What is written in the box the cursor is in, in whatever app is open.
  static Future<String?> pageText() => _call<String>('pageText');

  // --- Voice ---

  /// natural: it is on the phone; speaker: which one; percent: download progress, or -1.
  static Future<Map<String, dynamic>> voiceState() async => _map(await _call<dynamic>('voice'));

  static Future<Map<String, dynamic>> pickVoice(int speaker) async =>
      _map(await _call<dynamic>('pickVoice', {'speaker': speaker}));

  static Future<void> fetchVoice() => _call<void>('fetchVoice');

  /// Loads the natural voice into memory, so the next answer starts at once.
  static Future<void> warmVoice() => _call<void>('warmVoice');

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
      // Long answers are read to the end: a rough 60 characters in 4 seconds, with room to spare
      await completer.future.timeout(Duration(seconds: 25 + text.length ~/ 8), onTimeout: () {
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
