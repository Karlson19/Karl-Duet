import 'dart:async';
import 'dart:io';

import 'package:emailbot_app/services/google_connect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fake_connect_server.dart';

// Real loopback sockets: keep widget tests (which fake HttpClient) out of this file.

/// Plays Google's part: sends the browser to the phone's loopback address.
Future<int> browserHits(String redirectUri, Map<String, String> query) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse(redirectUri).replace(queryParameters: query));
    final resp = await req.close();
    await resp.drain<void>();
    return resp.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  setUpAll(() => HttpOverrides.global = null);

  test('phone catches Google\'s reply on loopback and hands the code to the server', () async {
    final server = FakeServer();
    final statuses = <int>[];
    final flow = GoogleConnectFlow(
      api: server.api(),
      openUrl: (url) async {
        expect(url, startsWith('https://accounts.google.com/'));
        expect(server.redirectUri, matches(RegExp(r'^http://127\.0\.0\.1:\d+/$')));
        // stray and forged requests are ignored, the real reply completes the flow
        unawaited(() async {
          statuses.add(await browserHits('${server.redirectUri}favicon.ico', {}));
          statuses.add(await browserHits(server.redirectUri!, {'code': 'evil', 'state': 'forged'}));
          statuses.add(await browserHits(server.redirectUri!, {'code': '4/real', 'state': 'st-123'}));
        }());
        return true;
      },
    );

    final result = await flow.connect('calendar');
    expect(server.finishBody, {'state': 'st-123', 'code': '4/real', 'error': null});
    expect((result['connectors'] as List).last['status'], 'connected');
    expect(statuses, [404, 404, 200]);
    // the loopback port is closed afterwards
    await expectLater(browserHits(server.redirectUri!, {'code': 'x', 'state': 'st-123'}), throwsA(isA<SocketException>()));
  });

  test('a cancelled Google page and a server refusal come back as plain messages', () async {
    final server = FakeServer()..finishStatus = 400;
    final flow = GoogleConnectFlow(
      api: server.api(),
      openUrl: (url) async {
        unawaited(browserHits(server.redirectUri!, {'error': 'access_denied', 'state': 'st-123'}));
        return true;
      },
    );
    await expectLater(
      flow.connect('calendar'),
      throwsA(isA<ConnectFlowException>().having((e) => e.message, 'message', 'Gmail access was unticked.')),
    );
    expect(server.finishBody?['error'], 'access_denied');
  });

  test('no browser, timeout and cancel all fail cleanly', () async {
    final server = FakeServer();
    await expectLater(
      GoogleConnectFlow(api: server.api(), openUrl: (_) async => false).connect('calendar'),
      throwsA(isA<ConnectFlowException>().having((e) => e.message, 'message', contains('browser'))),
    );
    await expectLater(
      GoogleConnectFlow(api: server.api(), openUrl: (_) async => true, timeout: const Duration(milliseconds: 50))
          .connect('calendar'),
      throwsA(isA<ConnectFlowException>().having((e) => e.message, 'message', contains('timed out'))),
    );
    final flow = GoogleConnectFlow(api: server.api(), openUrl: (_) async => true);
    final pending = flow.connect('calendar');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(flow.inProgress, isTrue);
    flow.cancel();
    await expectLater(pending, throwsA(isA<ConnectFlowException>()));
    expect(server.finishBody, isNull); // nothing was sent to the server
  });
}
