import 'package:emailbot_app/screens/command_center_screen.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/theme/ops_theme.dart';
import 'package:emailbot_app/widgets/jarvis_orb.dart';
import 'package:emailbot_app/widgets/jarvis_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _reply =
    'Yes. Team Lead asked at 08:12 why the deadend1 and smsboc_kannel1 counts are '
    'below 1.4 million. Your auto-ack goes out in 95 seconds unless you cancel it.';

// flutter_test reports the platform as Android, so the native bridge is live:
// every test answers its method channel here.
const _channel = MethodChannel('karl_duet/native');
final List<String> _calls = [];
final Map<String, Object?> _answers = {};

int _turnId = 0;

Future<void> _fromNative(String method, Object? args) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );

Map<String, Object?> _defaultAnswers() => {
  'ask': false, // microphone permission not granted
  'getMicLevel': 0.5,
  'speak': false, // speakAndWait returns at once
  'startWakeWord': 'ok',
};

AppController _controller() {
  final c = AppController();
  addTearDown(c.dispose);
  return c;
}

void _useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _pumpOverlay(
  WidgetTester tester,
  AppController c, {
  bool reduceMotion = false,
  bool voiceSupported = true,
  double textScale = 1,
  Size size = const Size(375, 812),
  Future<double> Function()? readMicLevel,
}) async {
  _useScreen(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme: OpsTheme.dark(),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx)
            .copyWith(disableAnimations: reduceMotion, textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: JarvisOverlay(
          controller: c,
          autoStart: false,
          voiceSupported: voiceSupported,
          readMicLevel: readMicLevel,
        ),
      ),
    ),
  );
  await _frames(tester, 400);
}

/// Advances the clock in real frames so animations progress.
Future<void> _frames(WidgetTester tester, int ms) async {
  for (var t = 0; t < ms; t += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void _setPhase(
  AppController c,
  String phase, {
  String heard = '',
  String reply = '',
  String subtitle = '',
  bool recording = false,
}) {
  c.jarvisActive = phase != 'idle';
  c.jarvisPhase = phase;
  c.jarvisHeard = heard;
  c.jarvisReply = reply;
  c.jarvisSubtitle = subtitle;
  c.isRecordingVoice = recording;
  c.notifyListeners();
}

JarvisPhase _orbPhase(WidgetTester tester) =>
    tester.widget<JarvisOrb>(find.byType(JarvisOrb)).phase;

double _captionOpacity(WidgetTester tester, String text) {
  final opacity = tester.widget<AnimatedOpacity>(
    find.ancestor(of: find.text(text), matching: find.byType(AnimatedOpacity)).first,
  );
  return opacity.opacity;
}

void main() {
  setUp(() {
    _calls.clear();
    _answers
      ..clear()
      ..addAll(_defaultAnswers());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async {
        _calls.add(call.method);
        if (call.method == 'ask') _turnId = (call.arguments as Map)['id'] as int;
        return _answers[call.method];
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    );
  });

  group('Jarvis overlay phases', () {
    testWidgets('idle: ready, greets and explains how to talk', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      expect(find.text('Ready'), findsOneWidget);
      expect(find.text('What needs attention?'), findsOneWidget);
      expect(find.text('Tap to talk, or hold while you speak.'), findsOneWidget);
      expect(find.text('Hey Jarvis off'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(_orbPhase(tester), JarvisPhase.idle);
    });

    testWidgets('listening: your voice leads and the last exchange dims', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c, readMicLevel: () async => 0.6);

      _setPhase(c, 'listening', heard: 'Sync my inbox', reply: 'Inbox synced.', recording: true);
      await _frames(tester, 400);

      expect(find.text('Listening'), findsOneWidget);
      expect(find.text('Listening. Tap when you’re done.'), findsOneWidget);
      expect(_orbPhase(tester), JarvisPhase.listening);
      expect(_captionOpacity(tester, 'Inbox synced.'), closeTo(0.4, 0.001));
    });

    testWidgets('thinking: shows what was heard and the transcription status', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      _setPhase(
        c,
        'thinking',
        heard: 'Did Eric or any VIP email me this morning?',
        subtitle: 'Transcribing on your server…',
      );
      await _frames(tester, 400);

      expect(find.text('Thinking'), findsOneWidget);
      expect(find.text('Did Eric or any VIP email me this morning?'), findsOneWidget);
      expect(find.text('Transcribing on your server…'), findsOneWidget);
      expect(find.text('What needs attention?'), findsNothing);
      expect(_orbPhase(tester), JarvisPhase.thinking);
    });

    testWidgets('thinking after the transcript: says it is working', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      _setPhase(c, 'thinking', heard: 'Mark all read', subtitle: 'Heard: "Mark all read"');
      await _frames(tester, 400);

      expect(find.text('Working on it…'), findsOneWidget);
    });

    testWidgets('speaking: captions the reply at full strength', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      _setPhase(c, 'speaking', heard: 'Did Eric or any VIP email me this morning?', reply: _reply);
      await _frames(tester, 500);

      expect(find.text('Speaking'), findsOneWidget);
      expect(find.text(_reply), findsOneWidget);
      expect(find.text('Tap to interrupt, or hold to reply'), findsOneWidget);
      expect(_captionOpacity(tester, _reply), 1);
      expect(_orbPhase(tester), JarvisPhase.speaking);
    });

    testWidgets('a new reply replaces the old caption', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      _setPhase(c, 'speaking', reply: 'First answer.');
      await _frames(tester, 400);
      _setPhase(c, 'speaking', reply: 'Second answer.');
      await _frames(tester, 400);

      expect(find.text('First answer.'), findsNothing);
      expect(find.text('Second answer.'), findsOneWidget);
    });

    testWidgets('ended session with no microphone asks for access', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      // A tap starts a session; the recorder refuses (no permission).
      await tester.tap(find.byType(JarvisOrb));
      await _frames(tester, 600);

      expect(c.jarvisActive, isFalse);
      expect(find.text('Allow microphone access, then tap to talk.'), findsOneWidget);
    });

    testWidgets('without voice support it says where voice works', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c, voiceSupported: false);

      expect(
        find.text('Voice runs in the Android app. On this device, type to Duet instead.'),
        findsOneWidget,
      );
      await tester.tap(find.byType(JarvisOrb));
      await _frames(tester, 200);
      expect(c.jarvisActive, isFalse);
    });

    testWidgets('reduced motion: the orb settles instead of moving forever', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c, reduceMotion: true);

      _setPhase(c, 'thinking', heard: 'Anything new?');
      await tester.pumpAndSettle();
      expect(_orbPhase(tester), JarvisPhase.thinking);

      _setPhase(c, 'speaking', reply: 'Nothing new since 08:00.');
      await tester.pumpAndSettle();
      expect(find.text('Nothing new since 08:00.'), findsOneWidget);
    });

    testWidgets('no overflow on a 320dp phone at 1.3x text in every phase', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c, size: const Size(320, 568), textScale: 1.3);

      for (final phase in ['listening', 'thinking', 'speaking', 'idle']) {
        _setPhase(
          c,
          phase,
          heard: 'Did Eric or any VIP email me this morning about the SMSC counts?',
          reply: '$_reply $_reply',
          subtitle: 'Transcribing on your server…',
        );
        await _frames(tester, 300);
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('Jarvis overlay controls', () {
    testWidgets('press and hold keeps the turn open, release sends it', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);
      _setPhase(c, 'listening', recording: true);
      await _frames(tester, 200);

      final gesture = await tester.startGesture(tester.getCenter(find.byType(JarvisOrb)));
      await _frames(tester, 500);
      expect(c.jarvisHolding, isTrue);
      expect(find.text('Release to send'), findsOneWidget);

      await gesture.up();
      await _frames(tester, 300);
      expect(c.jarvisHolding, isFalse);
      expect(find.text('Listening. Tap when you’re done.'), findsOneWidget);
    });

    testWidgets('Hey Jarvis toggle goes through the wake-word controller', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      await tester.tap(find.byKey(const ValueKey('jarvis-wake-toggle')));
      await _frames(tester, 200);
      expect(_calls, contains('startWakeWord'));
      expect(c.wakeWordEnabled, isTrue);
      expect(find.text('Hey Jarvis on'), findsOneWidget);
      expect(
        find.text('Hey Jarvis is on. Say “Hey Jarvis” any time, or tap to talk.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('jarvis-wake-toggle')));
      await _frames(tester, 200);
      expect(_calls, contains('stopWakeWord'));
      expect(c.wakeWordEnabled, isFalse);
    });

    testWidgets('Done, the close button and a swipe down all end the session', (tester) async {
      final c = _controller();
      _useScreen(tester, const Size(375, 812));
      await tester.pumpWidget(
        MaterialApp(
          theme: OpsTheme.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showJarvisOverlay(context, c, briefing: false),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> open() async {
        await tester.tap(find.text('open'));
        await _frames(tester, 500);
        expect(find.byType(JarvisOverlay), findsOneWidget);
        _setPhase(c, 'speaking', reply: 'Still talking.');
        await _frames(tester, 100);
      }

      await open();
      await tester.tap(find.text('Done'));
      await _frames(tester, 400);
      expect(find.byType(JarvisOverlay), findsNothing);
      expect(c.jarvisActive, isFalse);

      await open();
      await tester.tap(find.byTooltip('Close'));
      await _frames(tester, 400);
      expect(find.byType(JarvisOverlay), findsNothing);
      expect(c.jarvisActive, isFalse);

      await open();
      await tester.drag(find.text('Speaking'), const Offset(0, 260));
      await _frames(tester, 400);
      expect(find.byType(JarvisOverlay), findsNothing);
      expect(c.jarvisActive, isFalse);
    });

    testWidgets('a short pull springs back instead of closing', (tester) async {
      final c = _controller();
      await _pumpOverlay(tester, c);

      await tester.timedDrag(
        find.text('Ready'),
        const Offset(0, 50),
        const Duration(milliseconds: 600),
      );
      await _frames(tester, 400);
      expect(find.byType(JarvisOverlay), findsOneWidget);
      expect(tester.getTopLeft(find.text('Ready')).dy, lessThan(60));
    });

    testWidgets('Radar launch tile opens the overlay', (tester) async {
      final c = _controller();
      _useScreen(tester, const Size(375, 812));
      await tester.pumpWidget(
        MaterialApp(
          theme: OpsTheme.dark(),
          home: Scaffold(
            body: CommandCenterScreen(controller: c, onNavigate: (_, {feedFilter}) {}),
          ),
        ),
      );
      await _frames(tester, 300);

      await tester.tap(find.byKey(const ValueKey('jarvis-launch-tile')));
      await _frames(tester, 600);
      expect(find.byType(JarvisOverlay), findsOneWidget);

      await tester.tap(find.text('Done'));
      await _frames(tester, 400);
      expect(find.byType(JarvisOverlay), findsNothing);
    });
  });

  group('Jarvis session loop (Android bridge mocked)', () {
    Future<void> runSession(
      WidgetTester tester,
      Future<void> Function(AppController c) body,
    ) async {
      _answers['ask'] = true;
      final c = AppController();
      try {
        await _pumpOverlay(tester, c);
        await body(c);
      } finally {
        await c.stopJarvisMode();
        await _frames(tester, 800);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      }
    }

    testWidgets('tapping while listening ends the turn early', (tester) async {
      await runSession(tester, (c) async {
        await tester.tap(find.byType(JarvisOrb)); // starts listening
        await _frames(tester, 300);
        expect(c.jarvisPhase, 'listening');
        expect(_calls, contains('ask'));
        expect(_calls, contains('getMicLevel'));
        expect(_calls, isNot(contains('finishAsk')));

        await tester.tap(find.byType(JarvisOrb)); // "I'm done"
        await _frames(tester, 400);
        expect(_calls, contains('finishAsk'));
      });
    });

    testWidgets('holding keeps listening until release, however long that is', (tester) async {
      await runSession(tester, (c) async {
        final gesture = await tester.startGesture(tester.getCenter(find.byType(JarvisOrb)));
        await _frames(tester, 8000);
        expect(c.jarvisPhase, 'listening');
        expect(_calls, isNot(contains('finishAsk')));

        await gesture.up();
        await _frames(tester, 400);
        expect(_calls, contains('finishAsk'));
      });
    });

    testWidgets('a long question is never cut off; the phone says when it has ended', (tester) async {
      await runSession(tester, (c) async {
        await tester.tap(find.byType(JarvisOrb));
        await _frames(tester, 12000);
        expect(c.jarvisPhase, 'listening');

        await _fromNative('onPartial', {'text': 'what did Eric say about the'});
        await _frames(tester, 300);
        expect(find.text('what did Eric say about the'), findsOneWidget);

        await _fromNative('onTurn', {'id': _turnId, 'text': 'stop'});
        await _frames(tester, 400);
        expect(c.jarvisActive, isFalse);
        expect(c.jarvisHeard, 'stop');
      });
    });
  });
}
