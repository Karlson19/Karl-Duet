import 'dart:io';
import 'dart:ui' as ui;

import 'package:emailbot_app/main.dart';
import 'package:emailbot_app/screens/conversation_screen.dart';
import 'package:emailbot_app/screens/machine_mail_page.dart';
import 'package:emailbot_app/screens/mail_page.dart';
import 'package:emailbot_app/screens/review_screen.dart';
import 'package:emailbot_app/screens/rules_page.dart';
import 'package:emailbot_app/screens/settings_pages.dart';
import 'package:emailbot_app/screens/work_pages.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/widgets/file_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

/// Every screen, with a full day and an empty one, on a small phone with large text and on a desktop.
/// Nothing may overflow. With SHOTS=/some/folder the screens are also saved as pictures to look at:
///
///   SHOTS=/tmp/shots flutter test test/screens_test.dart
final _shots = Platform.environment['SHOTS'] ?? '';

typedef _Open = Future<void> Function(WidgetTester t, AppController c);

Future<void> _tab(WidgetTester t, String name) async {
  await t.tap(find.descendant(of: find.byType(Scaffold).first, matching: find.text(name)).last);
  await t.pump(const Duration(milliseconds: 400));
}

_Open _page(Widget Function(AppController c) build) => (t, c) async {
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(MaterialPageRoute<void>(builder: (_) => build(c)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
    };

final Map<String, _Open> _screens = {
  'today': (t, c) async {},
  'today_replies': (t, c) async {
    await t.runAsync(c.desk.writeAll);
    await t.pump(const Duration(milliseconds: 300));
  },
  'mail': (t, c) => _tab(t, 'Mail'),
  'jarvis': (t, c) => _tab(t, 'Jarvis'),
  'alerts': (t, c) => _tab(t, 'Alerts'),
  'more': (t, c) => _tab(t, 'More'),
  'conversation': _page((c) => ConversationScreen(controller: c, threadId: 't1', subject: 'Mail', onAsk: (_) {})),
  'review': (t, c) async {
    await t.runAsync(c.desk.writeAll);
    await _page((c) => ReviewScreen(controller: c, onAsk: (_) {}))(t, c);
  },
  'report': _page((c) => MailPage(controller: c, messageId: 'm3', subject: 'Low delivery', urgent: true)),
  'report_plan': (t, c) async {
    await _page((c) => MailPage(controller: c, messageId: 'm3', subject: 'Low delivery'))(t, c);
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.scrollUntilVisible(find.text('Help me solve it'), 300, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('Help me solve it'));
    await t.pump();
    await t.tap(find.text('Help me solve it'));
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.drag(find.byType(Scrollable).first, const Offset(0, -420));
    await t.pump();
  },
  'machine_mail': _page((c) => MachineMailPage(controller: c)),
  'voice': (t, c) async {
    c
      ..naturalVoice = true
      ..phoneAbilities = {'mic': true, 'hands': true, 'notifications': false, 'assistant': false};
    await _page((c) => VoicePage(controller: c))(t, c);
  },
  'sounds': _page((c) => SoundsPage(controller: c)),
  'knows': _page((c) => KnowsPage(controller: c)),
  'server': _page((c) => ServerPage(controller: c)),
  'connections': _page((c) => ConnectionsPage(controller: c)),
  'rules': _page((c) => RulesPage(controller: c)),
  'monitors': _page((c) => MonitorsPage(controller: c)),
  'missions': _page((c) => MissionsPage(controller: c)),
  'planned': _page((c) => PlannedWorkPage(controller: c)),
  'reminders': _page((c) => RemindersPage(controller: c)),
  'know_how': _page((c) => KnowHowPage(controller: c)),
  'reports': _page((c) => ReportsPage(controller: c)),
  'handover': (t, c) async {
    showHandover(t.element(find.byType(Scaffold).first), c);
    await t.pump(const Duration(milliseconds: 600));
  },
  'file': (t, c) async {
    showFile(
      t.element(find.byType(Scaffold).first),
      api: c.api,
      messageId: 't1-1',
      filename: 'numbers.xlsx',
      onAsk: (_) {},
    );
    await t.pump(const Duration(milliseconds: 600));
  },
};

Future<void> _show(
  WidgetTester t,
  String name,
  _Open open, {
  required Size size,
  double text = 1,
  bool dark = true,
  bool quiet = false,
  bool down = false,
  String? shot,
}) async {
  t.view
    ..physicalSize = size
    ..devicePixelRatio = 1
    ..platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
  final server = FakeServer(quiet: quiet, down: down);
  final c = (await t.runAsync(server.controller))!..isDarkMode = dark;
  final key = GlobalKey();
  await t.pumpWidget(RepaintBoundary(key: key, child: EmailBotApp(controller: c)));
  await t.pump(const Duration(milliseconds: 400));
  await open(t, c);
  // Answers from the fake server need real time to arrive
  for (var i = 0; i < 4; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 250));
  }
  expect(t.takeException(), isNull, reason: name);

  Future<void> save(String part) async {
    if (_shots.isEmpty || shot == null) return;
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: size.width > 800 ? 1 : 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$shot$part.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  await save('');
  // Everything further down has to fit as well
  final list = find.byType(Scrollable).hitTestable();
  for (var i = 1; i <= 4 && list.evaluate().isNotEmpty; i++) {
    final vertical = list.evaluate().where((e) => (e.widget as Scrollable).axis == Axis.vertical);
    if (vertical.isEmpty) break;
    final at = t.getRect(find.byWidget(vertical.first.widget)).center;
    await t.dragFrom(at, Offset(0, -size.height * 0.55));
    await t.pump(const Duration(milliseconds: 400));
    expect(t.takeException(), isNull, reason: '$name, further down');
    await save('_$i');
  }
  await t.pumpWidget(const SizedBox.shrink());
  c.dispose();
  await t.pump(const Duration(seconds: 10));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  for (final MapEntry(key: name, value: open) in _screens.entries) {
    testWidgets('$name fits a small phone with large text', (t) async {
      await _show(t, name, open, size: const Size(360, 720), text: 1.5, shot: 'large_$name');
    });
    testWidgets('$name looks right on the phone', (t) async {
      await _show(t, name, open, size: const Size(384, 820), shot: 'dark_$name');
      await _show(t, name, open, size: const Size(384, 820), dark: false, shot: 'light_$name');
    });
    testWidgets('$name fits a desktop window', (t) async {
      await _show(t, name, open, size: const Size(1440, 900), dark: false, shot: 'wide_$name');
    });
  }

  for (final name in ['today', 'mail', 'alerts', 'more', 'machine_mail', 'rules', 'missions', 'reports']) {
    testWidgets('$name with nothing in it', (t) async {
      await _show(t, name, _screens[name]!, size: const Size(384, 820), quiet: true, shot: 'empty_$name');
    });
    testWidgets('$name without a server', (t) async {
      await _show(t, name, _screens[name]!, size: const Size(384, 820), down: true, shot: 'down_$name');
    });
  }
}
