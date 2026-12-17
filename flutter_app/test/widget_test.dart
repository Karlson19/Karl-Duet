import 'package:emailbot_app/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('mail and problems are read from what the server sends', () {
    final item = InboxItem.fromJson({
      'message_id': 'm1',
      'thread_id': 't1',
      'sender': 'noc@example.com',
      'subject': 'Update for a campaign',
      'category': 'noc_watch',
      'label_applied': '2 NOC Watch',
      'action_taken': 'noc_watch_notified',
      'summary': 'Campaign: 1,587,683 total | Deliv 29.22%',
      'processed_at': '2026-12-15T09:20:45+00:00',
    });
    expect(item.category, 'noc_watch');
    expect(item.summary, contains('1,587,683'));

    final inc = IncidentItem.fromJson({
      'key': 'server:north-13',
      'title': 'Load balancer, north-13',
      'kind': 'server',
      'status': 'recovered',
      'severity': 'critical',
      'occurrence_count': 2,
      'flap_count': 0,
      'recovery_minutes': 12,
      'latest_message_id': 'm2',
      'latest_subject': 'LOAD BALANCER ALERT - Server ADDED',
      'latest_summary': 'Normalized',
      'latest_sender': 'noc@example.com',
      'entities': [
        {'type': 'server', 'value': 'north-13'},
      ],
    });
    expect(inc.status, 'recovered');
    expect(inc.recoveryMinutes, 12);
    expect(inc.entities.first.value, 'north-13');
  });
}
