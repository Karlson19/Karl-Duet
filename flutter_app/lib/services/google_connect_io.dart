import 'dart:async';
import 'dart:io';

import 'connect_flow_exception.dart';
import 'emailbot_api.dart';
import 'native_bridge.dart';


/// One-tap Google connect, entirely from the phone.
///
/// The phone listens on its own loopback address, the server returns a PKCE sign-in link for
/// that address, the real browser shows Google's consent page, and Google sends the browser
/// back to the phone with a one-time code. The code goes to the server, which holds the client
/// secret and verifier and swaps the code for the token. No Cloud Console, no copy-paste.
class GoogleConnectFlow {
  final EmailBotApi api;
  final Future<bool> Function(String url) openUrl;
  final Duration timeout;

  Completer<Map<String, String>>? _waiting;

  GoogleConnectFlow({
    required this.api,
    Future<bool> Function(String url)? openUrl,
    this.timeout = const Duration(minutes: 5),
  }) : openUrl = openUrl ?? NativeBridge.openUrl;

  bool get inProgress => _waiting != null && !_waiting!.isCompleted;

  /// Stops waiting for the browser (the user changed their mind).
  void cancel() {
    final w = _waiting;
    if (w != null && !w.isCompleted) {
      w.completeError(const ConnectFlowException('Connection cancelled.'));
    }
  }

  /// Runs the whole flow and returns the server's fresh connection status.
  Future<Map<String, dynamic>> connect(String connectorId) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final waiting = _waiting = Completer<Map<String, String>>();
    String? expectedState;

    final sub = server.listen((req) async {
      final q = req.uri.queryParameters;
      final isReply = q.containsKey('code') || q.containsKey('error');
      if (!isReply || waiting.isCompleted || (expectedState != null && q['state'] != expectedState)) {
        req.response.statusCode = HttpStatus.notFound; // favicon, stray or forged requests
        await req.response.close();
        return;
      }
      req.response.headers.contentType = ContentType.html;
      req.response.write(_returnPage(cancelled: !q.containsKey('code')));
      await req.response.close();
      waiting.complete(q);
    });

    try {
      final started = await api.startConnection(connectorId, 'http://127.0.0.1:${server.port}/');
      expectedState = started['state'] as String?;
      final authUrl = started['auth_url'] as String?;
      if (expectedState == null || authUrl == null) {
        throw const ConnectFlowException('The server did not return a Google sign-in link.');
      }
      if (!await openUrl(authUrl)) {
        throw const ConnectFlowException('Could not open the browser for Google sign-in.');
      }

      final Map<String, String> reply;
      try {
        reply = await waiting.future.timeout(timeout);
      } on TimeoutException {
        throw const ConnectFlowException('Google sign-in timed out. Tap Connect to try again.');
      }
      return await api.finishConnection(state: expectedState, code: reply['code'], error: reply['error']);
    } on ApiException catch (e) {
      throw ConnectFlowException(e.message);
    } on SocketException {
      throw const ConnectFlowException("Couldn't reach your server. Check the connection and try again.");
    } finally {
      _waiting = null;
      await sub.cancel();
      await server.close(force: true);
    }
  }

  // Shown in the browser when Google hands back. The app still has to finish the exchange, so
  // the page doesn't claim success; the "Back" button reopens the app on a tap.
  static String _returnPage({required bool cancelled}) {
    final title = cancelled ? 'Sign-in cancelled' : 'Almost done';
    final body = cancelled
        ? 'Nothing was changed. You can go back to Karl Duet.'
        : 'Karl Duet is finishing the connection. Go back to the app to see it.';
    return '''<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>$title · Karl Duet</title>
<style>
:root{color-scheme:dark}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:#09090b;color:#f4f4f6;
font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:22rem;padding:2rem 1.5rem;text-align:center}
h1{font-size:1.375rem;margin:0 0 .5rem;font-weight:700}
p{margin:0 0 1.75rem;color:#a1a1ab}
a{display:inline-block;padding:.8rem 1.4rem;border-radius:999px;background:#e07352;color:#141413;
font-weight:700;text-decoration:none}
a:focus-visible{outline:2px solid #f4f4f6;outline-offset:3px}
</style></head><body><main><h1>$title</h1><p>$body</p>
<a href="intent:#Intent;action=android.intent.action.MAIN;category=android.intent.category.LAUNCHER;package=com.emailbot.command.emailbot_app;end">Back to Karl Duet</a>
</main></body></html>''';
  }
}
