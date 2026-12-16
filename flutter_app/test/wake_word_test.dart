import 'dart:async';

import 'package:emailbot_app/models/models.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Drives "Hey Jarvis", calls, messages and dictation against a fake Android side of the
/// `karl_duet/native` channel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('karl_duet/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Map<String, bool> abilities;
  late String typeResult;
  late Map<String, Object?> Function(Map<Object?, Object?> action) onAction;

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

  Future<void> hear(String text, {bool inCall = false}) async {
    await fromNative('onPhrase', {'text': text, 'inCall': inCall});
    await settle();
  }

  List<String> argOf(String method, String key) =>
      calls.where((c) => c.method == method).map((c) => '${(c.arguments as Map)[key]}').toList();
  List<String> spoken() => argOf('speak', 'text');
  List<Map<Object?, Object?>> actions() =>
      calls.where((c) => c.method == 'executeDeviceAction').map((c) => c.arguments as Map<Object?, Object?>).toList();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    abilities = {'mic': true, 'hands': true};
    typeResult = 'done';
    onAction = (a) => {'ok': true, 'message': 'Done.'};
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'startWakeWord':
          await Future<void>.delayed(const Duration(milliseconds: 20)); // a real platform hop
          return 'ok';
        case 'speak':
          final id = (call.arguments as Map)['utteranceId'];
          scheduleMicrotask(() => fromNative('onTtsDone', id)); // TTS finishes instantly
          return true;
        case 'abilities':
          return abilities;
        case 'typeText':
          return typeResult;
        case 'executeDeviceAction':
          return onAction(call.arguments as Map<Object?, Object?>);
        case 'getMicLevel':
          return 0.0;
        case 'setVocabulary' || 'setDictating' || 'pill' || 'cue' || 'stopSpeaking':
          return null;
        default:
          return true;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<AppController> listening() async {
    final c = AppController();
    addTearDown(c.dispose);
    await c.toggleWakeWord(true);
    calls.clear();
    return c;
  }

  group('Hey Jarvis', () {
    test('a double tap starts listening once, not twice', () async {
      final c = AppController();
      addTearDown(c.dispose);
      await Future.wait([c.toggleWakeWord(true), c.toggleWakeWord(true)]);
      await c.toggleWakeWord(true);
      expect(calls.where((x) => x.method == 'startWakeWord'), hasLength(1));
      expect(c.wakeWordEnabled, isTrue);
    });

    test('ignores talk that is not for Jarvis', () async {
      final c = await listening();
      for (final said in ['the weather is nice and Jarvis is a cool name', 'Hey Karl, how are you', 'speaker']) {
        await hear(said);
      }
      expect(spoken(), isEmpty);
      expect(actions(), isEmpty);
      expect(c.chatTurns, isEmpty);
    });

    test('called alone, it answers with a tick instead of talking, then takes the next phrase', () async {
      final c = await listening();
      await hear('Hey Jarvis');
      expect(spoken(), isEmpty);
      expect(calls.map((x) => x.method), contains('cue'));

      await hear("how's my battery");
      expect(actions().single['topic'], 'battery');
      expect(c.wakeWordEnabled, isTrue);
    });

    test('understands how recognizers mishear the name', () async {
      await listening();
      for (final said in ['Hey Travis, take a screenshot', 'Okay Jervis take a screenshot', 'so yes. Hey Jarvis, take a screenshot']) {
        calls.clear();
        await hear(said);
        expect(actions().single['command'], 'screenshot', reason: said);
      }
    });

    test('the follow-up window expires, so later chatter is not a command', () async {
      final c = await listening();
      c.wakeFollowupWindow = Duration.zero;
      await hear('Hey Jarvis');
      calls.clear();
      await hear("how's my battery");
      expect(actions(), isEmpty);
    });

    test('"stop listening" turns it off; a question containing the words does not', () async {
      final c = await listening();
      await hear('Hey Jarvis, why did the server stop listening on port 80');
      expect(c.wakeWordEnabled, isTrue);
      await hear('Hey Jarvis, stop listening');
      expect(c.wakeWordEnabled, isFalse);
      expect(calls.where((x) => x.method == 'stopWakeWord'), hasLength(1));
    });

    test('when Android gives up, it switches off with the reason and can be switched back on', () async {
      final c = await listening();
      await fromNative('onWakeWordState', {'active': false, 'reason': 'Speech recognizer keeps failing (code 8).'});
      await settle();
      expect(c.wakeWordEnabled, isFalse);
      expect(c.wakeWordStatus, contains('keeps failing'));
      await c.toggleWakeWord(true);
      expect(c.wakeWordEnabled, isTrue);
    });

    test('turning it on ends a running voice session first', () async {
      final c = AppController()..jarvisActive = true;
      addTearDown(c.dispose);
      await c.toggleWakeWord(true);
      expect(c.jarvisActive, isFalse);
    });
  });

  group('on a call', () {
    test('"speaker" is enough, and nothing is said out loud', () async {
      onAction = (a) => {'ok': true, 'message': 'Speaker on.'};
      await listening();
      await hear('speaker', inCall: true);
      expect(actions().single, {'type': 'call_control', 'command': 'speaker_on'});
      expect(spoken(), isEmpty, reason: 'the other person would hear it');
      expect(argOf('pill', 'text'), contains('Speaker on.'));
    });

    test('the conversation itself is left alone', () async {
      final c = await listening();
      await hear('yes I will send you the report tomorrow', inCall: true);
      await hear('hang up', inCall: true);
      expect(actions(), isEmpty);
      expect(c.chatTurns, isEmpty);
    });
  });

  group('messages', () {
    const resolved = {'type': 'whatsapp_draft', 'contact': 'Ama Mensah', 'phone': '233200000000'};

    /// The phone side: asks for the words, reads the message back, sends only when confirmed.
    Map<String, Object?> phone(Map<Object?, Object?> a) {
      final text = '${a['text'] ?? ''}';
      if (a['confirmed'] == true) return {'ok': true, 'message': 'Sent to Ama Mensah on WhatsApp.'};
      if (text.isEmpty) {
        return {'ok': true, 'message': 'What should I say to Ama Mensah?', 'needs_text': true, 'action': resolved};
      }
      return {
        'ok': true,
        'message': 'WhatsApp to Ama Mensah: "$text". Send it?',
        'needs_confirm': true,
        'action': {...resolved, 'text': text, 'confirmed': true},
      };
    }

    Future<AppController> askedToMessage({String text = ''}) async {
      onAction = phone;
      final c = await listening();
      await c.executeDeviceActionForTurn(
        ChatTurn(role: 'assistant', text: ''),
        overrideAction: {...resolved, 'text': text},
      );
      return c;
    }

    bool sent() => actions().any((a) => a['confirmed'] == true);

    test('asks what to say, reads it back, and sends only after a yes', () async {
      final c = await askedToMessage();
      expect(c.messageToConfirm!.needsText, isTrue);

      await hear("Hey Jarvis, I'm ten minutes away");
      expect(sent(), isFalse);
      // Calling Jarvis by name starts something new, so the words come without it
      expect(c.messageToConfirm, isNull);

      await c.executeDeviceActionForTurn(ChatTurn(role: 'assistant', text: ''), overrideAction: {...resolved, 'text': ''});
      await c.sendChatMessage("tell her I'm ten minutes away");
      expect(c.messageToConfirm!.text, "I'm ten minutes away");
      expect(sent(), isFalse);

      await c.sendChatMessage('yes');
      expect(sent(), isTrue);
      expect(c.chatTurns.last.text, 'Sent to Ama Mensah on WhatsApp.');
      expect(c.messageToConfirm, isNull);
    });

    test('"send a WhatsApp message" asks who, then what, then for a yes', () async {
      onAction = phone;
      final c = await listening();
      await hear('Hey Jarvis, send a WhatsApp message');
      expect(c.chatTurns.last.text, 'Who should I message?');
      expect(actions(), isEmpty);

      await hear('Ama');
      expect(actions().last, containsPair('contact', 'Ama'));
      expect(c.messageToConfirm!.needsText, isTrue);

      await hear("I'm ten minutes away");
      expect(c.messageToConfirm!.text, "I'm ten minutes away");
      expect(sent(), isFalse);

      await hear('yes');
      expect(sent(), isTrue);
    });

    test('a changed mind about who to message is respected', () async {
      onAction = phone;
      final c = await listening();
      await c.sendChatMessage('send a text message');
      await c.sendChatMessage('never mind');
      expect(c.chatTurns.last.text, 'Okay.');
      expect(c.awaitingVoiceReply, isFalse);
      expect(actions(), isEmpty);
    });

    test('"no" sends nothing, and a later yes cannot revive it', () async {
      final c = await askedToMessage(text: 'on my way');
      await c.sendChatMessage("no, don't send it");
      await c.sendChatMessage('yes');
      expect(sent(), isFalse);
    });

    test('changing the words reads the new ones back before sending', () async {
      final c = await askedToMessage(text: 'on my way');
      await c.sendChatMessage("No, say I'll be late");
      expect(c.messageToConfirm!.text, "I'll be late");
      expect(sent(), isFalse);
      await c.sendChatMessage('send it');
      expect(actions().last, containsPair('text', "I'll be late"));
      expect(sent(), isTrue);
    });

    test('asking about something else drops the waiting message', () async {
      final c = await askedToMessage(text: 'on my way');
      await c.sendChatMessage("how's my battery");
      await c.sendChatMessage('yes');
      expect(sent(), isFalse);
    });
  });

  group('dictation', () {
    test('types each phrase into the open app until told to stop', () async {
      final c = await listening();
      onAction = (a) => {'ok': true, 'message': 'Ready.'};
      await hear('Hey Jarvis, open Samsung Notes and start dictating');
      expect(actions().single, {'type': 'new_note', 'app': 'samsung notes'});
      expect(c.dictating, isTrue);

      await hear('The SMSC bind dropped at eight');
      await hear('and we restarted it full stop');
      expect(argOf('typeText', 'text'), ['The SMSC bind dropped at eight', ' and we restarted it.']);
      expect(spoken(), isEmpty);

      await hear('stop typing');
      expect(c.dictating, isFalse);
      expect(c.wakeWordEnabled, isTrue, reason: 'it was on before');
      expect(argOf('pill', 'text'), contains('Typed 10 words'));
    });

    test('words said before a text box is open are typed once there is one', () async {
      await listening();
      await hear('Hey Jarvis, start dictating');
      typeResult = 'no_field';
      await hear('first thought');
      typeResult = 'done';
      await hear('type it');
      expect(argOf('typeText', 'text').last, 'First thought');
    });

    test('and are kept in the chat if there never is one', () async {
      final c = await listening();
      await hear('Hey Jarvis, start dictating');
      typeResult = 'no_field';
      await hear('do not lose this');
      await hear('stop typing');
      expect(c.chatTurns.last.text, contains('Do not lose this'));
    });

    test('never types into a password box', () async {
      final c = await listening();
      await hear('Hey Jarvis, start dictating');
      typeResult = 'password';
      await hear('hello');
      expect(c.dictating, isFalse);
    });

    test('says what to switch on when Jarvis hands is off', () async {
      abilities = {'mic': true, 'hands': false};
      final c = await listening();
      await hear('Hey Jarvis, start dictating');
      expect(c.dictating, isFalse);
      expect(spoken().single, contains('Jarvis hands'));
    });
  });
}
