import 'package:emailbot_app/main.dart';
import 'package:emailbot_app/screens/conversation_screen.dart';
import 'package:emailbot_app/screens/mail_page.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/widgets/draft_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

/// What a person does with the app, from the first screen on.
void main() {
  late FakeServer server;
  late AppController c;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = FakeServer();
  });

  Future<void> settle(WidgetTester t, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> start(WidgetTester t) async {
    t.view
      ..physicalSize = const Size(384, 832)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 32, bottom: 48)
      ..viewPadding = const FakeViewPadding(top: 32, bottom: 48);
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await t.runAsync(() async => c = await server.controller());
    addTearDown(c.dispose);
    await t.pumpWidget(EmailBotApp(controller: c));
    await settle(t, 2);
  }

  Future<void> reach(WidgetTester t, Finder what) =>
      t.scrollUntilVisible(what.hitTestable(), 120, scrollable: find.byType(Scrollable).first);

  Finder tab(String name) => find.descendant(of: find.byType(NavigationBar), matching: find.text(name));

  testWidgets('write all replies, then send the first and leave the rest', (t) async {
    await start(t);
    await t.tap(find.textContaining('Write all'));
    await settle(t);
    expect(server.posts.where((p) => p.endsWith('/send')), isEmpty);

    await t.tap(find.textContaining('Go through '));
    await settle(t);
    expect(find.byType(DraftCard), findsOneWidget);
    await t.tap(find.text('Send as it is'));
    await settle(t);
    expect(server.posts.where((p) => p.endsWith('/send')), hasLength(1));
    expect(c.desk.drafts, isNotEmpty, reason: 'one yes sends one reply');
  });

  testWidgets('an item that is done can be brought back', (t) async {
    await start(t);
    final title = c.desk.items.first.title;
    await t.tap(find.byTooltip('Done with it').first);
    await settle(t, 3);
    expect(find.textContaining(title, findRichText: true), findsNothing);
    await t.tap(find.text('Undo'));
    await settle(t, 3);
    expect(find.textContaining(title, findRichText: true), findsOneWidget);
  });

  testWidgets('a mail opens its conversation, and the box under it writes the answer', (t) async {
    await start(t);
    await t.tap(tab('Mail'));
    await settle(t, 3);
    await t.tap(find.textContaining('Kofi needs your yes', findRichText: true).last);
    await settle(t);
    expect(find.byType(ConversationScreen), findsOneWidget);

    await t.enterText(find.byType(TextField).last, 'Yes, go ahead');
    await t.pump();
    await t.tap(find.text('Write it'));
    await settle(t);
    expect(server.bodies.last['notes'], 'Yes, go ahead');
    expect(find.byType(DraftCard), findsOneWidget);
    expect(server.posts.where((p) => p.endsWith('/send')), isEmpty);
  });

  testWidgets('a report shows its figures, then helps to solve it', (t) async {
    await start(t);
    MailPage.open(t.element(find.byType(Scaffold).first), c, 'm3', urgent: true);
    await settle(t);
    expect(find.text('76.4%'), findsOneWidget);
    expect(find.text('Kofi Boateng answered this 30 min ago.'), findsOneWidget);
    expect(find.textContaining('Delivery fell below'), findsNothing, reason: 'the figures come first');
    await reach(t, find.text('Read the mail itself'));
    await t.tap(find.text('Read the mail itself'));
    await settle(t, 2);
    expect(find.textContaining('Delivery fell below'), findsOneWidget);

    await reach(t, find.text('north-13'));
    await t.tap(find.text('north-13'));
    await settle(t, 1);
    expect(copied, 'north-13');
    await reach(t, find.text('Help me solve it'));
    await t.tap(find.text('Help me solve it'));
    await settle(t);
    expect(find.textContaining('Find out why one network'), findsOneWidget);
  });

  testWidgets('a team only gets the mail after a yes', (t) async {
    await start(t);
    MailPage.open(t.element(find.byType(Scaffold).first), c, 'm3');
    await settle(t);
    await reach(t, find.text('Pass it to Payments team'));
    await t.tap(find.text('Pass it to Payments team'));
    await settle(t, 4);
    expect(find.textContaining('payments@example.com'), findsOneWidget);
    expect(server.posts.where((p) => p.endsWith('/forward')), isEmpty);
    await t.tap(find.text('Send it'));
    await settle(t);
    expect(server.posts.where((p) => p.endsWith('/forward')), hasLength(1));
  });

  testWidgets('everything stays above the buttons of the phone', (t) async {
    await start(t);
    expect(t.getRect(tab('Today')).bottom, lessThanOrEqualTo(784));
    showModalBottomSheet<void>(
      context: t.element(tab('Today')),
      useSafeArea: true,
      builder: (_) => const Text('Lowest line'),
    );
    await settle(t, 4);
    expect(t.getRect(find.text('Lowest line')).bottom, lessThanOrEqualTo(784));
  });
}

String copied = '';
