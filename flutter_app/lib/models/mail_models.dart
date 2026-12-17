/// What the Today and Mail screens show. The server writes the words; the app only lays them out.
library;

String _s(Object? v) => (v ?? '').toString();
DateTime? _time(Object? v) => DateTime.tryParse(_s(v))?.toLocal();
List<String> _strings(Object? v) => [for (final e in (v as List?) ?? const []) _s(e)];

/// One thing to do, most important first.
class TodayItem {
  final String id;

  /// reply, client, promise, waiting, alerts, monitor, task, event
  final String kind;
  final String title;
  final String detail;
  final String suggestion;
  final String meta;

  /// What starting it does: draft, review, open or done
  final String action;
  final String threadId;
  final String draftId;
  final String messageId;
  final bool urgent;

  const TodayItem({
    required this.id,
    required this.kind,
    required this.title,
    this.detail = '',
    this.suggestion = '',
    this.meta = '',
    this.action = 'open',
    this.threadId = '',
    this.draftId = '',
    this.messageId = '',
    this.urgent = false,
  });

  factory TodayItem.fromJson(Map<String, dynamic> j) => TodayItem(
        id: _s(j['id']),
        kind: _s(j['kind']),
        title: _s(j['title']),
        detail: _s(j['detail']),
        suggestion: _s(j['suggestion']),
        meta: _s(j['meta']),
        action: _s(j['action']),
        threadId: _s(j['thread_id']),
        draftId: _s(j['draft_id']),
        messageId: _s(j['message_id']),
        urgent: j['urgent'] == true,
      );
}

class TodayBrief {
  final String greeting;

  /// The day in one sentence.
  final String line;
  final List<TodayItem> items;

  /// How many more there are than [items].
  final int more;

  /// What others have in hand, so it needs no attention.
  final String quiet;
  final List<String> meetings;

  /// What Jarvis could not look at.
  final List<String> notes;

  const TodayBrief({
    required this.greeting,
    required this.line,
    this.items = const [],
    this.more = 0,
    this.quiet = '',
    this.meetings = const [],
    this.notes = const [],
  });

  factory TodayBrief.fromJson(Map<String, dynamic> j) => TodayBrief(
        greeting: _s(j['greeting']),
        line: _s(j['line']),
        items: [for (final i in (j['items'] as List?) ?? const []) TodayItem.fromJson(i as Map<String, dynamic>)],
        more: (j['more'] as num?)?.toInt() ?? 0,
        quiet: _s(j['quiet']),
        meetings: _strings(j['meetings']),
        notes: _strings(j['notes']),
      );
}

/// One mail conversation in a list.
class ConversationRow {
  final String threadId;
  final String subject;
  final String title;
  final String summary;
  final String suggestion;
  final String lastName;
  final String lastText;

  /// The colleague who is dealing with it.
  final String owner;
  final String client;

  /// yours, client_waiting, handled, waiting, team
  final String state;

  /// yours, clients, waiting or done
  final String section;
  final String draftId;
  final bool actNow;
  final DateTime? lastAt;
  final DateTime? waitingSince;

  const ConversationRow({
    required this.threadId,
    required this.subject,
    this.title = '',
    this.summary = '',
    this.suggestion = '',
    this.lastName = '',
    this.lastText = '',
    this.owner = '',
    this.client = '',
    this.state = 'team',
    this.section = 'done',
    this.draftId = '',
    this.actNow = false,
    this.lastAt,
    this.waitingSince,
  });

  factory ConversationRow.fromJson(Map<String, dynamic> j) => ConversationRow(
        threadId: _s(j['thread_id']),
        subject: _s(j['subject']),
        title: _s(j['title']),
        summary: _s(j['summary']),
        suggestion: _s(j['suggestion']),
        lastName: _s(j['last_name']),
        lastText: _s(j['last_text']),
        owner: _s(j['owner']),
        client: _s(j['client']),
        state: _s(j['state']),
        section: _s(j['section']),
        draftId: _s(j['draft_id']),
        actNow: j['urgency'] == 'act_now',
        lastAt: _time(j['last_at']),
        waitingSince: _time(j['waiting_since']),
      );
}

class ConversationList {
  final List<ConversationRow> items;
  final int yours;
  final int clients;
  final int waiting;

  const ConversationList({this.items = const [], this.yours = 0, this.clients = 0, this.waiting = 0});

  factory ConversationList.fromJson(Map<String, dynamic> j) {
    final counts = (j['counts'] as Map?) ?? const {};
    int n(String k) => (counts[k] as num?)?.toInt() ?? 0;
    return ConversationList(
      items: [for (final i in (j['items'] as List?) ?? const []) ConversationRow.fromJson(i as Map<String, dynamic>)],
      yours: n('yours'),
      clients: n('clients'),
      waiting: n('waiting'),
    );
  }
}

class ConversationMessage {
  final String id;
  final String name;

  /// me, team, client or machine
  final String role;
  final DateTime? at;
  final String text;
  final bool toMe;
  final bool toClients;
  final List<String> attachments;

  const ConversationMessage({
    required this.id,
    required this.name,
    this.role = 'client',
    this.at,
    this.text = '',
    this.toMe = false,
    this.toClients = false,
    this.attachments = const [],
  });

  factory ConversationMessage.fromJson(Map<String, dynamic> j) => ConversationMessage(
        id: _s(j['id']),
        name: _s(j['name']),
        role: _s(j['role']),
        at: _time(j['at']),
        text: _s(j['text']),
        toMe: j['to_me'] == true,
        toClients: j['to_clients'] == true,
        attachments: _strings(j['attachments']),
      );
}

class ConversationDetail {
  final ConversationRow row;
  final List<ConversationMessage> messages;
  final String replyMessageId;
  final String replyTo;
  final List<String> replyCc;

  const ConversationDetail({
    required this.row,
    this.messages = const [],
    this.replyMessageId = '',
    this.replyTo = '',
    this.replyCc = const [],
  });

  factory ConversationDetail.fromJson(Map<String, dynamic> j) {
    final reply = (j['reply'] as Map?) ?? const {};
    return ConversationDetail(
      row: ConversationRow.fromJson((j['conversation'] as Map).cast<String, dynamic>()),
      messages: [
        for (final m in (j['messages'] as List?) ?? const []) ConversationMessage.fromJson(m as Map<String, dynamic>),
      ],
      replyMessageId: _s(reply['message_id']),
      replyTo: _s(reply['to']),
      replyCc: _strings(reply['cc']),
    );
  }
}
