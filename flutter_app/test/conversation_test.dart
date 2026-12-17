import 'dart:async';
import 'dart:convert';

import 'package:emailbot_app/services/emailbot_api.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Talking with Jarvis without saying the name each time, and orders about a note after typing has stopped.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('karl_duet/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late bool music;
  late String front;
  late String? page;
  late bool titleWorks;

  /// Set: the next thing Jarvis says takes until this completes.
  Completer<void>? speaking;

  /// What is on the screen of the open app, and the steps the AI takes there.
  late List<String> buttons;
  late List<Map<String, dynamic>> aiSteps;

  /// What the server was asked, and what it answers.
  late List<Map<String, dynamic>> asked;
  late FutureOr<Map<String, dynamic>> Function(Map<String, dynamic> body) onChat;

  Future<void> fromNative(String method, [Object? args]) => messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

  Future<void> settle([int ms = 30]) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> hear(String text, {bool inCall = false}) async {
    await fromNative('onPhrase', {'text': text, 'inCall': inCall});
    await settle();
  }

  Future<void> partial(String text) => fromNative('onPartial', {'text': text, 'inCall': false});

  List<String> argOf(String method, String key) =>
      calls.where((c) => c.method == method).map((c) => '${(c.arguments as Map)[key]}').toList();
  List<String> spoken() => argOf('speak', 'text');
  List<String> questions() => [for (final a in asked) a['message'] as String];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    asked = [];
    music = false;
    front = 'Karl Duet';
    page = null;
    titleWorks = true;
    buttons = ['Chats', 'Calls', 'Ama Mensah, 10:22, See you there'];
    aiSteps = [];
    speaking = null;
    onChat = (b) => {'answer': 'It dropped at eight.', 'suggested_action': 'none', 'highlights': <String>[]};
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'startWakeWord':
          return 'ok';
        case 'speak':
          final id = (call.arguments as Map)['utteranceId'];
          final busy = speaking;
          if (busy == null) {
            scheduleMicrotask(() => fromNative('onTtsDone', id));
          } else {
            speaking = null;
            unawaited(busy.future.then((_) => fromNative('onTtsDone', id)));
          }
          return true;
        case 'abilities':
          return {'mic': true, 'hands': true};
        case 'typeText':
          return 'done';
        case 'executeDeviceAction':
          return {'ok': true, 'message': 'Done.'};
        case 'musicPlaying':
          return music;
        case 'frontApp':
          return front;
        case 'pageText':
          return page;
        case 'installedApps':
          return ['Camera', 'Snapchat', 'WhatsApp'];
        case 'readScreen':
          return {
            'app': front,
            'items': [for (final (i, b) in buttons.indexed) {'id': i, 'kind': 'button', 'label': b}],
          };
        case 'actOnScreen':
          return {'result': 'changed', 'note': ''};
        case 'setNoteTitle':
          return titleWorks;
        case 'getMicLevel':
          return 0.0;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<AppController> listening() async {
    final c = AppController(
      api: EmailBotApi(
        baseUrl: 'http://server',
        authToken: 't',
        client: MockClient((r) async {
          final body = r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>;
          if (r.url.path == '/api/chat') {
            asked.add(body);
            return http.Response(jsonEncode(await onChat(body)), 200);
          }
          if (r.url.path == '/api/phone/step') {
            return aiSteps.isEmpty ? http.Response('{"detail":"busy"}', 500) : http.Response(jsonEncode(aiSteps.removeAt(0)), 200);
          }
          if (r.url.path == '/api/dictation/decide') {
            return http.Response(jsonEncode({'steps': [{'do': 'title', 'text': 'Telecel bind restart'}]}), 200);
          }
          return http.Response('{}', 200);
        }),
      ),
    )..restOfSentence = const Duration(milliseconds: 80);
    addTearDown(c.dispose);
    await c.toggleWakeWord(true);
    calls.clear();
    return c;
  }

  group('inside another app', () {
    List<String> pressed() => [
          for (final c in calls.where((c) => c.method == 'actOnScreen'))
            if ((c.arguments as Map)['do'] == 'tap') buttons[(c.arguments as Map)['id'] as int].split(',').first,
        ];

    test('orders go to that app, one after the other without the name, and never to the mail assistant', () async {
      front = 'WhatsApp';
      await listening();
      await hear('Hey Jarvis, go to my calls');
      await hear('open the chat with Ama');
      expect(pressed(), ['Calls', 'Ama Mensah']);
      expect(questions(), isEmpty);
    });

    test('questions for Jarvis still reach him', () async {
      front = 'WhatsApp';
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('check my email');
      expect(questions(), ['what happened with Telecel', 'check my email']);
    });

    test('what the screen does not answer goes to the AI, and what is no work at all comes back', () async {
      front = 'WhatsApp';
      await listening();
      aiSteps = [
        {'do': 'tap', 'id': 2, 'say': 'Opening the first chat'},
        {'do': 'done', 'say': 'This is Ama.'},
        {'do': 'not_here', 'say': ''},
      ];
      await hear('Hey Jarvis, open the first chat');
      expect(spoken().single, endsWith('Is that okay?')); // the screen leaves the phone only after a yes
      await hear('yes');
      expect(pressed(), ['Ama Mensah']);
      expect(spoken().last, 'This is Ama.');
      await hear('Hey Jarvis, show me the score');
      expect(questions(), ['show me the score']);
    });

    test('a yes counts before Jarvis has finished asking', () async {
      front = 'WhatsApp';
      await listening();
      aiSteps = [{'do': 'done', 'say': 'This is Ama.'}];
      speaking = Completer<void>(); // a long question, still being spoken
      await hear('Hey Jarvis, open the first chat');
      await hear('yes');
      expect(calls.map((c) => c.method), contains('stopSpeaking'));
      await settle();
      expect(spoken().last, 'This is Ama.');
    });

    test('opens an app at once, and can do something in it', () async {
      await listening();
      front = '';
      await hear('Hey Jarvis, open Snapchat');
      expect(argOf('executeDeviceAction', 'app'), ['Snapchat']);
      buttons = ['Camera Capture'];
      front = 'Snapchat';
      await hear('Hey Jarvis, open Snapchat and take a picture');
      expect(pressed(), ['Camera Capture']);
      expect(questions(), isEmpty);
    });
  });

  group('opening the app', () {
    Future<AppController> opened({bool wake = true, bool listen = true}) async {
      final c = await listening();
      if (!wake) await c.toggleWakeWord(false);
      c
        ..initialized = true
        ..listenOnOpen = listen
        ..phoneAbilities = const {'mic': true, 'hands': true}
        ..onScreen = false;
      calls.clear();
      c.setOnScreen(true);
      await settle();
      return c;
    }

    List<String> mic() => [for (final c in calls) if (c.method.endsWith('WakeWord')) c.method];

    test('is enough to be heard', () async {
      final c = await opened();
      expect(c.talkPhase, 'listening'); // the orb on every page shows it
      await hear('what happened with Telecel');
      expect(questions(), ['what happened with Telecel']);
      expect(c.talkPhase, 'listening');
      await hear("that's all, thanks");
      expect(c.talkPhase, 'idle');
    });

    test('opens the microphone only for that moment when "Hey Jarvis" is off', () async {
      final c = await opened(wake: false);
      expect(mic(), ['startWakeWord']);
      expect(c.wakeWordStays, isFalse); // the switch on the Jarvis page must not jump
      await hear('what happened with Telecel');
      expect(questions(), hasLength(1));
      await hear("that's all, thanks");
      expect(mic(), ['startWakeWord', 'stopWakeWord']);
    });

    test('and leaving without a word closes it again', () async {
      final c = await opened(wake: false);
      c.setOnScreen(false);
      await settle();
      expect(mic(), ['startWakeWord', 'stopWakeWord']);
    });

    test('stays quiet over music, or when the switch is off', () async {
      await opened(wake: false, listen: false);
      expect(mic(), isEmpty);
      music = true;
      await opened(wake: false);
      expect(mic(), isEmpty);
    });
  });

  group('while a video plays', () {
    test('orders about the open app still need no name, but the words of the video are ignored', () async {
      front = 'Snapchat';
      music = true;
      buttons = ['Flip Camera', 'Stories'];
      final c = await listening();
      c.onScreen = false;
      await hear('Hey Jarvis, flip the camera');
      await hear('give me one more reason to stay tonight');
      await hear('go to stories');
      expect(calls.where((c) => c.method == 'actOnScreen').map((c) => (c.arguments as Map)['id']), [0, 1]);
      expect(questions(), isEmpty);
    });

    test('and music over the home screen ends the talk', () async {
      front = '';
      music = true;
      final c = await listening();
      c.onScreen = false;
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('show me my alerts');
      expect(questions(), hasLength(1));
    });
  });

  group('while Jarvis is talking', () {
    test('his name with a new order stops him and is done at once', () async {
      await listening();
      speaking = Completer<void>();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('Hey Jarvis, what about MTN');
      expect(calls.map((c) => c.method), contains('stopSpeaking'));
      expect(questions(), ['what happened with Telecel', 'what about MTN']);
    });

    test('a clear order needs no name, but his own words are not one', () async {
      await listening();
      onChat = (b) => {'answer': 'You can open the report or call Ama back.', 'suggested_action': 'none', 'highlights': <String>[]};
      speaking = Completer<void>();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('open the report or call Ama'); // the microphone heard him
      await hear('it is late already');
      expect(calls.map((c) => c.method), isNot(contains('stopSpeaking')));
      await hear('show me my alerts');
      expect(calls.map((c) => c.method), contains('stopSpeaking'));
      expect(questions(), ['what happened with Telecel', 'show me my alerts']);
    });

    test('"stop" only stops the talking; he keeps listening', () async {
      await listening();
      speaking = Completer<void>();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('stop');
      expect(calls.map((c) => c.method), contains('stopSpeaking'));
      await hear('what about MTN');
      expect(questions(), ['what happened with Telecel', 'what about MTN']);
    });
  });

  group('after an answer', () {
    test('you can simply go on, without the name', () async {
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('what about MTN');
      await hear('tell me more');
      expect(questions(), ['what happened with Telecel', 'what about MTN', 'tell me more']);
      expect(asked.map((a) => a['overheard']), everyElement(isFalse));
    });

    test('thanks ends it silently', () async {
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      calls.clear();
      await hear("okay thanks that's all");
      expect(spoken(), isEmpty);
      await hear('what about MTN');
      expect(questions(), hasLength(1));
    });

    test('mumbling is not a question', () async {
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('hmm okay');
      await hear('what about MTN');
      expect(questions(), ['what happened with Telecel', 'what about MTN']);
    });

    test('talk for somebody else gets no answer and leaves no trace', () async {
      onChat = (b) => b['overheard'] == true ? {'answer': '', 'for_me': false} : {'answer': 'It dropped at eight.'};
      final c = await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      calls.clear();
      await hear('the food is ready come and eat');
      expect(spoken(), isEmpty);
      expect(c.chatTurns, hasLength(2));
      await hear('did you see the game last night'); // the second time, he leaves them to it
      await hear('what about MTN');
      expect(questions().last, 'did you see the game last night');
    });

    test('a remark that does belong to the conversation is answered', () async {
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await hear("I think it's the firewall");
      expect(asked.last['overheard'], isTrue);
      expect(spoken(), hasLength(2));
    });

    test('not over music, and not on a call', () async {
      await listening();
      music = true;
      await hear('Hey Jarvis, what happened with Telecel');
      await hear('what about MTN');
      expect(questions(), hasLength(1));
      music = false;
      await hear('Hey Jarvis, what happened with Telecel', inCall: true);
      await hear('what about MTN', inCall: true);
      expect(questions(), hasLength(2));
    });
  });

  group('hanging on', () {
    test('"hold on" keeps quiet until called back', () async {
      final c = await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      calls.clear();
      await hear('hold on a second');
      expect(c.wakeWordStatus, 'Take your time');
      await hear('yes I told him already');
      await hear('it was on the table');
      expect(spoken(), isEmpty);
      expect(questions(), hasLength(1));
      await hear("okay I'm back");
      expect(calls.map((x) => x.method), contains('cue'));
      await hear('what about MTN');
      expect(questions().last, 'what about MTN');
    });

    test('a sentence with a pause in it stays one sentence', () async {
      await listening();
      await hear('Hey Jarvis, what is the status of the');
      expect(questions(), isEmpty);
      await hear('Telecel bind');
      expect(questions(), ['what is the status of the Telecel bind']);
    });

    test('and is asked as it is when the rest never comes', () async {
      await listening();
      await hear('Hey Jarvis, what is the status of the');
      await settle(150);
      expect(questions(), ['what is the status of the']);
    });

    test('words added while he is thinking belong to the question', () async {
      final slow = Completer<Map<String, dynamic>>();
      onChat = (b) => b['message'] == 'what happened with Telecel' ? slow.future : {'answer': 'Yesterday it was fine.'};
      final c = await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await partial('yesterday');
      await hear('yesterday evening');
      slow.complete({'answer': 'The old answer'});
      await settle();
      expect(questions().last, 'what happened with Telecel yesterday evening');
      expect(spoken(), ['Yesterday it was fine.']);
      expect(c.chatTurns, hasLength(2));
    });

    test('"never mind" while he is thinking drops the question', () async {
      final slow = Completer<Map<String, dynamic>>();
      onChat = (b) => slow.future;
      await listening();
      await hear('Hey Jarvis, what happened with Telecel');
      await partial('never mind');
      await hear('never mind');
      slow.complete({'answer': 'The old answer'});
      await settle();
      expect(spoken(), isEmpty);
    });
  });

  group('the assistant button', () {
    test('listens at once, and puts the microphone away afterwards', () async {
      final c = await listening();
      await c.toggleWakeWord(false);
      await fromNative('onCalled', {'inApp': false});
      await settle();
      expect(c.wakeWordEnabled, isTrue);
      await hear('what happened with Telecel');
      expect(questions(), ['what happened with Telecel']);
      await hear('thanks');
      expect(c.wakeWordEnabled, isFalse);
    });

    test('leaves "Hey Jarvis" on when it was on', () async {
      final c = await listening();
      await fromNative('onCalled', {'inApp': false});
      await settle();
      await hear('thanks');
      expect(c.wakeWordEnabled, isTrue);
    });
  });

  group('a note, after the typing has stopped', () {
    Future<AppController> noted() async {
      final c = await listening();
      front = 'Samsung Notes';
      await hear('Hey Jarvis, start typing');
      await hear('We restarted the Telecel bind at nine');
      await hear('Jarvis stop typing');
      calls.clear();
      return c;
    }

    for (final said in ['read what you typed so far', "Hey Jarvis, read what you've written", 'read it back to me', 'what have you typed so far']) {
      test('"$said" reads the note, not the mail', () async {
        await noted();
        page = 'Monday. We restarted the Telecel bind at nine.';
        await hear(said);
        expect(spoken(), ['Monday. We restarted the Telecel bind at nine.']);
        expect(questions(), isEmpty);
      });
    }

    test('"give it a title" fills in the title', () async {
      await noted();
      await hear('give it a title');
      expect(argOf('setNoteTitle', 'title'), ['Telecel bind restart']);
      expect(spoken(), ['I called it Telecel bind restart.']);
    });

    test('a title that was said is used as it is', () async {
      await noted();
      await hear('Hey Jarvis, title it Monday handover');
      expect(argOf('setNoteTitle', 'title'), ['Monday handover']);
    });

    test('says so when there is no title box', () async {
      titleWorks = false;
      await noted();
      await hear('give it a title');
      expect(spoken().single, contains("can't find the title box"));
    });

    test('"close it" saves and closes', () async {
      await noted();
      await hear('close it');
      expect(calls.map((x) => x.method), contains('closeEditor'));
    });

    test('"read it" in another app is an ordinary question', () async {
      await noted();
      front = 'Gmail';
      await hear('Hey Jarvis, read it to me');
      expect(questions(), ['read it to me']);
    });

    test('"hold on" while typing pauses the typing', () async {
      await listening();
      front = 'Samsung Notes';
      await hear('Hey Jarvis, start typing');
      await hear('First line');
      await hear('hold on');
      await hear('I am coming just now');
      await hear('continue');
      await hear('second line');
      expect(argOf('typeText', 'text').join(), allOf(contains('First line'), isNot(contains('coming')), contains('econd line')));
    });
  });
}
