import 'package:emailbot_app/main.dart';
import 'package:emailbot_app/models/models.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders Command Center with live KPI cards and VIP countdown banner', (tester) async {
    final controller = AppController()
      ..initialized = true
      ..wsConnected = true
      ..api.baseUrl = 'http://127.0.0.1:8080'
      ..api.authToken = 'test-token'
      ..status = const BotStatus(
        version: '0.1.0',
        userEmail: 'alex@company.example.com',
        vipAutoAckEnabled: false,
        autoArchiveFyi: false,
        dryRun: false,
        pollIntervalSeconds: 45,
        paused: false,
        watchQuiet: false,
        openPendingCount: 1,
        openFollowupCount: 1,
        wsClients: 1,
        todayMetrics: {'noc_act_now': 2, 'noc_watch': 5, 'noc_fyi': 42, 'llm_calls': 3},
        activeCooldowns: [],
      )
      ..pending = [
        PendingActionItem(
          id: 'sim_1',
          kind: 'vip_delayed_ack',
          messageId: 'sim_msg_1',
          threadId: 'sim_thr_1',
          recipient: 'lead@company.example.com',
          cc: '',
          subject: 'Re: Daily SMSC Report',
          draftId: '',
          draftBody: 'Well noted Sir, checking the report counts now.',
          originalSummary: 'Boss asked to investigate lower SMSC counts.',
          ruleName: 'Team Lead',
          status: 'pending',
          sendAfter: DateTime.now().toUtc().add(const Duration(seconds: 95)),
          expiresAt: DateTime.now().toUtc().add(const Duration(hours: 2)),
          createdAt: DateTime.now().toUtc(),
        ),
      ]
      ..brief = const MorningBrief(
        generatedAt: '2026-12-15T08:30:00Z',
        lookbackHours: 16,
        totalProcessed: 49,
        fyiCount: 42,
        actNowGroups: [BriefGroup(subject: '[CRITICAL] Zanmareka-TheBoss', count: 2)],
        watchGroups: [BriefGroup(subject: 'LOW SUBMIT!!! - FIDELITY', count: 5)],
      );

    await tester.pumpWidget(EmailBotApp(controller: controller));
    await tester.pump();

    expect(find.text('alex@company.example.com'), findsOneWidget);
    expect(find.text('SHIFT AUTOPILOT'), findsOneWidget);
    expect(find.text('VIP AUTO-ACK QUEUED'), findsOneWidget);
    expect(find.text('Cancel Auto-Ack'), findsOneWidget);

    await tester.drag(find.byType(ListView).first, const Offset(0, -300));
    await tester.pump();
    expect(find.text('1 NOC ACT NOW'), findsOneWidget);

    controller.dispose();
  });

  test('model deserialization handles backend payloads cleanly', () {
    final item = InboxItem.fromJson({
      'message_id': 'm1',
      'thread_id': 't1',
      'sender': 'nalo-noc@nalovas.com',
      'subject': 'BLAST UPDATE for ecobankccentre',
      'category': 'noc_watch',
      'label_applied': '2 NOC Watch',
      'action_taken': 'noc_watch_notified',
      'summary': 'Blast ecobankccentre: 1,587,683 total | Deliv 29.22%',
      'processed_at': '2026-12-15T09:20:45+00:00',
    });
    expect(item.category, 'noc_watch');
    expect(item.summary, contains('1,587,683'));

    final inc = IncidentItem.fromJson({
      'key': 'server:bulksms-01',
      'title': 'Load Balancer · bulksms-01',
      'kind': 'server',
      'status': 'recovered',
      'severity': 'critical',
      'occurrence_count': 2,
      'flap_count': 0,
      'recovery_minutes': 12,
      'latest_message_id': 'm2',
      'latest_subject': 'LOAD BALANCER ALERT - Server ADDED',
      'latest_summary': 'Normalized',
      'latest_sender': 'noc@nalovas.com',
      'entities': [
        {'type': 'server', 'value': 'bulksms-01'},
      ],
    });
    expect(inc.status, 'recovered');
    expect(inc.recoveryMinutes, 12);
    expect(inc.entities.first.value, 'bulksms-01');
  });
}
