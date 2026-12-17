import 'package:emailbot_app/widgets/connections_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_connect_server.dart';

void main() {
  testWidgets('Connections card shows each state with the right action', (tester) async {
    final server = FakeServer()
      ..listReply = {
        'connectors': [
          {'id': 'gmail', 'name': 'Gmail', 'description': 'Mail', 'status': 'connected'},
          {
            'id': 'calendar',
            'name': 'Google Calendar',
            'status': 'needs_api',
            'detail': 'One more tap: Google needs the Calendar API switched on.',
            'action_url': 'https://console.cloud.google.com/apis/library/calendar-json.googleapis.com?project=p',
          },
        ],
      };
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ConnectionsCard(api: server.api()))));
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Switch it on at Google'), findsOneWidget);
    expect(find.textContaining('Calendar API switched on'), findsOneWidget);

    server.listReply = {
      'connectors': [
        {'id': 'calendar', 'name': 'Google Calendar', 'description': 'Meetings', 'status': 'not_connected'},
      ],
    };
    await tester.tap(find.text('Check again').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Connect'), findsOneWidget);
  });
}
