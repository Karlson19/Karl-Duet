import 'dart:async';

import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Drives the "Hey Jarvis" controller logic against a fake Android side of the
/// `karl_duet/native` channel, to pin down the start/stop loop fixes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('karl_duet/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  Future<void> fromNative(String method, [Object? args]) async {
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<Object?> pauses() =>
      calls.where((c) => c.method == 'pauseWakeWord').map((c) => (c.arguments as Map)['paused']).toList();

  List<String> spoken() =>
      calls.where((c) => c.method == 'speak').map((c) => (c.arguments as Map)['text'] as String).toList();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'startWakeWord':
          await Future<void>.delayed(const Duration(milliseconds: 20)); // a real platform hop
          return true;
        case 'speak':
          final id = (call.arguments as Map)['utteranceId'];
          scheduleMicrotask(() => fromNative('onTtsDone', id)); // TTS finishes instantly
          return true;
        default:
          return true;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('a double tap starts the recognizer once, not twice', () async {
    final c = AppController();
    await Future.wait([c.toggleWakeWord(true), c.toggleWakeWord(true)]);
    expect(calls.where((x) => x.method == 'startWakeWord'), hasLength(1));
    expect(c.wakeWordEnabled, isTrue);

    // tapping ON again while already on is a no-op
    await c.toggleWakeWord(true);
    expect(calls.where((x) => x.method == 'startWakeWord'), hasLength(1));
  });

  test('ambient speech hands the mic straight back without acting', () async {
    final c = AppController();
    await c.toggleWakeWord(true);
    calls.clear();

    await fromNative('onWakeWordHeard', 'the weather is nice and Jarvis is a cool name');
    await settle();

    expect(pauses(), [false], reason: 'native paused itself on hand-off; Dart must resume it');
    expect(spoken(), isEmpty);
    expect(c.wakeWordEnabled, isTrue);
  });

  test('"Hey Jarvis" alone prompts, then the next phrase is the command', () async {
    final c = AppController();
    await c.toggleWakeWord(true);
    calls.clear();

    await fromNative('onWakeWordHeard', 'Hey Jarvis');
    await settle();
    expect(spoken(), ['Yes, listening.']);
    expect(pauses(), [true, false], reason: 'acknowledge hand-off, speak, then listen again');

    calls.clear();
    await fromNative('onWakeWordHeard', 'stop listening');
    await settle();
    expect(spoken().single, startsWith('Standing down'));
    expect(calls.where((x) => x.method == 'stopWakeWord'), hasLength(1));
    expect(c.wakeWordEnabled, isFalse);
    expect(pauses(), [true], reason: 'no resume after turning off');
  });

  test('the follow-up window expires, so later chatter is not treated as a command', () async {
    final c = AppController()..wakeFollowupWindow = Duration.zero;
    await c.toggleWakeWord(true);
    await fromNative('onWakeWordHeard', 'Hey Jarvis');
    await settle();
    calls.clear();

    await fromNative('onWakeWordHeard', 'stop listening');
    await settle();
    expect(spoken(), isEmpty);
    expect(c.wakeWordEnabled, isTrue);
    expect(pauses(), [false]);
  });

  test('when Android gives up, the toggle turns itself off with the reason', () async {
    final c = AppController();
    await c.toggleWakeWord(true);

    await fromNative('onWakeWordState', {'active': false, 'reason': 'Speech recognizer keeps failing (code 8).'});
    await settle();

    expect(c.wakeWordEnabled, isFalse);
    expect(c.wakeWordStatus, contains('keeps failing'));

    // and it can be switched straight back on
    await c.toggleWakeWord(true);
    expect(c.wakeWordEnabled, isTrue);
  });

  test('turning the wake word on stops hands-free Jarvis mode first (one mic owner)', () async {
    final c = AppController()..jarvisActive = true;
    await c.toggleWakeWord(true);
    expect(c.jarvisActive, isFalse);
    final order = calls.map((x) => x.method).toList();
    expect(order.indexOf('stopSpeaking'), lessThan(order.indexOf('startWakeWord')));
  });
}
