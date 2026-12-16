import 'dart:async';

import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// "I asked the time and it said nothing": every voice question must end in something spoken,
/// and only an exact command may send or cancel a reply.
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
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> spoken() =>
      calls.where((c) => c.method == 'speak').map((c) => (c.arguments as Map)['text'] as String).toList();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'speak') {
        final id = (call.arguments as Map)['utteranceId'];
        scheduleMicrotask(() => fromNative('onTtsDone', id));
      }
      if (call.method == 'startWakeWord') return 'ok';
      if (call.method == 'abilities') return <String, bool>{};
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  group('Jarvis-mode shortcuts need the whole sentence', () {
    bool send(String s) => jarvisSendCommand.hasMatch(voiceCommandText(s));
    bool cancel(String s) => jarvisCancelCommand.hasMatch(voiceCommandText(s));
    bool exit(String s) => jarvisExitCommand.hasMatch(voiceCommandText(s));
    bool markRead(String s) => jarvisMarkAllReadCommand.hasMatch(voiceCommandText(s));

    test('real commands still work', () {
      for (final s in ['Send it.', 'Jarvis, send the reply', 'send', 'Okay send it now', 'approve and send']) {
        expect(send(s), isTrue, reason: s);
      }
      for (final s in ['Cancel it', 'cancel the draft.', 'discard']) {
        expect(cancel(s), isTrue, reason: s);
      }
      for (final s in ['Stop', "Okay thanks, that's all", 'Goodbye Jarvis', "that’s all"]) {
        expect(exit(s), isTrue, reason: s);
      }
      expect(markRead('Mark all as read'), isTrue);
    });

    test('questions that merely contain the word never trigger them', () {
      for (final s in ["Who's the sender?", 'Did the boss send the report?', 'Has the GTBank blast been sent']) {
        expect(send(s), isFalse, reason: s);
      }
      expect(cancel('Has the blast been cancelled?'), isFalse);
      expect(exit('Why did the SMSC stop?'), isFalse);
      expect(exit("What's the time?"), isFalse);
      expect(markRead('Did you mark all the alerts as read?'), isFalse);
    });
  });

  test('a voice question asked while the last one is still loading gets a spoken reply', () async {
    final c = AppController();
    await c.toggleWakeWord(true);
    c.isChatThinking = true; // previous question still waiting on the server
    calls.clear();

    await fromNative('onPhrase', {'text': "Hey Jarvis, what's the weather?"});
    await settle();

    expect(spoken(), ['Still working on your last question. Give me a second.']);
  });

  test('when the server cannot be reached, Jarvis says so instead of staying silent', () async {
    final c = AppController();
    await c.toggleWakeWord(true);
    calls.clear();

    await fromNative('onPhrase', {'text': "Hey Jarvis, what's the weather?"});
    await settle();

    expect(spoken(), ["I couldn't reach your server just now. Try again in a moment."]);
    expect(c.wakeWordEnabled, isTrue);
  });

  test('voice questions are spoken even with Auto-Speak off; typed ones follow Auto-Speak', () async {
    final c = AppController()..ttsAutoSpeak = false;

    await c.sendChatMessage('typed question');
    await settle();
    expect(spoken(), isEmpty);

    final answer = await c.sendChatMessage('spoken question', speakReply: true);
    await settle();
    expect(answer, isNotEmpty);
    expect(spoken(), [answer]);
  });
}
