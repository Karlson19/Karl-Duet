import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:emailbot_app/main.dart';
import 'package:emailbot_app/models/models.dart';
import 'package:emailbot_app/screens/command_center_screen.dart';
import 'package:emailbot_app/screens/duet_screen.dart';
import 'package:emailbot_app/screens/feed_screen.dart';
import 'package:emailbot_app/screens/queue_screen.dart';
import 'package:emailbot_app/screens/rules_studio_screen.dart';
import 'package:emailbot_app/screens/system_screen.dart';
import 'package:emailbot_app/screens/war_room_screen.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/theme/ops_theme.dart';

AppController _buildDenseController() {
  final c = AppController();
  c.initialized = true;
  c.wsConnected = true;
  c.status = BotStatus.fromJson({
    'user_email': 'alex@company.example.com',
    'timezone': 'Africa/Accra',
    'dry_run': false,
    'vip_auto_ack_enabled': true,
    'auto_archive_fyi': true,
    'auto_mark_fyi_read': true,
    'poll_interval_seconds': 45,
    'paused': false,
    'watch_quiet': false,
    'shift_mode': 'night_watch',
    'pending_count': 2,
    'open_followups_count': 2,
    'active_incidents_count': 3,
    'today_metrics': {
      'noc_act_now': 14,
      'noc_watch': 39,
      'noc_fyi': 812,
      'llm_calls': 18,
    },
  });
  c.pending = [
    PendingActionItem.fromJson({
      'id': 'act_1',
      'kind': 'vip_delayed_ack',
      'message_id': 'm1',
      'thread_id': 't1',
      'recipient': 'lead@company.example.com',
      'subject': 'Re: Daily SMSC Report — Expected counts for deadend1 and smsboc_kannel1',
      'draft_body': 'Well noted Sir, checking the deadend1/2 and smsboc_kannel counts now and will update you shortly.',
      'original_summary': 'Boss asked why deadend1/2 counts are lower than 1.4M.',
      'rule_name': 'Boss VIP Auto-Ack',
      'status': 'pending',
      'send_after': DateTime.now().toUtc().add(const Duration(seconds: 95)).toIso8601String(),
    }),
  ];
  c.followups = [
    FollowUpEntry.fromJson({
      'id': 'fu_1',
      'thread_id': 't1',
      'recipient': 'lead@company.example.com',
      'subject': 'Daily SMSC Report — deadend1/2 investigation follow-up',
      'summary': 'You acked earlier — share your findings.',
      'acked_at': DateTime.now().toUtc().subtract(const Duration(minutes: 45)).toIso8601String(),
      'remind_at': DateTime.now().toUtc().add(const Duration(minutes: 15)).toIso8601String(),
      'status': 'open',
      'reminded_count': 1,
    }),
  ];
  c.commitments = [
    CommitmentItem.fromJson({
      'id': 'cmt_1',
      'message_id': 'm2',
      'thread_id': 't2',
      'sender': 'Team Lead <lead@company.example.com>',
      'subject': 'Daily SMSC Report — @Alex please confirm counts',
      'excerpt': '@Alex Mensah please find out why the counts here on the report are lower.',
      'kind': 'mention',
      'due_hint': 'ASAP',
      'created_at': DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String(),
    }),
  ];
  c.predictions = [
    PredictiveWarning.fromJson({
      'id': 'p1',
      'kind': 'rate_spike',
      'severity': 'high',
      'title': 'Alert Velocity Spike — GTBank & CalBank SMS Delivery',
      'detail': '18 alerts in last 60m vs 2.1/hr 7d baseline (8.5× normal acceleration).',
      'latest_message_id': 'm3',
      'metric': '8.5× baseline',
    }),
    PredictiveWarning.fromJson({
      'id': 'p2',
      'kind': 'slow_bleed',
      'severity': 'medium',
      'title': 'Slow-Bleed Delivery Drop — FirstBankGH',
      'detail': '4 consecutive drops: 96% -> 91% -> 84% -> 76%.',
      'latest_message_id': 'm4',
      'metric': '-20% trend',
    }),
  ];
  c.brief = MorningBrief.fromJson({
    'generated_at': DateTime.now().toUtc().toIso8601String(),
    'lookback_hours': 16,
    'total_processed': 412,
    'fyi_count': 360,
    'act_now_groups': [
      {'subject': '[CRITICAL] Gekpenya-s13 — Load average 25.65', 'count': 6},
    ],
    'watch_groups': [
      {'subject': 'LOW SUBMIT!!! - SMS DELIVERY REPORT - GTBANK', 'count': 12},
    ],
  });
  c.preShiftBrief = PreShiftBrief.fromJson({
    'local_label': 'Tue 15 Dec, 06:45',
    'overnight_total': 285,
    'overnight_act_now': 4,
    'overnight_watch': 19,
    'open_incidents_count': 2,
    'open_commitments_count': 1,
    'proactive_boss_update': 'Good morning Sir,\nQuick 07:00 NOC morning check-in: all routes stable.',
    'proactive_whatsapp': '*NOC PRE-SHIFT BRIEF*\nOvernight: 285 mails',
  });
  c.missions = [
    WatchMission.fromJson({
      'id': 'msn_1',
      'title': 'Watch GTBank (< 80% ×2 for 6 hours)',
      'natural_instruction': 'Watch GTBank below 80% twice',
      'trigger_type': 'metric_threshold',
      'action_mode': 'alert_storm',
      'min_hits': 2,
      'hit_count': 1,
      'status': 'active',
      'last_match_summary': 'GTBank measured 74.2% (< 80% threshold)',
      'last_message_id': 'm5',
    }),
  ];
  c.inbox = [
    InboxItem.fromJson({
      'message_id': 'm1',
      'thread_id': 't1',
      'sender': 'Team Lead <lead@company.example.com>',
      'subject': 'Daily SMSC Report — Expected counts for deadend1 and smsboc_kannel1',
      'category': 'vip',
      'label_applied': '1 NOC Act now',
      'action_taken': 'vip_delayed_ack_queued',
      'summary': 'Boss asked to investigate lower SMSC counts and acknowledge immediately.',
      'processed_at': DateTime.now().toUtc().toIso8601String(),
    }),
    InboxItem.fromJson({
      'message_id': 'm2',
      'thread_id': 't2',
      'sender': 'NALO NOC <nalo-noc@nalovas.com>',
      'subject': 'LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY',
      'category': 'noc_act_now',
      'label_applied': '1 NOC Act now',
      'action_taken': 'noc_act_now_notified',
      'summary': 'Fidelity Bank hourly delivery dropped to 68.4% with 412 undelivered.',
      'processed_at': DateTime.now().toUtc().toIso8601String(),
    }),
  ];
  c.incidents = [
    IncidentItem.fromJson({
      'key': 'server:gekpenya-s13',
      'title': 'ServiceMonitor · Gekpenya-s13 High Load Average',
      'kind': 'server',
      'status': 'active',
      'severity': 'critical',
      'occurrence_count': 7,
      'flap_count': 3,
      'first_seen': DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String(),
      'last_seen': DateTime.now().toUtc().toIso8601String(),
      'latest_message_id': 'm2',
      'latest_subject': '[CRITICAL] Gekpenya-s13 — Load average 25.65',
      'latest_summary': 'Load average spiked on Gekpenya-s13 with missing kannel log timestamp.',
      'entities': [
        {'type': 'server', 'value': 'Gekpenya-s13'},
        {'type': 'ip', 'value': '198.51.100.42'},
      ],
    }),
  ];
  c.correlations = [
    CorrelatedCluster.fromJson({
      'id': 'rca_1',
      'title': 'Gekpenya-s13 → GTBANK, FIDELITY, CALBANK',
      'probable_root_cause': 'Upstream alert on Gekpenya-s13 preceded 4 downstream bank delivery drops.',
      'confidence': 'high',
      'status': 'active',
      'alert_count': 9,
      'duration_minutes': 18,
      'started_at': DateTime.now().toUtc().toIso8601String(),
      'root_message_id': 'm2',
      'impacted_hosts': ['Gekpenya-s13'],
      'impacted_banks': ['GTBANK', 'FIDELITY'],
    }),
  ];
  c.blasts = [
    BlastCampaignItem.fromJson({
      'job_key': 'bulk.999',
      'job_id': 'bulk.999.20261215',
      'account': 'ecobankccentre_corporate_alerts',
      'latest_message_id': 'm2',
      'total': 250000,
      'delivered': 75300,
      'delivered_pct': 30.1,
      'ack_pct': 10.0,
      'failed_pct': 4.2,
      'snapshot_count': 3,
      'status': 'stalled',
      'is_stalled': true,
      'delta_delivered': 300,
      'delta_pct': 0.1,
      'rate_per_min': 20.0,
      'sparkline': [29.8, 30.0, 30.1],
    }),
  ];
  c.monitors = [
    MonitoredEndpoint.fromJson({
      'id': 'mon_1',
      'name': 'Production API Health Check',
      'url': 'https://api.service.example.com/v1/health/deep',
      'method': 'GET',
      'expected_status': 200,
      'enabled': true,
      'last_status': 'up',
      'last_code': 200,
      'last_latency_ms': 142,
      'uptime_pct': 99.94,
      'total_checks': 1240,
    }),
  ];
  c.opsEvents = [
    OpsEventItem.fromJson({
      'id': 'ops_1',
      'kind': 'maintenance',
      'title': 'MTN Ghana Core SMPP Switch Upgrade Window',
      'entity': 'MTN',
      'starts_at': DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String(),
      'ends_at': DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String(),
      'silence_alerts': true,
      'status': 'scheduled',
    }),
  ];
  c.weeklyDigest = WeeklyDigestData.fromJson({
    'week_label': 'Dec 09 – Dec 15',
    'days': 7,
    'total_triaged': 3412,
    'noise_crushed': 3120,
    'hours_saved': 14.2,
    'incidents_handled': 18,
    'recovered_count': 16,
    'avg_mttr_minutes': 12,
    'blasts_monitored': 9,
    'blasts_stalled': 1,
    'vip_sla_pct': 100,
    'avg_vip_ack_seconds': 52,
    'report_text': 'Weekly Proof of Work Summary',
  });
  c.writingDna = WritingDnaProfile.fromJson({
    'enabled': true,
    'sample_count': 28,
    'overall_style': 'Concise Ghanaian NOC engineer voice.',
    'bucket_counts': {'boss': 9, 'teammate': 12, 'client': 7},
    'boss_voice': {'greeting_examples': ['Well noted Sir,'], 'tone_summary': 'Crisp'},
  });
  c.memories = [
    JarvisMemoryItem.fromJson({
      'id': 'mem_1',
      'category': 'person',
      'subject_key': 'Bash',
      'content': 'Bash owns the testbed server and handles Kannel SMSC counts.',
      'source': 'user',
    }),
  ];
  c.tribalOwners = [
    TribalOwnerItem.fromJson({
      'id': 'trb_1',
      'topic_key': 'deadend1',
      'topic_label': 'deadend1',
      'owner_name': 'Bash Adelaide',
      'owner_email': 'teammate@company.example.com',
      'mention_count': 6,
      'last_subject': 'Daily SMSC Report',
      'sample_snippet': 'Restarted deadend1 bearerbox',
    }),
  ];
  c.slaRadar = SlaRadarData.fromJson({
    'overall_status': 'red',
    'critical_count': 1,
    'elevated_count': 0,
    'total_open': 1,
    'items': [
      {
        'id': 'fu_1',
        'source': 'followup',
        'message_id': 'm1',
        'person': 'lead@company.example.com',
        'subject': 'Daily SMSC Report — deadend1 count investigation',
        'summary': 'Waiting on findings.',
        'is_boss': true,
        'minutes_waiting': 64,
        'risk': 'critical',
        'stage_label': 'Acked 64m ago · Send interim update NOW',
      },
    ],
  });
  c.personalTasks = [
    PersonalTaskItem.fromJson({
      'id': 'tsk_1',
      'title': 'Check production server logs and verify latency',
      'notes': '',
      'priority': 'high',
      'category': 'personal',
      'remind_at': DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String(),
      'reminded': false,
      'status': 'open',
    }),
  ];
  return c;
}

Future<void> _pumpNarrowScreen(WidgetTester tester, Widget child, {double textScale = 1.0}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };

  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: OpsTheme.dark(),
        builder: (ctx, w) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(textScale)),
          child: w!,
        ),
        home: Scaffold(body: child),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));

    // Scroll down a couple times if scrollable so off-screen cards also lay out!
    final scrollables = find.byType(Scrollable);
    if (scrollables.evaluate().isNotEmpty) {
      for (var i = 0; i < 4; i++) {
        await tester.drag(scrollables.first, const Offset(0, -450), warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 120));
      }
    }
  } finally {
    FlutterError.onError = oldHandler;
  }

  final overflowErrors = errors
      .where((e) => e.exceptionAsString().contains('overflowed'))
      .map((e) => e.toString().split('\n').take(12).join('\n'))
      .toList();
  expect(overflowErrors, isEmpty, reason: 'Found RenderFlex overflows:\n${overflowErrors.join("\n===\n")}');
}

void main() {
  testWidgets('Radar / CommandCenter has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(
      tester,
      CommandCenterScreen(controller: c, onNavigate: (_, {feedFilter}) {}),
      textScale: 1.15,
    );
  });

  testWidgets('WarRoom all 5 tabs have zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final errors = <FlutterErrorDetails>[];
    final oldHandler = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details);
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: OpsTheme.dark(),
          builder: (ctx, w) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(textScaler: const TextScaler.linear(1.15)),
            child: w!,
          ),
          home: Scaffold(body: WarRoomScreen(controller: c)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      for (final tab in ['Blasts (1!)', 'Monitors (1)', 'Impact', 'Runbook (0)']) {
        final f = find.text(tab);
        if (f.evaluate().isNotEmpty) {
          await tester.ensureVisible(f);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(f, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 350));
          final scrollables = find.byType(ListView);
          if (scrollables.evaluate().isNotEmpty) {
            await tester.drag(scrollables.first, const Offset(0, -400), warnIfMissed: false);
            await tester.pump(const Duration(milliseconds: 150));
          }
        }
      }
    } finally {
      FlutterError.onError = oldHandler;
    }
    final overflows = errors
        .where((e) => e.exceptionAsString().contains('overflowed'))
        .map((e) => e.exceptionAsString())
        .toList();
    expect(overflows, isEmpty, reason: 'WarRoom tab overflows:\n${overflows.join("\n")}');
  });

  testWidgets('QueueScreen has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(tester, QueueScreen(controller: c), textScale: 1.15);
  });

  testWidgets('FeedScreen has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(tester, FeedScreen(controller: c), textScale: 1.15);
  });

  testWidgets('DuetScreen has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(tester, DuetScreen(controller: c), textScale: 1.15);
  });

  testWidgets('RulesStudioScreen has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(tester, RulesStudioScreen(controller: c), textScale: 1.15);
  });

  testWidgets('SystemScreen has zero overflows at 360dp', (tester) async {
    final c = _buildDenseController();
    addTearDown(c.dispose);
    await _pumpNarrowScreen(tester, SystemScreen(controller: c), textScale: 1.15);
  });

  testWidgets('App bottom nav and modal sheets stay strictly above Android 48dp system nav bar',
      (tester) async {
    final c = _buildDenseController();
    c.api.baseUrl = 'https://example.invalid';
    c.api.authToken = 'test-token';
    addTearDown(c.dispose);

    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: 32, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 48);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetPadding();
      tester.view.resetViewPadding();
    });

    final errors = <FlutterErrorDetails>[];
    final oldHandler = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details);
    try {
      await tester.pumpWidget(EmailBotApp(controller: c));
      await tester.pump(const Duration(milliseconds: 500));

      // Verify the root Navigator itself terminates cleanly at y = 832 - 48 = 784
      final navRect = tester.getRect(find.byType(Navigator));
      expect(navRect.bottom, equals(784.0));

      // Verify bottom navigation bar tabs sit strictly above the 48dp Android nav bar (y <= 784)
      final radarTab = find.text('Radar');
      expect(radarTab, findsOneWidget);
      final tabRect = tester.getRect(radarTab);
      expect(
        tabRect.bottom,
        lessThanOrEqualTo(784.0),
        reason: 'Bottom bar tab must stay above 48dp Android 3-button nav bar (bottom=${tabRect.bottom})',
      );

      // Verify a modal bottom sheet inside EmailBotApp also stays strictly above the 48dp Android nav bar
      final navContext = tester.element(radarTab);
      showModalBottomSheet<void>(
        context: navContext,
        useSafeArea: true,
        builder: (_) => const Padding(
          padding: EdgeInsets.all(16),
          child: Text('SHEET_BOTTOM_MARKER'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final marker = find.text('SHEET_BOTTOM_MARKER');
      expect(marker, findsOneWidget);
      final markerRect = tester.getRect(marker);
      expect(
        markerRect.bottom,
        lessThanOrEqualTo(784.0),
        reason: 'Modal bottom sheet must stay above 48dp Android 3-button nav bar (bottom=${markerRect.bottom})',
      );
    } finally {
      FlutterError.onError = oldHandler;
    }
    final overflows = errors
        .where((e) => e.exceptionAsString().contains('overflowed'))
        .map((e) => e.exceptionAsString())
        .toList();
    expect(overflows, isEmpty, reason: 'Found overflows under 48dp inset:\n${overflows.join("\n")}');
  });
}
