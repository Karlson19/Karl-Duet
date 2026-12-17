import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

typedef NotificationActionCallback = Future<void> Function(String actionId, String? payload);

/// Cross-platform native OS heads-up pop-up push notifications with Lock-Screen inline
/// actions, Karl Duet branding, and distinct tactile alert signatures per severity class.
class NotificationService {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  int _nextId = 1000;
  NotificationActionCallback? onActionTap;

  /// The notification itself was tapped: show what it is about.
  void Function(String payload)? onOpen;

  bool get isReady => _ready;

  // Fresh _pop_v3 channel IDs guarantee Android / Samsung One UI upgrades importance
  // to HIGH/MAX (heads-up pop-up banner + lock-screen wakeup) immediately on install.
  static const String _chVipBoss = 'karl_duet_vip_boss_pop_v3';
  static const String _chOutageStorm = 'karl_duet_outage_storm_pop_v3';
  static const String _chBlastStalled = 'karl_duet_blast_stalled_pop_v3';
  static const String _chActNow = 'karl_duet_act_now_pop_v3';
  static const String _chWatch = 'karl_duet_watch_pop_v3';

  static const List<String> _legacyChannels = [
    'karl_duet_vip_boss_v2',
    'karl_duet_outage_storm',
    'karl_duet_blast_stalled',
    'emailbot_urgent',
    'emailbot_watch',
  ];

  // Distinct pocket-recognizable vibration signatures (ms: [delay, vib, pause, vib...])
  static final Int64List _patVipBoss = Int64List.fromList([0, 140, 110, 140, 260, 480]);
  static final Int64List _patOutageStorm = Int64List.fromList([0, 200, 90, 200, 90, 200, 90, 500]);
  static final Int64List _patBlastStalled = Int64List.fromList([0, 320, 170, 320]);
  static final Int64List _patActNow = Int64List.fromList([0, 240, 140, 240]);
  static final Int64List _patWatch = Int64List.fromList([0, 110]);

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
          if (aid != null && aid.isNotEmpty) {
            onActionTap?.call(aid, resp.payload);
          } else if (resp.payload?.isNotEmpty ?? false) {
            onOpen?.call(resp.payload!);
          }
        },
      );
      // Opened by a tap while the app was closed
      final start = await _plugin.getNotificationAppLaunchDetails();
      final tapped = start?.notificationResponse;
      if (start?.didNotificationLaunchApp == true &&
          (tapped?.actionId ?? '').isEmpty &&
          (tapped?.payload ?? '').isNotEmpty) {
        onOpen?.call(tapped!.payload!);
      }

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final androidImpl =
            _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await androidImpl?.requestNotificationsPermission();
        if (androidImpl != null) {
          await _registerPopUpChannels(androidImpl);
        }
      }
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  Future<void> _registerPopUpChannels(AndroidFlutterLocalNotificationsPlugin androidImpl) async {
    for (final oldId in _legacyChannels) {
      try {
        await androidImpl.deleteNotificationChannel(channelId: oldId);
      } catch (_) {}
    }

    final channels = [
      AndroidNotificationChannel(
        _chVipBoss,
        'Answers to VIPs',
        description: 'Heads-up pop-up banner + lock-screen alarm for VIP / Boss emails.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: _patVipBoss,
        enableLights: true,
        ledColor: const Color(0xFFE07352),
        showBadge: true,
      ),
      AndroidNotificationChannel(
        _chOutageStorm,
        'Big outages',
        description: 'Heads-up pop-up alert for correlated multi-server outages.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: _patOutageStorm,
        enableLights: true,
        ledColor: const Color(0xFFEF4444),
        showBadge: true,
      ),
      AndroidNotificationChannel(
        _chBlastStalled,
        'Campaigns that stopped',
        description: 'Heads-up pop-up alert for stalled SMS blasts and bank delivery drops.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: _patBlastStalled,
        enableLights: true,
        ledColor: const Color(0xFFF97316),
        showBadge: true,
      ),
      AndroidNotificationChannel(
        _chActNow,
        'Urgent and reminders',
        description: 'Heads-up pop-up alerts for critical NOC items, SLA warnings, and reminders.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: _patActNow,
        enableLights: true,
        ledColor: const Color(0xFFEF4444),
        showBadge: true,
      ),
      AndroidNotificationChannel(
        _chWatch,
        'Worth watching',
        description: 'Heads-up pop-up banner for Watch-tier NOC alerts.',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
        vibrationPattern: _patWatch,
        enableLights: true,
        ledColor: const Color(0xFFEAB308),
        showBadge: true,
      ),
    ];

    for (final ch in channels) {
      try {
        await androidImpl.createNotificationChannel(ch);
      } catch (_) {}
    }
  }

  /// High-priority VIP Boss Double-Knock Pop-Up Alarm with lock-screen [Cancel Auto-Ack] & [Send Now].
  Future<void> showVipAlarm({
    required String actionId,
    required String title,
    required String body,
    String threadId = '',
  }) async {
    await _show(
      title: title,
      body: body,
      channelId: _chVipBoss,
      channelName: 'Answers to VIPs',
      subText: 'VIP',
      accentColor: const Color(0xFFE07352),
      importance: Importance.max,
      priority: Priority.max,
      fullScreenIntent: true,
      linuxUrgency: LinuxNotificationUrgency.critical,
      payload: 'action:$actionId${threadId.isEmpty ? '' : '|thread:$threadId'}',
      vibrationPattern: _patVipBoss,
      actions: const [
        AndroidNotificationAction(
          'cancel_ack',
          'Stop it',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          'send_ack',
          'Send now',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );
  }

  /// Dispatch a heads-up pop-up notification routed to the exact channel & signature for [signalClass].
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
          channelId: _chOutageStorm,
          channelName: 'Big outages',
          subText: 'Outage',
          accentColor: const Color(0xFFEF4444),
          importance: Importance.max,
          priority: Priority.max,
          fullScreenIntent: true,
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
          channelId: _chBlastStalled,
          channelName: 'Campaigns that stopped',
          subText: 'Sending stopped',
          accentColor: const Color(0xFFF97316),
          importance: Importance.max,
          priority: Priority.max,
          linuxUrgency: LinuxNotificationUrgency.critical,
          payload: messageId != null ? 'msg:$messageId' : null,
          vibrationPattern: _patBlastStalled,
          actions: _msgActions(messageId),
        );
        return;
      case 'noc_watch':
        await showStandardAlert(title: title, body: body, messageId: messageId);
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
        'Mark read',
        showsUserInterface: false,
        cancelNotification: true,
      ),
      AndroidNotificationAction(
        'snooze_30',
        'In 30 minutes',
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
    String subText = 'Act now',
  }) async {
    final effPayload = payload ?? (messageId != null && messageId.isNotEmpty ? 'msg:$messageId' : null);
    await _show(
      title: title,
      body: body,
      channelId: _chActNow,
      channelName: 'Urgent and reminders',
      subText: subText,
      accentColor: const Color(0xFFEF4444),
      importance: Importance.max,
      priority: Priority.max,
      linuxUrgency: LinuxNotificationUrgency.critical,
      payload: effPayload,
      vibrationPattern: _patActNow,
      actions: _msgActions(messageId),
    );
  }

  Future<void> showStandardAlert({
    required String title,
    required String body,
    String? messageId,
    String? payload,
  }) async {
    final effPayload = payload ?? (messageId != null && messageId.isNotEmpty ? 'msg:$messageId' : null);
    await _show(
      title: title,
      body: body,
      channelId: _chWatch,
      channelName: 'Worth watching',
      subText: 'To watch',
      accentColor: const Color(0xFFEAB308),
      importance: Importance.high,
      priority: Priority.high,
      linuxUrgency: LinuxNotificationUrgency.normal,
      payload: effPayload,
      vibrationPattern: _patWatch,
      actions: _msgActions(messageId),
    );
  }

  Future<void> testSignature(String signalClass) async {
    await init();
    switch (signalClass) {
      case 'vip_boss':
        await showVipAlarm(
          actionId: 'sim_test',
          title: 'VIP Boss Pop-Up (Double-Knock)',
          body: 'Heads-up pop-up banner with Cancel Auto-Ack & Send Now actions.',
        );
        break;
      case 'outage_storm':
        await showSignalAlert(
          signalClass: 'outage_storm',
          title: 'Outage Storm Pop-Up (Triple Sonar)',
          body: 'High-priority pop-up alert for multi-server correlated outages.',
        );
        break;
      case 'blast_stalled':
        await showSignalAlert(
          signalClass: 'blast_stalled',
          title: 'Blast Stalled Pop-Up (Double-Tap)',
          body: 'Heads-up banner for stalled mega-blasts or bank delivery drops.',
        );
        break;
      default:
        await showStandardAlert(
          title: 'NOC Watch Pop-Up (Soft Tap)',
          body: 'Heads-up pop-up banner for Watch-tier NOC alerts.',
        );
    }
  }

  Future<void> _show({
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String subText,
    required Color accentColor,
    required Importance importance,
    required Priority priority,
    bool fullScreenIntent = false,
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
          ticker: title,
          subText: subText,
          color: accentColor,
          largeIcon: const DrawableResourceAndroidBitmap('@mipmap/ic_launcher'),
          autoCancel: true,
          enableVibration: true,
          vibrationPattern: vibrationPattern,
          enableLights: true,
          ledColor: accentColor,
          ledOnMs: 600,
          ledOffMs: 400,
          playSound: true,
          fullScreenIntent: fullScreenIntent,
          category: AndroidNotificationCategory.message,
          visibility: NotificationVisibility.public,
          styleInformation: BigTextStyleInformation(
            body,
            contentTitle: title,
            summaryText: subText,
          ),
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
