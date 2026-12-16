import 'dart:async';

import 'package:emailbot_app/models/models.dart';
import 'package:emailbot_app/screens/duet_screen.dart';
import 'package:emailbot_app/services/native_bridge.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/theme/ops_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final actions = <Map<String, dynamic>>[];
  Completer<void>? sending;

  setUp(() {
    actions.clear();
    sending = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('karl_duet/native'), (call) async => null);
    NativeBridge.debugDeviceActionHandler = (action) async {
      actions.add(action);
      if (action['confirmed'] == true) {
        await sending?.future;
        return {'ok': true, 'message': 'Sent to Ama Mensah on WhatsApp.'};
      }
      return {
        'ok': true,
        'message': 'WhatsApp to Ama Mensah: "${action['text']}". Send it?',
        'needs_confirm': true,
        'action': {...action, 'contact': 'Ama Mensah', 'phone': '233200000000', 'confirmed': true},
      };
    };
  });
  tearDown(() => NativeBridge.debugDeviceActionHandler = null);

  Future<AppController> open(WidgetTester t, {Size size = const Size(384, 720)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = AppController();
    await t.pumpWidget(MaterialApp(
      theme: OpsTheme.dark(),
      home: ListenableBuilder(
        listenable: c,
        builder: (_, _) => Scaffold(body: DuetScreen(controller: c)),
      ),
    ));
    return c;
  }

  Future<void> say(WidgetTester t, String words) async {
    await t.enterText(find.byType(TextField), words);
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await t.pump(const Duration(milliseconds: 600));
  }

  testWidgets('a message shows who and what, and goes out only on Send', (t) async {
    final c = await open(t);
    await say(t, "send a WhatsApp to Ama saying I'm late");
    expect(find.text('WhatsApp to Ama Mensah'), findsOneWidget);
    expect(find.text("I'm late"), findsOneWidget);
    expect(actions.where((a) => a['confirmed'] == true), isEmpty);

    sending = Completer();
    await t.tap(find.text('Send'));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(actions.last['confirmed'], isTrue);
    expect(find.text('Send'), findsNothing, reason: 'a second tap must not send it twice');
    expect(find.text('Doing it…'), findsOneWidget);

    sending!.complete();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('Sent to Ama Mensah on WhatsApp.'), findsOneWidget);
    expect(find.text('Doing it…'), findsNothing);
    expect(c.messageToConfirm, isNull);
  });

  testWidgets("Don't send sends nothing", (t) async {
    await open(t);
    await say(t, "WhatsApp Ama I'm late");
    await t.tap(find.text("Don't send"));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('Okay, not sent.'), findsOneWidget);
    expect(actions.where((a) => a['confirmed'] == true), isEmpty);
  });

  testWidgets('a new chat can be undone', (t) async {
    final c = await open(t);
    c.restoreChat([ChatTurn(role: 'assistant', text: 'An answer worth keeping.')]);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.byTooltip('New chat'));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('An answer worth keeping.'), findsNothing);
    await t.pump(const Duration(milliseconds: 600)); // the snack bar slides in
    await t.tap(find.text('Undo'));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('An answer worth keeping.'), findsOneWidget);
  });

  testWidgets('there is always exactly one way to talk', (t) async {
    final c = await open(t);
    expect(find.byKey(const ValueKey('duet-orb')), findsOneWidget);
    expect(find.byKey(const ValueKey('jarvis-voice-button')), findsNothing);
    // The keyboard takes the room the large orb needs
    t.view.physicalSize = const Size(384, 420);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('duet-orb')), findsNothing);
    expect(find.byKey(const ValueKey('jarvis-voice-button')), findsOneWidget);
    expect(t.takeException(), isNull);
    expect(c.chatTurns, isEmpty);
  });
}
