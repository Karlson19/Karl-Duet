import 'connect_flow_exception.dart';
import 'emailbot_api.dart';
import 'native_bridge.dart';

/// Web build: browsers can't listen on a loopback port, so connecting happens on the phone.
class GoogleConnectFlow {
  final EmailBotApi api;
  final Future<bool> Function(String url) openUrl;
  final Duration timeout;

  GoogleConnectFlow({
    required this.api,
    Future<bool> Function(String url)? openUrl,
    this.timeout = const Duration(minutes: 5),
  }) : openUrl = openUrl ?? NativeBridge.openUrl;

  bool get inProgress => false;

  void cancel() {}

  Future<Map<String, dynamic>> connect(String connectorId) async =>
      throw const ConnectFlowException('Open Karl Duet on your Android phone to connect this.');
}
