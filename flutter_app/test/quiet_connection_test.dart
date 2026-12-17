import 'dart:convert';
import 'dart:io';

import 'package:emailbot_app/services/emailbot_api.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The phone in a pocket: it hears the news over one quiet connection and asks for nothing.
void main() {
  late HttpServer server;
  late List<Uri> asked;
  late List<Uri> connections;
  late List<WebSocket> sockets;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
  });

  setUp(() async {
    asked = [];
    connections = [];
    sockets = [];
    SharedPreferences.setMockInitialValues({});
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      if (r.uri.path == '/api/ws') {
        connections.add(r.uri);
        final ws = await WebSocketTransformer.upgrade(r);
        sockets.add(ws);
        ws.add(jsonEncode({'type': 'connected', 'id': 100}));
        return;
      }
      asked.add(r.uri);
      r.response
        ..headers.contentType = ContentType.json
        ..write('{}');
      await r.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  Future<void> settle([int ms = 1100]) => Future<void>.delayed(Duration(milliseconds: ms));

  test('news refreshes the screen, but off screen it costs nothing and is caught up on return', () async {
    final c = AppController(api: EmailBotApi(baseUrl: 'http://127.0.0.1:${server.port}', authToken: 't'));
    addTearDown(c.dispose);
    expect(await c.saveConnection('http://127.0.0.1:${server.port}', 't'), isTrue);
    await settle();
    expect(c.wsConnected, isTrue);
    expect(int.parse(connections.single.queryParameters['ping']!), greaterThanOrEqualTo(120));
    expect(connections.single.queryParameters.containsKey('since'), isFalse);

    asked.clear();
    sockets.last.add(jsonEncode({'id': 101, 'type': 'conversation_changed', 'data': {}}));
    await settle();
    expect(asked, isNotEmpty, reason: 'on screen, news is shown at once');

    c.setOnScreen(false);
    asked.clear();
    for (var id = 102; id < 110; id++) {
      sockets.last.add(jsonEncode({'id': id, 'type': 'conversation_changed', 'data': {}}));
    }
    await settle();
    expect(asked, isEmpty, reason: 'off screen nobody looks');

    // The connection breaks: the next one says where it left off
    await sockets.last.close();
    await settle(2600);
    expect(connections, hasLength(2));
    expect(connections.last.queryParameters['since'], '109');
  });

  test('another server starts from the beginning', () async {
    final c = AppController(api: EmailBotApi(baseUrl: 'http://127.0.0.1:${server.port}', authToken: 't'));
    addTearDown(c.dispose);
    await c.saveConnection('http://127.0.0.1:${server.port}', 't');
    await settle(300);
    await c.saveConnection('http://127.0.0.1:${server.port}', 'other');
    await settle(300);
    expect(connections.last.queryParameters.containsKey('since'), isFalse);
  });
}
