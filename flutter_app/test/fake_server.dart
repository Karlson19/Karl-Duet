import 'dart:convert';

import 'package:emailbot_app/services/emailbot_api.dart';
import 'package:emailbot_app/state/app_controller.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A server with a busy day on it. Invented people and companies only.
class FakeServer {
  FakeServer({this.down = false, this.quiet = false});

  /// Answers nothing, like a server that can't be reached.
  bool down;

  /// A day with nothing in it.
  bool quiet;

  /// Every request, as "POST /api/…", and the bodies that came with them.
  final List<String> asked = [];
  final List<Map<String, dynamic>> bodies = [];

  /// Conversations whose reply can't be written.
  final Set<String> cannotWrite = {};
  final List<Map<String, dynamic>> drafts = [];

  late final EmailBotApi api = EmailBotApi(
    baseUrl: 'http://server.test',
    authToken: 'test',
    client: MockClient(_answer),
  );

  /// A controller that has loaded everything, without timers or sockets.
  Future<AppController> controller() async {
    final c = AppController(api: api)..initialized = true;
    await c.refreshAll();
    await c.loadRest();
    return c;
  }

  Iterable<String> get posts => asked.where((a) => a.startsWith('POST'));

  static String _at(Duration ago) => DateTime.now().toUtc().subtract(ago).toIso8601String();

  Map<String, dynamic> draft(String thread) => {
        'id': 'draft-$thread',
        'kind': 'approval_draft',
        'message_id': 'last-$thread',
        'thread_id': thread,
        'recipient': 'ama.mensah@coastalbank.example',
        'subject': 'Re: ${_rows[thread]?['subject'] ?? 'Your mail'}',
        'draft_body': 'Hello Ama,\n\nThe delay came from one of the two network routes. We moved your traffic to the '
            'other one at 14:10 and every message since then was delivered.\n\nI will send the full numbers for today '
            'before 18:00.\n\nBest regards',
        'status': 'pending',
        'created_at': _at(const Duration(minutes: 2)),
      };

  static final Map<String, Map<String, dynamic>> _rows = {
    't1': {
      'thread_id': 't1',
      'subject': 'Delayed one-time passwords since this morning',
      'title': 'Coastal Bank asks why passwords arrive late',
      'summary': 'Ama asks for the cause and when it will be fixed. Kofi found a slow route, but nobody has told her yet.',
      'suggestion': 'Tell her the cause and that traffic was moved.',
      'last_name': 'Ama Mensah',
      'last_text': 'Any update on this please? Our branches are calling.',
      'client': 'Coastal Bank',
      'state': 'client_waiting',
      'section': 'clients',
      'urgency': 'act_now',
      'last_at': _at(const Duration(minutes: 48)),
      'waiting_since': _at(const Duration(hours: 2, minutes: 10)),
    },
    't2': {
      'thread_id': 't2',
      'subject': 'Sender name for the new campaign',
      'title': 'Kofi needs your yes for a new sender name',
      'summary': 'The form is complete. He only needs your approval before noon.',
      'suggestion': 'Say yes.',
      'last_name': 'Kofi Boateng',
      'last_text': 'Form attached, kindly approve.',
      'state': 'yours',
      'section': 'yours',
      'last_at': _at(const Duration(hours: 3)),
    },
    't3': {
      'thread_id': 't3',
      'subject': 'Invoice for November',
      'title': 'Harbour Insurance wants the November invoice again',
      'summary': 'The first copy had the wrong address on it.',
      'last_name': 'Esi Owusu',
      'last_text': 'Please resend with the new address.',
      'client': 'Harbour Insurance',
      'state': 'yours',
      'section': 'yours',
      'last_at': _at(const Duration(hours: 26)),
    },
    't4': {
      'thread_id': 't4',
      'subject': 'Test account for Harbour Insurance',
      'summary': 'You sent the details and wait for their test.',
      'last_name': 'You',
      'last_text': 'Here are the details for your test.',
      'client': 'Harbour Insurance',
      'state': 'waiting',
      'section': 'waiting',
      'last_at': _at(const Duration(days: 2)),
    },
    't5': {
      'thread_id': 't5',
      'subject': 'Monthly traffic report',
      'summary': 'Kofi answered the client with the report this morning.',
      'last_name': 'Kofi Boateng',
      'last_text': 'Please find the report attached.',
      'owner': 'Kofi Boateng',
      'state': 'handled',
      'section': 'done',
      'last_at': _at(const Duration(hours: 5)),
    },
  };

  Map<String, dynamic> _row(Map<String, dynamic> r) =>
      {...r, 'draft_id': drafts.where((d) => d['thread_id'] == r['thread_id']).map((d) => d['id']).firstOrNull ?? ''};

  Future<http.Response> _answer(http.Request req) async {
    final path = req.url.path;
    asked.add('${req.method} $path');
    final body = req.body.isEmpty ? <String, dynamic>{} : (jsonDecode(req.body) as Map).cast<String, dynamic>();
    if (req.method != 'GET') bodies.add(body);
    if (down) throw http.ClientException('Connection refused', req.url);
    final got = _route(req.method, path, req.url.queryParameters, body);
    if (got == null) return http.Response('{"detail": "Not found"}', 404);
    if (got is int) return http.Response('{"detail": "Every AI is busy right now. Try again in a minute."}', got);
    return http.Response.bytes(utf8.encode(jsonEncode(got)), 200, headers: {'content-type': 'application/json'});
  }

  Object? _route(String method, String path, Map<String, String> q, Map<String, dynamic> body) {
    if (path.contains('/attachments/analyze')) {
      return {
        'items': [
          {
            'attachment_id': 'a1',
            'filename': 'numbers.xlsx',
            'mime_type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            'size': 18200,
            'analysis': {
              'kind': 'table',
              'summary': 'Deliveries by hour. 41,200 sent, 39,876 delivered. The drop is between 09:00 and 14:00.',
              'key_findings': ['2,210 of 4,100 delivered at 09:00', 'Back to normal from 15:00'],
              'extracted_text': 'Hour  Sent  Delivered\n09:00  4100  2210\n10:00  4300  2350\n15:00  4250  4249',
            },
          },
        ],
      };
    }
    if (path.endsWith('/playbook') || path.endsWith('/playbook/step')) return _plan;
    if (path.endsWith('/thread')) {
      return {
        'thread_id': 'machine1',
        'message_count': 1,
        'teammate_replied': {'replied': true, 'by': 'Kofi Boateng', 'at': _at(const Duration(minutes: 30))},
        'messages': [],
      };
    }
    if (path.endsWith('/deja-vu')) {
      return {
        'has_deja_vu': true,
        'headline': 'This came up 4 times this month. Kofi Boateng solved it each time.',
        'past_count': 4,
        'likely_owners': [
          {'id': 'k1', 'topic_key': 'north-13', 'topic_label': 'north-13', 'owner_name': 'Kofi Boateng', 'owner_email': 'kofi@example.com'},
        ],
      };
    }
    if (method == 'GET' && RegExp(r'^/api/messages/[^/]+$').hasMatch(path)) return _report;
    if (method == 'POST') {
      final start = RegExp(r'^/api/conversations/(\w+)/start$').firstMatch(path);
      if (start != null) {
        final id = start[1]!;
        if (cannotWrite.contains(id)) return 503;
        drafts.removeWhere((d) => d['thread_id'] == id);
        drafts.add(draft(id));
        return {'action': draft(id), 'missing': id == 't1' ? 'I could not find today’s final numbers.' : ''};
      }
      final pending = RegExp(r'^/api/pending/([\w-]+)/(\w+)$').firstMatch(path);
      if (pending != null) {
        final d = drafts.firstWhere((d) => d['id'] == pending[1], orElse: () => {});
        if (pending[2] == 'revise') {
          final words = '${body['instruction']}';
          d['draft_body'] = words.startsWith('raw:') ? words.substring(4).trim() : 'Shorter: traffic was moved at 14:10.';
          return {'action': d};
        }
        drafts.remove(d);
        return {'message': 'Sent.'};
      }
      return {'message': 'Done.', 'checked': 2, 'added': 1, 'marked_read': 3, 'status': 'ok', 'items': []};
    }
    final conversation = RegExp(r'^/api/conversations/(\w+)$').firstMatch(path);
    if (conversation != null) return _conversation(conversation[1]!);
    if (path.endsWith('/whatsapp')) return {'whatsapp_text': '*Report*\nAll good'};
    if (quiet) return _nothing(path);
    return switch (path) {
      '/api/status' => _status,
      '/api/pending' => {'items': drafts},
      '/api/today' => _today,
      '/api/conversations' => _list(q['view'] ?? 'yours', q['q'] ?? ''),
      '/api/gmail/search' => {
          'items': [
            {'message_id': 'g1', 'subject': 'Old contract with Coastal Bank', 'sender': 'Ama Mensah', 'snippet': 'The signed copy', 'received_at': _at(const Duration(days: 90))},
          ],
        },
      '/api/incidents' => {'items': _incidents},
      '/api/monitors' => {'items': _monitors},
      '/api/blasts' => {'items': _blasts},
      '/api/predictions' => {
          'items': [
            {
              'id': 'p1',
              'kind': 'slow_bleed',
              'severity': 'medium',
              'title': 'Delivery for Harbour Insurance is slipping',
              'detail': 'It went from 96% to 91%, 84% and 76% in the last four hours.',
              'latest_message_id': 'm4',
              'metric': '-20%',
            },
          ],
        },
      '/api/correlations' => {
          'items': [
            {
              'id': 'c1',
              'title': 'Server north-13 and three banks',
              'probable_root_cause': 'The server slowed down first, then delivery for three banks dropped.',
              'confidence': 'high',
              'status': 'active',
              'alert_count': 9,
              'duration_minutes': 18,
              'started_at': _at(const Duration(minutes: 18)),
              'root_message_id': 'm2',
              'impacted_hosts': ['north-13'],
              'impacted_banks': ['Coastal Bank'],
            },
          ],
        },
      '/api/inbox' => {'items': _inbox},
      '/api/missions' => {
          'items': [
            {
              'id': 'w1',
              'title': 'Coastal Bank',
              'natural_instruction': 'Tell me if delivery for Coastal Bank drops below 80% twice',
              'trigger_type': 'metric',
              'action_mode': 'alert',
              'min_hits': 2,
              'hit_count': 1,
              'status': 'active',
              'expires_at': DateTime.now().toUtc().add(const Duration(hours: 5)).toIso8601String(),
            },
          ],
        },
      '/api/ops-events' => {
          'items': [
            {
              'id': 'o1',
              'kind': 'maintenance',
              'title': 'Network upgrade',
              'entity': 'North route',
              'starts_at': _at(const Duration(minutes: 20)),
              'ends_at': DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String(),
              'silence_alerts': true,
              'status': 'scheduled',
            },
          ],
        },
      '/api/tasks' || '/api/personal-tasks' => {
          'items': [
            {
              'id': 'r1',
              'title': 'Call the landlord about the meter',
              'remind_at': DateTime.now().toUtc().add(const Duration(hours: 3)).toIso8601String(),
              'status': 'open',
            },
          ],
        },
      '/api/runbook' => {
          'items': [
            {
              'id': 'f1',
              'keyword': 'north-13, kannel',
              'title': 'Queue stops on north-13',
              'steps': 'Look at the queue, check the connection to the network, then restart the service.',
              'reply_template': 'The connection is back and the queue is clearing.',
            },
          ],
        },
      '/api/tribal' || '/api/tribal-owners' || '/api/knowledge/owners' => {
          'items': [
            {'id': 'k1', 'topic_key': 'north-13', 'topic_label': 'north-13', 'owner_name': 'Kofi Boateng', 'owner_email': 'kofi@example.com', 'mention_count': 6},
          ],
        },
      '/api/memories' || '/api/memory' => {
          'items': [
            {'id': 'm1', 'category': 'person', 'subject_key': 'Kofi', 'content': 'Kofi looks after the test server.', 'source': 'user'},
          ],
        },
      '/api/analytics' => {
          'days': 7,
          'timezone': 'Africa/Accra',
          'total_processed': 3412,
          'noise_crushed': 3120,
          'minutes_saved': 852,
          'category_counts': {'noc_act_now': 41, 'noc_watch': 187, 'vip': 12},
          'hourly_heatmap': [for (var h = 0; h < 24; h++) (h * 7) % 23 + (h == 9 ? 30 : 4)],
          'top_sources': [
            {'name': 'north-13 load', 'count': 48, 'severity': 'critical'},
            {'name': 'Delivery report, Coastal Bank', 'count': 31, 'severity': 'watch'},
          ],
          'vip_sla': {'responded_count': 9, 'avg_ack_seconds': 92, 'sla_under_4m_pct': 96},
        },
      '/api/weekly-digest' => {
          'week_label': '9 to 15 December',
          'recovered_count': 16,
          'avg_mttr_minutes': 12,
          'report_text': '*My week*\n3412 mails, 16 problems solved.',
        },
      '/api/rules' => _rules,
      '/api/escalations' => {
          'items': [
            {'id': 'e1', 'team_name': 'Payments team', 'keywords': 'payment, refund', 'email': 'payments@example.com'},
          ],
        },
      '/api/llm/health' => {
          'provider_order': ['groq', 'mistral'],
          'privacy_mode': 'strict',
          'targets': [
            {'provider': 'groq', 'model': 'a', 'target_key': 'groq:a'},
            {'provider': 'mistral', 'model': 'b', 'target_key': 'mistral:b'},
          ],
          'active_cooldowns': [
            {'provider_model': 'mistral:b', 'cooldown_until': '', 'reason': 'busy', 'error_count': 1},
          ],
          'today_provider_calls': {'groq': 41},
        },
      '/api/audit' => {
          'items': [
            {'id': 1, 'created_at': _at(const Duration(minutes: 9)), 'event_type': 'draft_ready', 'message_id': '', 'details_json': '{}'},
          ],
        },
      '/api/writing-dna' => {
          'enabled': true,
          'sample_count': 28,
          'overall_style': 'Short and polite. You name the cause first, then what happens next.',
          'bucket_counts': {'boss': 9, 'teammate': 12, 'client': 7},
        },
      '/api/handover' => {'report_text': '*Handover*\nOne problem is open on north-13. Coastal Bank waits for numbers.'},
      '/api/connections' => {
          'connectors': [
            {'id': 'google_calendar', 'name': 'Google Calendar', 'status': 'connected', 'description': 'Meetings and free time'},
          ],
        },
      _ => null,
    };
  }

  Object? _nothing(String path) => switch (path) {
        '/api/status' => _status,
        '/api/today' => {'greeting': 'Good evening', 'line': 'Nothing needs you right now.', 'items': []},
        '/api/conversations' => {'items': [], 'counts': {}},
        _ => {'items': []},
      };

  static const _status = {
    'version': '5.0',
    'user_email': 'you@example.com',
    'poll_interval_seconds': 45,
    'paused': false,
    'shift_mode': 'on_shift',
    'today_metrics': {'noc_fyi': 812},
  };

  Map<String, dynamic> get _today => {
        'greeting': 'Good morning',
        'line': 'Coastal Bank has waited two hours for an answer, and Kofi needs your yes before noon.',
        'items': [
          {
            'id': 'client:t1',
            'kind': 'client',
            'title': 'Coastal Bank asks why passwords arrive late',
            'detail': 'Kofi found a slow route, but nobody has told Ama yet.',
            'suggestion': 'Tell her the cause and that traffic was moved.',
            'meta': 'Waiting 2 h',
            'action': drafts.any((d) => d['thread_id'] == 't1') ? 'review' : 'draft',
            'thread_id': 't1',
            'urgent': true,
          },
          {
            'id': 'reply:t2',
            'kind': 'reply',
            'title': 'Kofi needs your yes for a new sender name',
            'detail': 'The form is complete.',
            'suggestion': 'Say yes.',
            'meta': 'Before noon',
            'action': 'draft',
            'thread_id': 't2',
          },
          {
            'id': 'alerts',
            'kind': 'alerts',
            'title': 'Server north-13 is slow',
            'detail': 'Seven alerts since 06:40.',
            'meta': 'Last one 4 min ago',
            'action': 'open',
            'urgent': true,
          },
          {
            'id': 'task:r1',
            'kind': 'task',
            'title': 'Call the landlord about the meter',
            'meta': 'Today at 17:00',
            'action': 'done',
          },
        ],
        'more': 2,
        'quiet': 'Kofi answered two clients. 812 routine mails are filed.',
        'meetings': ['Weekly check-in at 14:00'],
        'notes': [],
      };

  Map<String, dynamic> _list(String view, String q) {
    final rows = [
      for (final r in _rows.values)
        if ((view == 'all' || r['section'] == view) &&
            (q.isEmpty || '${r['subject']} ${r['last_name']}'.toLowerCase().contains(q.toLowerCase())))
          _row(r),
    ];
    return {'items': rows, 'counts': {'yours': 2, 'clients': 1, 'waiting': 1}};
  }

  Object? _conversation(String id) {
    final r = _rows[id];
    if (r == null) return null;
    return {
      'conversation': _row(r),
      'messages': [
        {
          'id': '$id-1',
          'name': 'Ama Mensah',
          'role': 'client',
          'at': _at(const Duration(hours: 4)),
          'text': 'Hello team,\n\nSince 09:00 our customers get their one-time passwords ten to fifteen minutes late. '
              'Please look into this at once, our branches are calling.\n\nRegards,\nAma',
          'to_me': true,
          'attachments': ['numbers.xlsx'],
        },
        {
          'id': '$id-2',
          'name': 'Kofi Boateng',
          'role': 'team',
          'at': _at(const Duration(hours: 3)),
          'text': 'One of the two routes is slow. I am moving the traffic now.',
          'to_clients': false,
        },
        {
          'id': 'last-$id',
          'name': 'Ama Mensah',
          'role': 'client',
          'at': _at(const Duration(minutes: 48)),
          'text': 'Any update on this please?',
          'to_me': true,
        },
      ],
      'reply': {'message_id': 'last-$id', 'to': 'ama.mensah@coastalbank.example', 'cc': ['kofi@example.com']},
    };
  }

  static final _incidents = [
    {
      'key': 'server:north-13',
      'title': 'Server north-13 is overloaded',
      'kind': 'server',
      'status': 'active',
      'severity': 'critical',
      'occurrence_count': 7,
      'flap_count': 3,
      'first_seen': _at(const Duration(hours: 2)),
      'last_seen': _at(const Duration(minutes: 4)),
      'latest_message_id': 'm2',
      'latest_subject': '[CRITICAL] north-13 load average 25.65',
      'latest_summary': 'The load is at 25.65 and the queue log has stopped moving.',
      'entities': [
        {'type': 'server', 'value': 'north-13'},
        {'type': 'ip', 'value': '192.0.2.13'},
      ],
    },
    {
      'key': 'bank:harbour',
      'title': 'Low delivery for Harbour Insurance',
      'kind': 'delivery',
      'status': 'recovered',
      'severity': 'watch',
      'occurrence_count': 2,
      'recovery_minutes': 14,
      'first_seen': _at(const Duration(hours: 9)),
      'last_seen': _at(const Duration(hours: 8)),
      'latest_message_id': 'm3',
      'latest_subject': 'Low delivery',
      'latest_summary': 'Back to 97%.',
      'entities': [],
    },
  ];

  static final _monitors = [
    {
      'id': 'mon1',
      'name': 'Client portal',
      'url': 'https://portal.example.com/health',
      'expected_status': 200,
      'enabled': true,
      'last_status': 'up',
      'last_code': 200,
      'last_latency_ms': 142,
      'uptime_pct': 99.94,
      'total_checks': 1240,
    },
    {
      'id': 'mon2',
      'name': 'Payments API',
      'url': 'https://pay.example.com/health',
      'expected_status': 200,
      'enabled': true,
      'last_status': 'down',
      'last_code': 502,
      'last_error': 'Bad gateway',
      'uptime_pct': 98.1,
      'total_checks': 1240,
    },
  ];

  static final _blasts = [
    {
      'job_key': 'b1',
      'job_id': 'b1',
      'account': 'Coastal Bank reminders',
      'latest_message_id': 'm6',
      'total': 250000,
      'delivered': 75300,
      'delivered_pct': 30.1,
      'status': 'stalled',
      'is_stalled': true,
      'snapshot_count': 3,
    },
    {
      'job_key': 'b2',
      'job_id': 'b2',
      'account': 'Harbour Insurance renewals',
      'latest_message_id': 'm7',
      'total': 12000,
      'delivered': 9100,
      'delivered_pct': 75.8,
      'status': 'moving',
      'rate_per_min': 310,
      'eta_minutes': 9,
      'snapshot_count': 5,
    },
  ];

  static final _inbox = [
    for (final (i, (kind, subject, summary)) in const [
      ('noc_act_now', 'north-13 load average 25.65', 'The load is very high and the queue log has stopped.'),
      ('noc_watch', 'Low delivery report, Harbour Insurance', 'Delivery fell to 76% in the last hour.'),
      ('noc_fyi', 'Backup finished', 'The nightly backup took 14 minutes.'),
      ('human', 'Sender name for the new campaign', 'Kofi needs an approval.'),
    ].indexed)
      {
        'message_id': 'i$i',
        'thread_id': 'i$i',
        'sender': 'Monitoring <noc@example.com>',
        'subject': subject,
        'category': kind,
        'summary': summary,
        'processed_at': _at(Duration(minutes: 7 * i + 4)),
      },
  ];

  static const _rules = {
    'vip_senders': [
      {
        'name': 'Head of operations',
        'emails': ['boss@example.com'],
        'mode': 'auto_ack',
        'active_hours': '06:00-22:00',
        'style_examples': ['Well noted, checking this now.'],
        'future_field': 'kept',
      },
    ],
    'human_rules': [
      {'name': 'sender_names', 'description': 'Someone asks to approve a sender name', 'action': 'ask'},
    ],
    'noc_rules': [
      {'name': 'server_down', 'tier': 'act_now', 'subject_patterns': ['down']},
      {'name': 'backup_report', 'tier': 'fyi', 'subject_patterns': ['backup']},
    ],
  };

  Map<String, dynamic> get _report => {
        'id': 'm3',
        'from': 'Delivery reports',
        'from_email': 'reports@example.com',
        'to': ['noc@example.com'],
        'subject': 'Low delivery for Harbour Insurance',
        'received_at': _at(const Duration(minutes: 42)),
        'clean_body': 'Delivery fell below the limit of 80% between 08:00 and 09:00.',
        'is_structured_report': true,
        'stat_cards': [
          {'label': 'DELIVERED', 'value': '76.4%', 'sub': 'Limit 80%', 'tone': 'bad'},
          {'label': 'TOTAL SENT', 'value': '12,480', 'sub': '', 'tone': 'neutral'},
          {'label': 'Confirmed', 'value': '98.1%', 'sub': '', 'tone': 'good'},
        ],
        'tables': [
          {
            'title': 'BY NETWORK',
            'headers': ['NETWORK', 'SENT', 'DELIVERED', 'FAILED', 'PENDING'],
            'rows': [
              ['North', '8,020', '5,410', '2,310', '300'],
              ['South', '4,460', '4,125', '210', '125'],
            ],
          },
        ],
        'entities': [
          {'type': 'server', 'value': 'north-13'},
          {'type': 'client', 'value': 'Harbour Insurance'},
        ],
        'attachments': [
          {'attachment_id': 'a1', 'filename': 'numbers.xlsx', 'mime_type': 'application/octet-stream', 'size': 18200},
        ],
        'runbooks': [
          {
            'id': 'f1',
            'keyword': 'north-13',
            'title': 'Queue stops on north-13',
            'steps': 'Look at the queue, then restart the service.',
            'reply_template': 'The connection is back and the queue is clearing.',
          },
        ],
        'suggested_escalation': {
          'route_id': 'e1',
          'team_name': 'Payments team',
          'email': 'payments@example.com',
          'whatsapp_group': 'Payments',
          'matched_keywords': ['payment'],
          'email_note': 'Please look at this.',
          'whatsapp_message': 'Please look at the low delivery.',
        },
        'similar_history': [],
        'whatsapp_text': '*Low delivery*',
      };

  static const _plan = {
    'message_id': 'm3',
    'plain_english_goal': 'Find out why one network delivers less, and tell the client when it is back to normal.',
    'urgency_reason': 'The client pays for delivery within a minute.',
    'likely_causes': [
      {'cause': 'One route is slow', 'likelihood': 'high', 'why': 'Only one of the two networks lost messages.'},
    ],
    'steps': [
      {'id': 's1', 'title': 'Look at the queue on north-13', 'detail': 'It should be below 500.', 'what_to_look_for': 'A number that only grows', 'done': true},
      {'id': 's2', 'title': 'Ask the network for its status', 'detail': 'Use their status page first.', 'done': false},
    ],
    'safe_commands': [
      {'label': 'Queue length', 'command': 'queue --status north-13', 'meaning': 'Only reads, changes nothing.'},
    ],
    'questions_for_team': ['Did anyone change the route last night?'],
    'escalation_hint': '',
  };
}
