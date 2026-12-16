import 'dart:convert';

import 'package:emailbot_app/services/emailbot_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A fake Duet server: hands out a sign-in link and records what the phone sends back.
class FakeServer {
  String? redirectUri;
  Map<String, dynamic>? finishBody;
  int finishStatus = 200;
  Map<String, dynamic> finishReply = {
    'connectors': [
      {'id': 'gmail', 'name': 'Gmail', 'status': 'connected'},
      {'id': 'calendar', 'name': 'Google Calendar', 'status': 'connected'},
    ],
  };
  Map<String, dynamic> listReply = {
    'connectors': [
      {'id': 'gmail', 'name': 'Gmail', 'description': 'Mail', 'status': 'connected'},
      {'id': 'calendar', 'name': 'Google Calendar', 'description': 'Meetings', 'status': 'not_connected'},
    ],
  };

  EmailBotApi api() => EmailBotApi(
        baseUrl: 'http://duet.test',
        authToken: 't',
        client: MockClient((req) async {
          if (req.url.path == '/api/connections/calendar/start') {
            redirectUri = (jsonDecode(req.body) as Map)['redirect_uri'] as String;
            return http.Response(
              jsonEncode({'auth_url': 'https://accounts.google.com/o/oauth2/auth?x=1', 'state': 'st-123'}),
              200,
            );
          }
          if (req.url.path == '/api/connections/finish') {
            finishBody = Map<String, dynamic>.from(jsonDecode(req.body) as Map);
            return http.Response(
              jsonEncode(finishStatus == 200 ? finishReply : {'detail': 'Gmail access was unticked.'}),
              finishStatus,
            );
          }
          if (req.url.path == '/api/connections') return http.Response(jsonEncode(listReply), 200);
          return http.Response('{}', 404);
        }),
      );
}
