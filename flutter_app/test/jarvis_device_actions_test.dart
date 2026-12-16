import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:emailbot_app/screens/duet_screen.dart';
import 'package:emailbot_app/services/native_bridge.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/theme/ops_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('karl_duet/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late HttpServer server;
  late List<MethodCall> nativeCalls;
  late Map<String, dynamic> nextChatResponse;
  HttpOverrides? prevHttpOverrides;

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

  setUp(() async {
    prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    NativeBridge.debugDeviceActionHandler = null;
    nativeCalls = [];
    nextChatResponse = {
      'answer': 'Playing Afrobeats on Spotify.',
      'suggested_action': 'none',
      'suggested_action_label': 'Spotify: Afrobeats',
      'highlights': ['Spotify: Afrobeats'],
      'device_action': {'type': 'spotify_play', 'query': 'Afrobeats'},
      'provider': 'jarvis_device',
      'model': 'android-intent',
      'latency_ms': 1,
    };

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      await req.drain<void>();
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(nextChatResponse));
      await req.response.close();
    });

    messenger.setMockMethodCallHandler(channel, (call) async {
      nativeCalls.add(call);
      if (call.method == 'speak') {
        final id = (call.arguments as Map)['utteranceId'];
        scheduleMicrotask(() => fromNative('onTtsDone', id));
        return true;
      }
      if (call.method == 'executeDeviceAction') {
        final args = (call.arguments as Map).cast<String, dynamic>();
        return {'ok': true, 'message': 'Executed ${args['type']}'};
      }
      if (call.method == 'startWakeWord') return 'ok';
      return true;
    });
  });

  tearDown(() async {
    NativeBridge.debugDeviceActionHandler = null;
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    await server.close(force: true);
    HttpOverrides.global = prevHttpOverrides;
  });

  AppController makeController() {
    final c = AppController();
    c.api.baseUrl = 'http://127.0.0.1:${server.port}';
    c.api.authToken = 'test-token';
    addTearDown(c.dispose);
    return c;
  }

  test('sendChatMessage automatically executes device_action on Android', () async {
    final c = makeController();
    final ans = await c.sendChatMessage('Play Afrobeats on Spotify');
    expect(ans, 'Playing Afrobeats on Spotify.');

    final execCalls = nativeCalls.where((m) => m.method == 'executeDeviceAction').toList();
    expect(execCalls, hasLength(1));
    expect((execCalls.first.arguments as Map)['type'], 'spotify_play');
    expect((execCalls.first.arguments as Map)['query'], 'Afrobeats');

    final lastTurn = c.chatTurns.last;
    expect(lastTurn.deviceAction?['type'], 'spotify_play');
    expect(lastTurn.actionExecuted, isTrue);
    expect(lastTurn.deviceActionStatus, 'Executed spotify_play');
  });

  test('Hey Jarvis wake-word runs Google Maps device action and speaks confirmation', () async {
    nextChatResponse = {
      'answer': 'Opening Google Maps directions to East Legon.',
      'suggested_action': 'none',
      'suggested_action_label': 'Maps: East Legon',
      'highlights': ['Maps: East Legon'],
      'device_action': {
        'type': 'maps_navigate',
        'destination': 'East Legon',
        'mode': 'driving',
      },
      'provider': 'jarvis_device',
      'latency_ms': 1,
    };
    final c = makeController();
    await c.toggleWakeWord(true);
    nativeCalls.clear();

    await fromNative('onPhrase', {'text': 'Hey Jarvis show me directions to East Legon'});
    await settle();

    final execCalls = nativeCalls.where((m) => m.method == 'executeDeviceAction').toList();
    expect(execCalls, hasLength(1));
    expect((execCalls.first.arguments as Map)['type'], 'maps_navigate');
    expect((execCalls.first.arguments as Map)['destination'], 'East Legon');

    final spoken = nativeCalls
        .where((m) => m.method == 'speak')
        .map((m) => (m.arguments as Map)['text'])
        .toList();
    expect(spoken, contains('Opening Google Maps directions to East Legon.'));
  });

  test('contact disambiguation overrides assistant answer and speaks clarifying question', () async {
    nextChatResponse = {
      'answer': 'Placing a call to John.',
      'suggested_action': 'none',
      'suggested_action_label': 'Call John',
      'highlights': ['Call John'],
      'device_action': {
        'type': 'call_dial',
        'contact': 'John',
        'number': '',
        'direct': true,
        'speaker': false,
      },
      'provider': 'jarvis_device',
      'latency_ms': 1,
    };
    NativeBridge.debugDeviceActionHandler = (action) async {
      expect(action['type'], 'call_dial');
      expect(action['contact'], 'John');
      return {
        'ok': false,
        'override_answer': true,
        'message': 'I found 2 contacts matching John: John Mensah, John Osei. Say the full name to place the call.',
      };
    };

    final c = makeController();
    final ans = await c.sendChatMessage('Place a call to John', speakReply: true);
    expect(ans, contains('John Mensah, John Osei'));
    expect(c.chatTurns.last.text, contains('John Mensah, John Osei'));
    expect(c.chatTurns.last.actionExecuted, isFalse);
  });

  testWidgets('DuetScreen renders device action badge and re-run button cleanly at 360dp',
      (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final c = makeController();
    final reruns = <Map<String, dynamic>>[];
    NativeBridge.debugDeviceActionHandler = (action) async {
      reruns.add(action);
      return {'ok': true, 'message': 'Opened Bolt Food.'};
    };

    nextChatResponse = {
      'answer': 'Opening Bolt Food to order chicken jollof.',
      'suggested_action': 'none',
      'suggested_action_label': 'Order: chicken jollof',
      'highlights': ['Order: chicken jollof'],
      'device_action': {
        'type': 'order_food',
        'query': 'chicken jollof',
        'app': 'bolt_food',
      },
      'provider': 'jarvis_device',
      'latency_ms': 1,
    };

    await tester.runAsync(() async {
      await c.sendChatMessage('Order chicken jollof on Bolt Food');
    });
    expect(reruns, hasLength(1));

    await tester.pumpWidget(
      MaterialApp(
        theme: OpsTheme.dark(),
        home: Scaffold(body: DuetScreen(controller: c)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.bySemanticsLabel(RegExp('Done')), findsOneWidget);
    expect(find.text('Order: chicken jollof'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Again'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(reruns, hasLength(2));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('DuetScreen renders 1-tap emoji contact suggestion pills at 360dp and dials on tap',
      (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final c = makeController();
    final called = <Map<String, dynamic>>[];
    NativeBridge.debugDeviceActionHandler = (action) async {
      called.add(action);
      if ((action['number'] ?? '').toString().isEmpty) {
        return {
          'ok': false,
          'override_answer': true,
          'message': 'Closest contacts for mummy: Mummy ❤️, Mommy Home. Tap one below to call.',
          'suggestions': [
            {
              'name': 'Mummy ❤️',
              'number': '+233551234567',
              'action': {
                'type': 'call_dial',
                'number': '+233551234567',
                'contact': 'Mummy ❤️',
                'direct': true,
                'speaker': false,
              },
            },
            {
              'name': 'Mommy Home',
              'number': '+233241112222',
              'action': {
                'type': 'call_dial',
                'number': '+233241112222',
                'contact': 'Mommy Home',
                'direct': true,
                'speaker': false,
              },
            },
          ],
        };
      }
      return {'ok': true, 'message': 'Calling ${action['contact']} (${action['number']}).'};
    };

    nextChatResponse = {
      'answer': 'Placing a call to mummy.',
      'suggested_action': 'none',
      'suggested_action_label': 'Call mummy',
      'highlights': ['Call mummy'],
      'device_action': {'type': 'call_dial', 'contact': 'mummy', 'number': '', 'direct': true},
      'provider': 'jarvis_device',
      'latency_ms': 1,
    };

    await tester.runAsync(() async {
      await c.sendChatMessage('Call my mummy');
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: OpsTheme.dark(),
        home: Scaffold(body: DuetScreen(controller: c)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Mummy ❤️'), findsOneWidget);
    expect(find.text('Mommy Home'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Mummy ❤️'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(called.last['number'], '+233551234567');
    expect(c.chatTurns.last.actionExecuted, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  test('hands-free voice pick selects option 2 on MTN without touching the screen', () async {
    final executed = <Map<String, dynamic>>[];
    NativeBridge.debugDeviceActionHandler = (action) async {
      executed.add(action);
      if ((action['number'] ?? '').toString().isEmpty) {
        return {
          'ok': false,
          'override_answer': true,
          'message':
              'I found 2 contacts for mummy. Option 1: Mummy. Option 2: Mummy Work. Say 1, 2, or the name to call.',
          'suggestions': [
            {
              'name': 'Mummy ❤️',
              'spoken_name': 'Mummy',
              'number': '+233551234567',
              'action': {
                'type': 'call_dial',
                'number': '+233551234567',
                'contact': 'Mummy ❤️',
                'direct': true,
                'speaker': false,
                'sim': '',
              },
            },
            {
              'name': 'Mummy Work',
              'spoken_name': 'Mummy Work',
              'number': '+233249998888',
              'action': {
                'type': 'call_dial',
                'number': '+233249998888',
                'contact': 'Mummy Work',
                'direct': true,
                'speaker': false,
                'sim': '',
              },
            },
          ],
        };
      }
      return {
        'ok': true,
        'message': 'Calling ${action['contact']} (${action['number']}) on MTN.',
        'spoken': 'Calling Mummy Work on MTN.',
      };
    };

    nextChatResponse = {
      'answer': 'Placing a call to mummy.',
      'suggested_action': 'none',
      'suggested_action_label': 'Call mummy',
      'highlights': ['Call mummy'],
      'device_action': {'type': 'call_dial', 'contact': 'mummy', 'number': '', 'direct': true},
      'provider': 'jarvis_device',
      'latency_ms': 1,
    };

    final c = makeController();
    final promptAns = await c.sendChatMessage('Call mummy', speakReply: true);
    expect(promptAns, contains('Option 1: Mummy'));
    expect(promptAns, contains('Option 2: Mummy Work'));

    // Now speak "Option 2 on MTN" hands-free -> resolves locally with 0 server round-trips!
    final pickAns = await c.sendChatMessage('Option 2 on MTN', speakReply: true);
    expect(pickAns, 'Calling Mummy Work on MTN.');
    expect(executed, hasLength(2));
    expect(executed.last['number'], '+233249998888');
    expect(executed.last['sim'], 'mtn');
    expect(c.chatTurns.last.actionExecuted, isTrue);
  });
}
