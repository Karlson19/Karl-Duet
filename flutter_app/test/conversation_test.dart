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
    onChat = (b) => {'answer': 'It dropped at eight.', 'suggested_action': 'none', 'highlights': <String>[]};
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'startWakeWord':
          return 'ok';
        case 'speak':
          final id = (call.arguments as Map)['utteranceId'];
          scheduleMicrotask(() => fromNative('onTtsDone', id));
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
