import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

typedef NotificationActionCallback = Future<void> Function(String actionId, String? payload);

/// Cross-platform native OS push notifications with Lock-Screen inline actions
/// and distinct tactile/audio alert signatures per operational severity class.
class NotificationService {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  int _nextId = 1000;
  NotificationActionCallback? onActionTap;

  bool get isReady => _ready;

  // Distinct pocket-recognizable vibration signatures (ms: [delay, vib, pause, vib...])
  static final Int64List _patVipBoss = Int64List.fromList([0, 140, 110, 140, 260, 480]);
  static final Int64List _patOutageStorm = Int64List.fromList([0, 200, 90, 200, 90, 200, 90, 500]);
  static final Int64List _patBlastStalled = Int64List.fromList([0, 320, 170, 320]);
  static final Int64List _patActNow = Int64List.fromList([0, 240, 140, 240]);
  static final Int64List _patWatch = Int64List.fromList([0, 90]);

  Future<void> init({NotificationActionCallback? onAction}) async {
    if (onAction != null) onActionTap = onAction;
    if (_ready) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const linuxInit = LinuxInitializationSettings(defaultActionName: 'Open Karl Duet');
      const settings = InitializationSettings(
        android: androidInit,
        linux: linuxInit,
      );
      await _plugin.initialize(
        settings: settings,
        onDidReceiveNotificationResponse: (resp) {
          final aid = resp.actionId;
          if (aid != null && aid.isNotEmpty && onActionTap != null) {
            onActionTap!(aid, resp.payload);
          }
        },
      );

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final androidImpl =
            _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await androidImpl?.requestNotificationsPermission();
      }
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  /// High-priority VIP Boss Double-Knock Alarm with lock-screen [Cancel Auto-Ack] & [Send Now].
  Future<void> showVipAlarm({
    required String actionId,
    required String title,
    required String body,
  }) async {
    await _show(
      title: title,
      body: body,
      channelId: 'karl_duet_vip_boss_v2',
      channelName: 'VIP Boss Double-Knock Alarm',
      importance: Importance.max,
      priority: Priority.max,
      linuxUrgency: LinuxNotificationUrgency.critical,
      payload: 'action:$actionId',
      vibrationPattern: _patVipBoss,
      actions: const [
        AndroidNotificationAction(
          'cancel_ack',
          'Cancel Auto-Ack',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          'send_ack',
          'Send Now',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );
  }

  /// Dispatch a notification routed to the exact channel & tactile signature for [signalClass].
  Future<void> showSignalAlert({
    required String signalClass,
    required String title,
    required String body,
    String? messageId,
  }) async {
    switch (signalClass) {
      case 'outage_storm':
        await _show(
          title: title,
          body: body,
          channelId: 'karl_duet_outage_storm',
          channelName: 'Multi-Server Outage Storm (Sonar)',
          importance: Importance.max,
          priority: Priority.max,
          linuxUrgency: LinuxNotificationUrgency.critical,
          payload: messageId != null ? 'msg:$messageId' : null,
          vibrationPattern: _patOutageStorm,
          actions: _msgActions(messageId),
        );
        return;
      case 'blast_stalled':
        await _show(
          title: title,
          body: body,
          channelId: 'karl_duet_blast_stalled',
          channelName: 'Blast Stalled & Bank Failure (Double-Tap)',
          importance: Importance.max,
          priority: Priority.high,
          linuxUrgency: LinuxNotificationUrgency.critical,
          payload: messageId != null ? 'msg:$messageId' : null,
          vibrationPattern: _patBlastStalled,
          actions: _msgActions(messageId),
        );
        return;
      case 'noc_watch':
        await showStandardAlert(title: title, body: body);
        return;
      default:
        await showUrgentAlert(title: title, body: body, messageId: messageId);
    }
  }

  List<AndroidNotificationAction>? _msgActions(String? messageId) {
    if (messageId == null || messageId.isEmpty) return null;
    return const [
      AndroidNotificationAction(
        'mark_read',
        'Mark Read',
        showsUserInterface: false,
        cancelNotification: true,
      ),
      AndroidNotificationAction(
        'snooze_30',
        'Snooze 30m',
        showsUserInterface: false,
        cancelNotification: true,
      ),
    ];
  }

  Future<void> showUrgentAlert({
    required String title,
    required String body,
    String? messageId,
    String? payload,
  }) async {
    final effPayload = payload ?? (messageId != null && messageId.isNotEmpty ? 'msg:$messageId' : null);
    await _show(
      title: title,
      body: body,
      channelId: 'emailbot_urgent',
      channelName: 'Critical NOC Act Now Alerts',
      importance: Importance.max,
      priority: Priority.high,
      linuxUrgency: LinuxNotificationUrgency.critical,
      payload: effPayload,
      vibrationPattern: _patActNow,
      actions: _msgActions(messageId),
    );
  }

  Future<void> showStandardAlert({
    required String title,
    required String body,
    String? payload,
  }) async {
    await _show(
      title: title,
      body: body,
      channelId: 'emailbot_watch',
      channelName: 'NOC Watch (Soft Tap)',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      linuxUrgency: LinuxNotificationUrgency.normal,
      payload: payload,
      vibrationPattern: _patWatch,
    );
  }

  Future<void> testSignature(String signalClass) async {
    await init();
    switch (signalClass) {
      case 'vip_boss':
        await showVipAlarm(
          actionId: 'sim_test',
          title: 'VIP Boss Signature (Double-Knock)',
          body: 'Short-short-LONG vibration rhythm so you recognize Eric without looking.',
        );
        break;
      case 'outage_storm':
        await showSignalAlert(
          signalClass: 'outage_storm',
          title: 'Outage Storm Signature (Triple Sonar)',
          body: 'Rapid triple-pulse alarm reserved for multi-server correlated outages.',
        );
        break;
      case 'blast_stalled':
        await showSignalAlert(
          signalClass: 'blast_stalled',
          title: 'Blast Stalled Signature (Double-Tap)',
          body: 'Crisp double-tap for stalled mega-blasts or bank SMS delivery failures.',
        );
        break;
      default:
        await showStandardAlert(
          title: 'NOC Watch Signature (Soft Tap)',
          body: 'Gentle single tap for routine Watch anomalies.',
        );
    }
  }

  Future<void> _show({
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required Importance importance,
    required Priority priority,
    required LinuxNotificationUrgency linuxUrgency,
    String? payload,
    Int64List? vibrationPattern,
    List<AndroidNotificationAction>? actions,
  }) async {
    if (!_ready) return;
    try {
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          importance: importance,
          priority: priority,
          enableVibration: true,
          vibrationPattern: vibrationPattern,
          playSound: true,
          category: importance == Importance.max
              ? AndroidNotificationCategory.alarm
              : AndroidNotificationCategory.status,
          visibility: NotificationVisibility.public,
          styleInformation: BigTextStyleInformation(body),
          actions: actions,
        ),
        linux: LinuxNotificationDetails(
          urgency: linuxUrgency,
          defaultActionName: 'Open',
        ),
      );
      _nextId++;
      await _plugin.show(
        id: _nextId,
        title: title,
        body: body,
        notificationDetails: details,
        payload: payload,
      );
    } catch (_) {}
  }

  Future<void> sendTestPush() => testSignature('vip_boss');
}
