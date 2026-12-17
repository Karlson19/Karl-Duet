import 'package:emailbot_app/main.dart' as app;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('the app starts even when nothing answers for a window yet', (t) async {
    SharedPreferences.setMockInitialValues({});
    // After an update or a restart the hands start Jarvis with no screen: these calls never return
    t.binding.defaultBinaryMessenger.setMockMessageHandler(
        SystemChannels.platform.name, (_) => Future.delayed(const Duration(days: 1), () => null));
    app.main();
    await t.pump();
    expect(find.byType(app.EmailBotApp), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(days: 2));
  });
}
