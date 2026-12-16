// Typed data models matching EmailBot FastAPI JSON payloads.

class BotStatus {
  final String version;
  final String userEmail;
  final bool vipAutoAckEnabled;
  final bool autoArchiveFyi;
  final bool autoMarkFyiRead;
  final bool dryRun;
  final int pollIntervalSeconds;
  final bool paused;
  final bool watchQuiet;
  final String shiftMode;
  final int activeIncidentCount;
  final int openPendingCount;
  final int openFollowupCount;
  final int wsClients;
  final Map<String, int> todayMetrics;
  final List<CooldownInfo> activeCooldowns;

  const BotStatus({
    required this.version,
    required this.userEmail,
    required this.vipAutoAckEnabled,
    required this.autoArchiveFyi,
    this.autoMarkFyiRead = false,
    required this.dryRun,
    required this.pollIntervalSeconds,
    required this.paused,
    required this.watchQuiet,
    this.shiftMode = 'on_shift',
    this.activeIncidentCount = 0,
    required this.openPendingCount,
    required this.openFollowupCount,
    required this.wsClients,
    required this.todayMetrics,
    required this.activeCooldowns,
  });

  factory BotStatus.fromJson(Map<String, dynamic> j) {
    final rawMetrics = (j['today_metrics'] as Map?) ?? const {};
    final metrics = <String, int>{
      for (final e in rawMetrics.entries) e.key.toString(): (e.value as num).toInt(),
    };
    final rawCd = (j['active_cooldowns'] as List?) ?? const [];
    return BotStatus(
      version: (j['version'] ?? '0.1.0').toString(),
      userEmail: (j['user_email'] ?? '').toString(),
      vipAutoAckEnabled: j['vip_auto_ack_enabled'] == true,
      autoArchiveFyi: j['auto_archive_fyi'] == true,
      autoMarkFyiRead: j['auto_mark_fyi_read'] == true,
      dryRun: j['dry_run'] == true,
      pollIntervalSeconds: (j['poll_interval_seconds'] as num?)?.toInt() ?? 45,
      paused: j['paused'] == true,
      watchQuiet: j['watch_quiet'] == true,
      shiftMode: (j['shift_mode'] ?? 'on_shift').toString(),
      activeIncidentCount: (j['active_incident_count'] as num?)?.toInt() ?? 0,
      openPendingCount: (j['open_pending_count'] as num?)?.toInt() ?? 0,
      openFollowupCount: (j['open_followup_count'] as num?)?.toInt() ?? 0,
      wsClients: (j['ws_clients'] as num?)?.toInt() ?? 0,
      todayMetrics: metrics,
      activeCooldowns: rawCd
          .whereType<Map<String, dynamic>>()
          .map(CooldownInfo.fromJson)
          .toList(),
    );
  }

  int metric(String key) => todayMetrics[key] ?? 0;
}

class CooldownInfo {
  final String providerModel;
  final String cooldownUntil;
  final String reason;
  final int errorCount;

  const CooldownInfo({
    required this.providerModel,
    required this.cooldownUntil,
    required this.reason,
    required this.errorCount,
  });

  factory CooldownInfo.fromJson(Map<String, dynamic> j) => CooldownInfo(
        providerModel: (j['provider_model'] ?? '').toString(),
        cooldownUntil: (j['cooldown_until'] ?? '').toString(),
        reason: (j['reason'] ?? '').toString(),
        errorCount: (j['error_count'] as num?)?.toInt() ?? 1,
      );
}

class InboxItem {
  final String messageId;
  final String threadId;
  final String sender;
  final String subject;
  final String category;
  final String labelApplied;
  final String actionTaken;
  final String summary;
  final DateTime? processedAt;

  const InboxItem({
    required this.messageId,
    required this.threadId,
    required this.sender,
    required this.subject,
    required this.category,
    required this.labelApplied,
    required this.actionTaken,
    required this.summary,
    required this.processedAt,
  });

  factory InboxItem.fromJson(Map<String, dynamic> j) => InboxItem(
        messageId: (j['message_id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        sender: (j['sender'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        labelApplied: (j['label_applied'] ?? '').toString(),
        actionTaken: (j['action_taken'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        processedAt: DateTime.tryParse((j['processed_at'] ?? '').toString()),
      );
}

class EntityChip {
  final String type;
  final String value;

  const EntityChip({required this.type, required this.value});

  factory EntityChip.fromJson(Map<String, dynamic> j) => EntityChip(
        type: (j['type'] ?? 'tag').toString(),
        value: (j['value'] ?? '').toString(),
      );
}

class RunbookNote {
  final String id;
  final String keyword;
  final String title;
  final String steps;
  final String replyTemplate;
  final String updatedAt;

  const RunbookNote({
    required this.id,
    required this.keyword,
    required this.title,
    required this.steps,
    required this.replyTemplate,
    required this.updatedAt,
  });

  factory RunbookNote.fromJson(Map<String, dynamic> j) => RunbookNote(
        id: (j['id'] ?? '').toString(),
        keyword: (j['keyword'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        steps: (j['steps'] ?? '').toString(),
        replyTemplate: (j['reply_template'] ?? '').toString(),
        updatedAt: (j['updated_at'] ?? '').toString(),
      );
}

class StatCardItem {
  final String label;
  final String value;
  final String sub;
  final String tone; // good | bad | warn | neutral

  const StatCardItem({
    required this.label,
    required this.value,
    required this.sub,
    required this.tone,
  });

  factory StatCardItem.fromJson(Map<String, dynamic> j) => StatCardItem(
        label: (j['label'] ?? '').toString(),
        value: (j['value'] ?? '').toString(),
        sub: (j['sub'] ?? '').toString(),
        tone: (j['tone'] ?? 'neutral').toString(),
      );
}

class ReportTableData {
  final String title;
  final List<String> headers;
  final List<List<String>> rows;

  const ReportTableData({
    required this.title,
    required this.headers,
    required this.rows,
  });

  factory ReportTableData.fromJson(Map<String, dynamic> j) => ReportTableData(
        title: (j['title'] ?? '').toString(),
        headers: ((j['headers'] as List?) ?? const []).map((e) => e.toString()).toList(),
        rows: ((j['rows'] as List?) ?? const [])
            .whereType<List>()
            .map((r) => r.map((c) => c.toString()).toList())
            .toList(),
      );
}

class SuggestedEscalation {
  final String routeId;
  final String teamName;
  final String email;
  final String whatsappGroup;
  final List<String> matchedKeywords;
  final String emailNote;
  final String whatsappMessage;

  const SuggestedEscalation({
    required this.routeId,
    required this.teamName,
    required this.email,
    required this.whatsappGroup,
    required this.matchedKeywords,
    required this.emailNote,
    required this.whatsappMessage,
  });

  factory SuggestedEscalation.fromJson(Map<String, dynamic> j) => SuggestedEscalation(
        routeId: (j['route_id'] ?? '').toString(),
        teamName: (j['team_name'] ?? '').toString(),
        email: (j['email'] ?? '').toString(),
        whatsappGroup: (j['whatsapp_group'] ?? '').toString(),
        matchedKeywords: ((j['matched_keywords'] as List?) ?? const []).map((e) => e.toString()).toList(),
        emailNote: (j['email_note'] ?? '').toString(),
        whatsappMessage: (j['whatsapp_message'] ?? '').toString(),
      );
}

class MessageDetail {
  final String id;
  final String from;
  final String fromEmail;
  final List<String> to;
  final List<String> cc;
  final String subject;
  final String receivedAt;
  final List<String> labels;
  final String cleanBody;
  final List<EntityChip> entities;
  final List<RunbookNote> runbooks;
  final List<InboxItem> similarHistory;
  final bool isStructuredReport;
  final List<StatCardItem> statCards;
  final List<ReportTableData> tables;
  final String whatsappText;
  final SuggestedEscalation? suggestedEscalation;
  final List<AttachmentInfo> attachments;

  const MessageDetail({
    required this.id,
    required this.from,
    this.fromEmail = '',
    required this.to,
    required this.cc,
    required this.subject,
    required this.receivedAt,
    required this.labels,
    required this.cleanBody,
    this.entities = const [],
    this.runbooks = const [],
    this.similarHistory = const [],
    this.isStructuredReport = false,
    this.statCards = const [],
    this.tables = const [],
    this.whatsappText = '',
    this.suggestedEscalation,
    this.attachments = const [],
  });

  factory MessageDetail.fromJson(Map<String, dynamic> j) => MessageDetail(
        id: (j['id'] ?? '').toString(),
        from: (j['from'] ?? '').toString(),
        fromEmail: (j['from_email'] ?? '').toString(),
        to: ((j['to'] as List?) ?? const []).map((e) => e.toString()).toList(),
        cc: ((j['cc'] as List?) ?? const []).map((e) => e.toString()).toList(),
        subject: (j['subject'] ?? '').toString(),
        receivedAt: (j['received_at'] ?? '').toString(),
        labels: ((j['labels'] as List?) ?? const []).map((e) => e.toString()).toList(),
        cleanBody: (j['clean_body'] ?? '').toString(),
        entities: ((j['entities'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(EntityChip.fromJson)
            .toList(),
        runbooks: ((j['runbooks'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(RunbookNote.fromJson)
            .toList(),
        similarHistory: ((j['similar_history'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(InboxItem.fromJson)
            .toList(),
        isStructuredReport: j['is_structured_report'] == true,
        statCards: ((j['stat_cards'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(StatCardItem.fromJson)
            .toList(),
        tables: ((j['tables'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ReportTableData.fromJson)
            .toList(),
        whatsappText: (j['whatsapp_text'] ?? '').toString(),
        suggestedEscalation: j['suggested_escalation'] is Map<String, dynamic>
            ? SuggestedEscalation.fromJson(j['suggested_escalation'] as Map<String, dynamic>)
            : null,
        attachments: ((j['attachments'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(AttachmentInfo.fromJson)
            .toList(),
      );
}

class PendingActionItem {
  final String id;
  final String kind; // vip_delayed_ack | approval_draft
  final String messageId;
  final String threadId;
  final String recipient;
  final String cc;
  final String subject;
  final String draftId;
  final String draftBody;
  final String originalSummary;
  final String ruleName;
  final String status;
  final DateTime? sendAfter;
  final DateTime? expiresAt;
  final DateTime? createdAt;

  const PendingActionItem({
    required this.id,
    required this.kind,
    required this.messageId,
    required this.threadId,
    required this.recipient,
    required this.cc,
    required this.subject,
    required this.draftId,
    required this.draftBody,
    required this.originalSummary,
    required this.ruleName,
    required this.status,
    required this.sendAfter,
    required this.expiresAt,
    required this.createdAt,
  });

  bool get isDelayedAck => kind == 'vip_delayed_ack' && sendAfter != null;
  bool get isSimulated => messageId.startsWith('sim_');

  factory PendingActionItem.fromJson(Map<String, dynamic> j) => PendingActionItem(
        id: (j['id'] ?? '').toString(),
        kind: (j['kind'] ?? 'approval_draft').toString(),
        messageId: (j['message_id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        recipient: (j['recipient'] ?? '').toString(),
        cc: (j['cc'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        draftId: (j['draft_id'] ?? '').toString(),
        draftBody: (j['draft_body'] ?? '').toString(),
        originalSummary: (j['original_summary'] ?? '').toString(),
        ruleName: (j['rule_name'] ?? '').toString(),
        status: (j['status'] ?? 'pending').toString(),
        sendAfter: j['send_after'] != null ? DateTime.tryParse(j['send_after'].toString()) : null,
        expiresAt: j['expires_at'] != null ? DateTime.tryParse(j['expires_at'].toString()) : null,
        createdAt: j['created_at'] != null ? DateTime.tryParse(j['created_at'].toString()) : null,
      );
}

class FollowUpEntry {
  final String id;
  final String threadId;
  final String recipient;
  final String subject;
  final String summary;
  final DateTime? ackedAt;
  final DateTime? remindAt;
  final String status;
  final int remindedCount;

  const FollowUpEntry({
    required this.id,
    required this.threadId,
    required this.recipient,
    required this.subject,
    required this.summary,
    required this.ackedAt,
    required this.remindAt,
    required this.status,
    required this.remindedCount,
  });

  factory FollowUpEntry.fromJson(Map<String, dynamic> j) => FollowUpEntry(
        id: (j['id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        recipient: (j['recipient'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        ackedAt: DateTime.tryParse((j['acked_at'] ?? '').toString()),
        remindAt: DateTime.tryParse((j['remind_at'] ?? '').toString()),
        status: (j['status'] ?? 'open').toString(),
        remindedCount: (j['reminded_count'] as num?)?.toInt() ?? 0,
      );
}

class BriefGroup {
  final String subject;
  final int count;

  const BriefGroup({required this.subject, required this.count});

  factory BriefGroup.fromJson(Map<String, dynamic> j) => BriefGroup(
        subject: (j['subject'] ?? '').toString(),
        count: (j['count'] as num?)?.toInt() ?? 0,
      );
}

class MorningBrief {
  final String generatedAt;
  final int lookbackHours;
  final int totalProcessed;
  final int fyiCount;
  final List<BriefGroup> actNowGroups;
  final List<BriefGroup> watchGroups;

  const MorningBrief({
    required this.generatedAt,
    required this.lookbackHours,
    required this.totalProcessed,
    required this.fyiCount,
    required this.actNowGroups,
    required this.watchGroups,
  });

  factory MorningBrief.fromJson(Map<String, dynamic> j) => MorningBrief(
        generatedAt: (j['generated_at'] ?? '').toString(),
        lookbackHours: (j['lookback_hours'] as num?)?.toInt() ?? 16,
        totalProcessed: (j['total_processed'] as num?)?.toInt() ?? 0,
        fyiCount: (j['fyi_count'] as num?)?.toInt() ?? 0,
        actNowGroups: ((j['act_now_groups'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BriefGroup.fromJson)
            .toList(),
        watchGroups: ((j['watch_groups'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BriefGroup.fromJson)
            .toList(),
      );
}

class LlmTargetInfo {
  final String provider;
  final String model;
  final String account; // provider plus key slot ("openrouter#2") when a provider has several keys
  final String targetKey; // matches cooldown provider_model, e.g. "openrouter#2:model"

  const LlmTargetInfo({required this.provider, required this.model, String? account, String? targetKey})
      : account = account ?? provider,
        targetKey = targetKey ?? '$provider:$model';

  String get key => targetKey;

  factory LlmTargetInfo.fromJson(Map<String, dynamic> j) => LlmTargetInfo(
        provider: (j['provider'] ?? '').toString(),
        model: (j['model'] ?? '').toString(),
        account: j['account']?.toString(),
        targetKey: j['key']?.toString(),
      );
}

class LlmHealth {
  final List<String> providerOrder;
  final String privacyMode;
  final List<LlmTargetInfo> targets;
  final List<CooldownInfo> activeCooldowns;
  final Map<String, int> todayProviderCalls;

  const LlmHealth({
    required this.providerOrder,
    required this.privacyMode,
    required this.targets,
    required this.activeCooldowns,
    required this.todayProviderCalls,
  });

  factory LlmHealth.fromJson(Map<String, dynamic> j) {
    final callsRaw = (j['today_provider_calls'] as Map?) ?? const {};
    return LlmHealth(
      providerOrder:
          ((j['provider_order'] as List?) ?? const []).map((e) => e.toString()).toList(),
      privacyMode: (j['privacy_mode'] ?? 'strict').toString(),
      targets: ((j['targets'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(LlmTargetInfo.fromJson)
          .toList(),
      activeCooldowns: ((j['active_cooldowns'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(CooldownInfo.fromJson)
          .toList(),
      todayProviderCalls: {
        for (final e in callsRaw.entries) e.key.toString(): (e.value as num).toInt(),
      },
    );
  }
}

class AuditEntry {
  final int id;
  final String createdAt;
  final String eventType;
  final String messageId;
  final String detailsJson;

  const AuditEntry({
    required this.id,
    required this.createdAt,
    required this.eventType,
    required this.messageId,
    required this.detailsJson,
  });

  factory AuditEntry.fromJson(Map<String, dynamic> j) => AuditEntry(
        id: (j['id'] as num?)?.toInt() ?? 0,
        createdAt: (j['created_at'] ?? '').toString(),
        eventType: (j['event_type'] ?? '').toString(),
        messageId: (j['message_id'] ?? '').toString(),
        detailsJson: (j['details_json'] ?? '{}').toString(),
      );
}

class ChatTurn {
  final String role; // user | assistant
  final String text;
  final List<String> highlights;
  final String suggestedAction;
  final String suggestedActionLabel;
  final Map<String, dynamic>? deviceAction;
  final String providerTag;
  final DateTime timestamp;

  /// Handled on the phone (messages, notifications, calls): never sent to the server as chat history.
  final bool onPhone;
  bool actionExecuted;
  String deviceActionStatus;
  List<Map<String, dynamic>> deviceSuggestions;

  ChatTurn({
    required this.role,
    required this.text,
    this.highlights = const [],
    this.suggestedAction = 'none',
    this.suggestedActionLabel = '',
    this.deviceAction,
    this.providerTag = '',
    this.onPhone = false,
    DateTime? timestamp,
    this.actionExecuted = false,
    this.deviceActionStatus = '',
    this.deviceSuggestions = const [],
  }) : timestamp = timestamp ?? DateTime.now();

  Map<String, String> toHistoryJson() => {'role': role, 'text': text};
}

class IncidentItem {
  final String key;
  final String title;
  final String kind;
  final String status; // active | degraded | recovered | resolved
  final String severity; // critical | watch
  final int occurrenceCount;
  final int flapCount;
  final DateTime? firstSeen;
  final DateTime? lastSeen;
  final int? recoveryMinutes;
  final String latestMessageId;
  final String latestSubject;
  final String latestSummary;
  final String latestSender;
  final List<EntityChip> entities;

  const IncidentItem({
    required this.key,
    required this.title,
    required this.kind,
    required this.status,
    required this.severity,
    required this.occurrenceCount,
    required this.flapCount,
    required this.firstSeen,
    required this.lastSeen,
    required this.recoveryMinutes,
    required this.latestMessageId,
    required this.latestSubject,
    required this.latestSummary,
    required this.latestSender,
    required this.entities,
  });

  factory IncidentItem.fromJson(Map<String, dynamic> j) => IncidentItem(
        key: (j['key'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        kind: (j['kind'] ?? 'noc').toString(),
        status: (j['status'] ?? 'active').toString(),
        severity: (j['severity'] ?? 'watch').toString(),
        occurrenceCount: (j['occurrence_count'] as num?)?.toInt() ?? 1,
        flapCount: (j['flap_count'] as num?)?.toInt() ?? 0,
        firstSeen: DateTime.tryParse((j['first_seen'] ?? '').toString()),
        lastSeen: DateTime.tryParse((j['last_seen'] ?? '').toString()),
        recoveryMinutes: (j['recovery_minutes'] as num?)?.toInt(),
        latestMessageId: (j['latest_message_id'] ?? '').toString(),
        latestSubject: (j['latest_subject'] ?? '').toString(),
        latestSummary: (j['latest_summary'] ?? '').toString(),
        latestSender: (j['latest_sender'] ?? '').toString(),
        entities: ((j['entities'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(EntityChip.fromJson)
            .toList(),
      );
}

class ShiftHandover {
  final String generatedAt;
  final int lookbackHours;
  final int activeCount;
  final int degradedCount;
  final int recoveredCount;
  final int openFollowups;
  final int openPending;
  final int noiseFiltered;
  final String reportText;

  const ShiftHandover({
    required this.generatedAt,
    required this.lookbackHours,
    required this.activeCount,
    required this.degradedCount,
    required this.recoveredCount,
    required this.openFollowups,
    required this.openPending,
    required this.noiseFiltered,
    required this.reportText,
  });

  factory ShiftHandover.fromJson(Map<String, dynamic> j) => ShiftHandover(
        generatedAt: (j['generated_at'] ?? '').toString(),
        lookbackHours: (j['lookback_hours'] as num?)?.toInt() ?? 12,
        activeCount: (j['active_count'] as num?)?.toInt() ?? 0,
        degradedCount: (j['degraded_count'] as num?)?.toInt() ?? 0,
        recoveredCount: (j['recovered_count'] as num?)?.toInt() ?? 0,
        openFollowups: (j['open_followups'] as num?)?.toInt() ?? 0,
        openPending: (j['open_pending'] as num?)?.toInt() ?? 0,
        noiseFiltered: (j['noise_filtered'] as num?)?.toInt() ?? 0,
        reportText: (j['report_text'] ?? '').toString(),
      );
}

class TopSourceMetric {
  final String name;
  final int count;
  final String severity;

  const TopSourceMetric({required this.name, required this.count, required this.severity});

  factory TopSourceMetric.fromJson(Map<String, dynamic> j) => TopSourceMetric(
        name: (j['name'] ?? '').toString(),
        count: (j['count'] as num?)?.toInt() ?? 0,
        severity: (j['severity'] ?? 'watch').toString(),
      );
}

class VipSlaMetrics {
  final int totalVipThreads;
  final int respondedCount;
  final int avgAckSeconds;
  final int slaUnder4mPct;
  final int openFollowups;
  final int resolvedFollowups;

  const VipSlaMetrics({
    required this.totalVipThreads,
    required this.respondedCount,
    required this.avgAckSeconds,
    required this.slaUnder4mPct,
    required this.openFollowups,
    required this.resolvedFollowups,
  });

  factory VipSlaMetrics.fromJson(Map<String, dynamic> j) => VipSlaMetrics(
        totalVipThreads: (j['total_vip_threads'] as num?)?.toInt() ?? 0,
        respondedCount: (j['responded_count'] as num?)?.toInt() ?? 0,
        avgAckSeconds: (j['avg_ack_seconds'] as num?)?.toInt() ?? 0,
        slaUnder4mPct: (j['sla_under_4m_pct'] as num?)?.toInt() ?? 100,
        openFollowups: (j['open_followups'] as num?)?.toInt() ?? 0,
        resolvedFollowups: (j['resolved_followups'] as num?)?.toInt() ?? 0,
      );
}

class AnalyticsData {
  final int days;
  final String timezone;
  final int totalProcessed;
  final int noiseCrushed;
  final double minutesSaved;
  final Map<String, int> categoryCounts;
  final List<int> hourlyHeatmap;
  final List<TopSourceMetric> topSources;
  final VipSlaMetrics vipSla;

  const AnalyticsData({
    required this.days,
    required this.timezone,
    required this.totalProcessed,
    required this.noiseCrushed,
    required this.minutesSaved,
    required this.categoryCounts,
    required this.hourlyHeatmap,
    required this.topSources,
    required this.vipSla,
  });

  factory AnalyticsData.fromJson(Map<String, dynamic> j) {
    final catsRaw = (j['category_counts'] as Map?) ?? const {};
    return AnalyticsData(
      days: (j['days'] as num?)?.toInt() ?? 7,
      timezone: (j['timezone'] ?? 'Africa/Accra').toString(),
      totalProcessed: (j['total_processed'] as num?)?.toInt() ?? 0,
      noiseCrushed: (j['noise_crushed'] as num?)?.toInt() ?? 0,
      minutesSaved: (j['minutes_saved'] as num?)?.toDouble() ?? 0.0,
      categoryCounts: {
        for (final e in catsRaw.entries) e.key.toString(): (e.value as num).toInt(),
      },
      hourlyHeatmap: ((j['hourly_heatmap'] as List?) ?? const [])
          .map((e) => (e as num).toInt())
          .toList(),
      topSources: ((j['top_sources'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TopSourceMetric.fromJson)
          .toList(),
      vipSla: VipSlaMetrics.fromJson(
        (j['vip_sla'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }
}

class GmailSearchItem {
  final String messageId;
  final String threadId;
  final String sender;
  final String subject;
  final String snippet;
  final List<String> labels;
  final DateTime? receivedAt;

  const GmailSearchItem({
    required this.messageId,
    required this.threadId,
    required this.sender,
    required this.subject,
    required this.snippet,
    required this.labels,
    required this.receivedAt,
  });

  factory GmailSearchItem.fromJson(Map<String, dynamic> j) => GmailSearchItem(
        messageId: (j['message_id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        sender: (j['sender'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        snippet: (j['snippet'] ?? '').toString(),
        labels: ((j['labels'] as List?) ?? const []).map((e) => e.toString()).toList(),
        receivedAt: DateTime.tryParse((j['received_at'] ?? '').toString()),
      );
}

class MagicReplyDraft {
  final String replyText;
  final String rationale;
  final String provider;

  const MagicReplyDraft({
    required this.replyText,
    required this.rationale,
    required this.provider,
  });

  factory MagicReplyDraft.fromJson(Map<String, dynamic> j) => MagicReplyDraft(
        replyText: (j['reply_text'] ?? '').toString(),
        rationale: (j['rationale'] ?? '').toString(),
        provider: (j['provider'] ?? '').toString(),
      );
}

class CatchupBrief {
  final String since;
  final String shiftMode;
  final int totalProcessed;
  final int vipCount;
  final int actNowCount;
  final int fyiFiltered;
  final List<IncidentItem> activeIncidents;
  final List<IncidentItem> recoveredIncidents;
  final List<Map<String, dynamic>> vipHighlights;

  const CatchupBrief({
    required this.since,
    required this.shiftMode,
    required this.totalProcessed,
    required this.vipCount,
    required this.actNowCount,
    required this.fyiFiltered,
    required this.activeIncidents,
    required this.recoveredIncidents,
    required this.vipHighlights,
  });

  factory CatchupBrief.fromJson(Map<String, dynamic> j) => CatchupBrief(
        since: (j['since'] ?? '').toString(),
        shiftMode: (j['shift_mode'] ?? 'on_shift').toString(),
        totalProcessed: (j['total_processed'] as num?)?.toInt() ?? 0,
        vipCount: (j['vip_count'] as num?)?.toInt() ?? 0,
        actNowCount: (j['act_now_count'] as num?)?.toInt() ?? 0,
        fyiFiltered: (j['fyi_filtered'] as num?)?.toInt() ?? 0,
        activeIncidents: ((j['active_incidents'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(IncidentItem.fromJson)
            .toList(),
        recoveredIncidents: ((j['recovered_incidents'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(IncidentItem.fromJson)
            .toList(),
        vipHighlights: ((j['vip_highlights'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList(),
      );
}

class BlastCampaignItem {
  final String jobKey;
  final String jobId;
  final String account;
  final String latestMessageId;
  final int total;
  final int delivered;
  final double deliveredPct;
  final double ackPct;
  final double failedPct;
  final int snapshotCount;
  final DateTime? lastSeen;
  final String status; // stalled | failing | moving | completed
  final bool isStalled;
  final int deltaDelivered;
  final double deltaPct;
  final double ratePerMin;
  final int? etaMinutes;
  final List<double> sparkline;

  const BlastCampaignItem({
    required this.jobKey,
    required this.jobId,
    required this.account,
    required this.latestMessageId,
    required this.total,
    required this.delivered,
    required this.deliveredPct,
    required this.ackPct,
    required this.failedPct,
    required this.snapshotCount,
    required this.lastSeen,
    required this.status,
    required this.isStalled,
    required this.deltaDelivered,
    required this.deltaPct,
    required this.ratePerMin,
    required this.etaMinutes,
    required this.sparkline,
  });

  factory BlastCampaignItem.fromJson(Map<String, dynamic> j) => BlastCampaignItem(
        jobKey: (j['job_key'] ?? '').toString(),
        jobId: (j['job_id'] ?? '').toString(),
        account: (j['account'] ?? 'unknown').toString(),
        latestMessageId: (j['latest_message_id'] ?? '').toString(),
        total: (j['total'] as num?)?.toInt() ?? 0,
        delivered: (j['delivered'] as num?)?.toInt() ?? 0,
        deliveredPct: (j['delivered_pct'] as num?)?.toDouble() ?? 0.0,
        ackPct: (j['ack_pct'] as num?)?.toDouble() ?? 0.0,
        failedPct: (j['failed_pct'] as num?)?.toDouble() ?? 0.0,
        snapshotCount: (j['snapshot_count'] as num?)?.toInt() ?? 1,
        lastSeen: DateTime.tryParse((j['last_seen'] ?? '').toString()),
        status: (j['status'] ?? 'moving').toString(),
        isStalled: j['is_stalled'] == true,
        deltaDelivered: (j['delta_delivered'] as num?)?.toInt() ?? 0,
        deltaPct: (j['delta_pct'] as num?)?.toDouble() ?? 0.0,
        ratePerMin: (j['rate_per_min'] as num?)?.toDouble() ?? 0.0,
        etaMinutes: (j['eta_minutes'] as num?)?.toInt(),
        sparkline: ((j['sparkline'] as List?) ?? const [])
            .map((e) => (e as num).toDouble())
            .toList(),
      );
}

class WeeklyDigestData {
  final String weekLabel;
  final int days;
  final int totalTriaged;
  final int noiseCrushed;
  final double hoursSaved;
  final int incidentsHandled;
  final int recoveredCount;
  final int avgMttrMinutes;
  final int blastsMonitored;
  final int blastsStalled;
  final int vipSlaPct;
  final int avgVipAckSeconds;
  final String reportText;

  const WeeklyDigestData({
    required this.weekLabel,
    required this.days,
    required this.totalTriaged,
    required this.noiseCrushed,
    required this.hoursSaved,
    required this.incidentsHandled,
    required this.recoveredCount,
    required this.avgMttrMinutes,
    required this.blastsMonitored,
    required this.blastsStalled,
    required this.vipSlaPct,
    required this.avgVipAckSeconds,
    required this.reportText,
  });

  factory WeeklyDigestData.fromJson(Map<String, dynamic> j) => WeeklyDigestData(
        weekLabel: (j['week_label'] ?? '').toString(),
        days: (j['days'] as num?)?.toInt() ?? 7,
        totalTriaged: (j['total_triaged'] as num?)?.toInt() ?? 0,
        noiseCrushed: (j['noise_crushed'] as num?)?.toInt() ?? 0,
        hoursSaved: (j['hours_saved'] as num?)?.toDouble() ?? 0.0,
        incidentsHandled: (j['incidents_handled'] as num?)?.toInt() ?? 0,
        recoveredCount: (j['recovered_count'] as num?)?.toInt() ?? 0,
        avgMttrMinutes: (j['avg_mttr_minutes'] as num?)?.toInt() ?? 0,
        blastsMonitored: (j['blasts_monitored'] as num?)?.toInt() ?? 0,
        blastsStalled: (j['blasts_stalled'] as num?)?.toInt() ?? 0,
        vipSlaPct: (j['vip_sla_pct'] as num?)?.toInt() ?? 100,
        avgVipAckSeconds: (j['avg_vip_ack_seconds'] as num?)?.toInt() ?? 0,
        reportText: (j['report_text'] ?? '').toString(),
      );
}

class EscalationRoute {
  final String id;
  final String teamName;
  final String keywords;
  final String email;
  final String whatsappGroup;
  final String noteTemplate;

  const EscalationRoute({
    required this.id,
    required this.teamName,
    required this.keywords,
    required this.email,
    required this.whatsappGroup,
    required this.noteTemplate,
  });

  factory EscalationRoute.fromJson(Map<String, dynamic> j) => EscalationRoute(
        id: (j['id'] ?? '').toString(),
        teamName: (j['team_name'] ?? '').toString(),
        keywords: (j['keywords'] ?? '').toString(),
        email: (j['email'] ?? '').toString(),
        whatsappGroup: (j['whatsapp_group'] ?? '').toString(),
        noteTemplate: (j['note_template'] ?? '').toString(),
      );
}

class RuleSimSample {
  final String subject;
  final String sender;
  final String oldTier;
  final String newTier;
  final bool changed;

  const RuleSimSample({
    required this.subject,
    required this.sender,
    required this.oldTier,
    required this.newTier,
    required this.changed,
  });

  factory RuleSimSample.fromJson(Map<String, dynamic> j) => RuleSimSample(
        subject: (j['subject'] ?? '').toString(),
        sender: (j['sender'] ?? '').toString(),
        oldTier: (j['old_tier'] ?? '').toString(),
        newTier: (j['new_tier'] ?? '').toString(),
        changed: j['changed'] == true,
      );
}

class RuleProposalPreview {
  final Map<String, dynamic> proposal;
  final String explanation;
  final String provider;
  final int totalScanned;
  final int matchedCount;
  final int changedCount;
  final Map<String, int> transitions;
  final List<RuleSimSample> samples;

  const RuleProposalPreview({
    required this.proposal,
    required this.explanation,
    required this.provider,
    required this.totalScanned,
    required this.matchedCount,
    required this.changedCount,
    required this.transitions,
    required this.samples,
  });

  factory RuleProposalPreview.fromJson(Map<String, dynamic> j) {
    final prop = (j['proposal'] as Map<String, dynamic>?) ?? const {};
    final sim = (j['simulation'] as Map<String, dynamic>?) ?? const {};
    final trRaw = (sim['transitions'] as Map?) ?? const {};
    return RuleProposalPreview(
      proposal: prop,
      explanation: (prop['explanation'] ?? '').toString(),
      provider: (j['provider'] ?? '').toString(),
      totalScanned: (sim['total_scanned'] as num?)?.toInt() ?? 0,
      matchedCount: (sim['matched_count'] as num?)?.toInt() ?? 0,
      changedCount: (sim['changed_count'] as num?)?.toInt() ?? 0,
      transitions: {
        for (final e in trRaw.entries) e.key.toString(): (e.value as num).toInt(),
      },
      samples: ((sim['samples'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(RuleSimSample.fromJson)
          .toList(),
    );
  }
}

class ThreadMessageEntry {
  final String id;
  final String from;
  final String fromName;
  final String fromEmail;
  final bool isSelf;
  final bool isTeammate;
  final DateTime? receivedAt;
  final String cleanBody;
  final bool isTarget;

  const ThreadMessageEntry({
    required this.id,
    required this.from,
    required this.fromName,
    required this.fromEmail,
    required this.isSelf,
    required this.isTeammate,
    required this.receivedAt,
    required this.cleanBody,
    required this.isTarget,
  });

  factory ThreadMessageEntry.fromJson(Map<String, dynamic> j) => ThreadMessageEntry(
        id: (j['id'] ?? '').toString(),
        from: (j['from'] ?? '').toString(),
        fromName: (j['from_name'] ?? '').toString(),
        fromEmail: (j['from_email'] ?? '').toString(),
        isSelf: j['is_self'] == true,
        isTeammate: j['is_teammate'] == true,
        receivedAt: DateTime.tryParse((j['received_at'] ?? '').toString()),
        cleanBody: (j['clean_body'] ?? '').toString(),
        isTarget: j['is_target'] == true,
      );
}

class TeammateReplyInfo {
  final bool replied;
  final String by;
  final String email;
  final DateTime? at;
  final String snippet;
  final bool isSelf;

  const TeammateReplyInfo({
    required this.replied,
    required this.by,
    required this.email,
    required this.at,
    required this.snippet,
    required this.isSelf,
  });

  factory TeammateReplyInfo.fromJson(Map<String, dynamic> j) => TeammateReplyInfo(
        replied: j['replied'] == true,
        by: (j['by'] ?? '').toString(),
        email: (j['email'] ?? '').toString(),
        at: DateTime.tryParse((j['at'] ?? '').toString()),
        snippet: (j['snippet'] ?? '').toString(),
        isSelf: j['is_self'] == true,
      );
}

class ThreadTimelineData {
  final String threadId;
  final int messageCount;
  final TeammateReplyInfo teammateReplied;
  final List<ThreadMessageEntry> messages;

  const ThreadTimelineData({
    required this.threadId,
    required this.messageCount,
    required this.teammateReplied,
    required this.messages,
  });

  factory ThreadTimelineData.fromJson(Map<String, dynamic> j) => ThreadTimelineData(
        threadId: (j['thread_id'] ?? '').toString(),
        messageCount: (j['message_count'] as num?)?.toInt() ?? 0,
        teammateReplied: TeammateReplyInfo.fromJson(
          (j['teammate_replied'] as Map<String, dynamic>?) ?? const {},
        ),
        messages: ((j['messages'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ThreadMessageEntry.fromJson)
            .toList(),
      );
}

class PredictiveWarning {
  final String id;
  final String kind; // slow_bleed | rate_spike | chronic_flapper
  final String severity; // high | medium
  final String title;
  final String detail;
  final String latestMessageId;
  final String metric;

  const PredictiveWarning({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    required this.detail,
    required this.latestMessageId,
    required this.metric,
  });

  factory PredictiveWarning.fromJson(Map<String, dynamic> j) => PredictiveWarning(
        id: (j['id'] ?? '').toString(),
        kind: (j['kind'] ?? 'rate_spike').toString(),
        severity: (j['severity'] ?? 'medium').toString(),
        title: (j['title'] ?? '').toString(),
        detail: (j['detail'] ?? '').toString(),
        latestMessageId: (j['latest_message_id'] ?? '').toString(),
        metric: (j['metric'] ?? '').toString(),
      );
}

class CommitmentItem {
  final String id;
  final String messageId;
  final String threadId;
  final String sender;
  final String subject;
  final String excerpt;
  final String kind; // mention | ask | promise
  final String dueHint;
  final DateTime? createdAt;

  const CommitmentItem({
    required this.id,
    required this.messageId,
    required this.threadId,
    required this.sender,
    required this.subject,
    required this.excerpt,
    required this.kind,
    required this.dueHint,
    required this.createdAt,
  });

  factory CommitmentItem.fromJson(Map<String, dynamic> j) => CommitmentItem(
        id: (j['id'] ?? '').toString(),
        messageId: (j['message_id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        sender: (j['sender'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        excerpt: (j['excerpt'] ?? '').toString(),
        kind: (j['kind'] ?? 'ask').toString(),
        dueHint: (j['due_hint'] ?? '').toString(),
        createdAt: DateTime.tryParse((j['created_at'] ?? '').toString()),
      );
}

class MonitoredEndpoint {
  final String id;
  final String name;
  final String url;
  final String method;
  final int expectedStatus;
  final bool enabled;
  final String lastStatus; // up | down | unknown
  final int lastCode;
  final int lastLatencyMs;
  final String lastError;
  final DateTime? lastCheckedAt;
  final double uptimePct;
  final int totalChecks;

  const MonitoredEndpoint({
    required this.id,
    required this.name,
    required this.url,
    required this.method,
    required this.expectedStatus,
    required this.enabled,
    required this.lastStatus,
    required this.lastCode,
    required this.lastLatencyMs,
    required this.lastError,
    required this.lastCheckedAt,
    required this.uptimePct,
    required this.totalChecks,
  });

  factory MonitoredEndpoint.fromJson(Map<String, dynamic> j) => MonitoredEndpoint(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        method: (j['method'] ?? 'GET').toString(),
        expectedStatus: (j['expected_status'] as num?)?.toInt() ?? 200,
        enabled: j['enabled'] != false,
        lastStatus: (j['last_status'] ?? 'unknown').toString(),
        lastCode: (j['last_code'] as num?)?.toInt() ?? 0,
        lastLatencyMs: (j['last_latency_ms'] as num?)?.toInt() ?? 0,
        lastError: (j['last_error'] ?? '').toString(),
        lastCheckedAt: DateTime.tryParse((j['last_checked_at'] ?? '').toString()),
        uptimePct: (j['uptime_pct'] as num?)?.toDouble() ?? 100.0,
        totalChecks: (j['total_checks'] as num?)?.toInt() ?? 0,
      );
}

// --- Karl Duet v4.0 Models ---

class AttachmentAnalysis {
  final String summary;
  final String extractedText;
  final List<String> keyFindings;
  final String provider;

  const AttachmentAnalysis({
    required this.summary,
    required this.extractedText,
    required this.keyFindings,
    required this.provider,
  });

  factory AttachmentAnalysis.fromJson(Map<String, dynamic> j) => AttachmentAnalysis(
        summary: (j['summary'] ?? '').toString(),
        extractedText: (j['extracted_text'] ?? '').toString(),
        keyFindings: ((j['key_findings'] as List?) ?? const []).map((e) => e.toString()).toList(),
        provider: (j['provider'] ?? '').toString(),
      );
}

class AttachmentInfo {
  final String attachmentId;
  final String filename;
  final String mimeType;
  final int size;
  final AttachmentAnalysis? analysis;

  const AttachmentInfo({
    required this.attachmentId,
    required this.filename,
    required this.mimeType,
    required this.size,
    this.analysis,
  });

  bool get isImage =>
      mimeType.toLowerCase().startsWith('image/') ||
      filename.toLowerCase().endsWith('.png') ||
      filename.toLowerCase().endsWith('.jpg') ||
      filename.toLowerCase().endsWith('.jpeg') ||
      filename.toLowerCase().endsWith('.gif');

  factory AttachmentInfo.fromJson(Map<String, dynamic> j) => AttachmentInfo(
        attachmentId: (j['attachment_id'] ?? '').toString(),
        filename: (j['filename'] ?? 'attachment').toString(),
        mimeType: (j['mime_type'] ?? 'application/octet-stream').toString(),
        size: (j['size'] as num?)?.toInt() ?? 0,
        analysis: j['analysis'] is Map<String, dynamic>
            ? AttachmentAnalysis.fromJson(j['analysis'] as Map<String, dynamic>)
            : null,
      );
}

class PlaybookCause {
  final String cause;
  final String likelihood;
  final String why;

  const PlaybookCause({required this.cause, required this.likelihood, required this.why});

  factory PlaybookCause.fromJson(Map<String, dynamic> j) => PlaybookCause(
        cause: (j['cause'] ?? '').toString(),
        likelihood: (j['likelihood'] ?? 'medium').toString(),
        why: (j['why'] ?? '').toString(),
      );
}

class PlaybookStep {
  final String id;
  final String title;
  final String detail;
  final String whatToLookFor;
  final bool done;

  const PlaybookStep({
    required this.id,
    required this.title,
    required this.detail,
    required this.whatToLookFor,
    required this.done,
  });

  factory PlaybookStep.fromJson(Map<String, dynamic> j) => PlaybookStep(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        detail: (j['detail'] ?? '').toString(),
        whatToLookFor: (j['what_to_look_for'] ?? '').toString(),
        done: j['done'] == true,
      );
}

class PlaybookCommand {
  final String label;
  final String command;
  final String meaning;

  const PlaybookCommand({required this.label, required this.command, required this.meaning});

  factory PlaybookCommand.fromJson(Map<String, dynamic> j) => PlaybookCommand(
        label: (j['label'] ?? '').toString(),
        command: (j['command'] ?? '').toString(),
        meaning: (j['meaning'] ?? '').toString(),
      );
}

class ActionPlaybook {
  final String messageId;
  final String plainEnglishGoal;
  final String urgencyReason;
  final List<PlaybookCause> likelyCauses;
  final List<PlaybookStep> steps;
  final List<PlaybookCommand> safeCommands;
  final List<String> questionsForTeam;
  final String escalationHint;
  final String provider;

  const ActionPlaybook({
    required this.messageId,
    required this.plainEnglishGoal,
    required this.urgencyReason,
    required this.likelyCauses,
    required this.steps,
    required this.safeCommands,
    required this.questionsForTeam,
    required this.escalationHint,
    required this.provider,
  });

  factory ActionPlaybook.fromJson(Map<String, dynamic> j) => ActionPlaybook(
        messageId: (j['message_id'] ?? '').toString(),
        plainEnglishGoal: (j['plain_english_goal'] ?? '').toString(),
        urgencyReason: (j['urgency_reason'] ?? '').toString(),
        likelyCauses: ((j['likely_causes'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PlaybookCause.fromJson)
            .toList(),
        steps: ((j['steps'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PlaybookStep.fromJson)
            .toList(),
        safeCommands: ((j['safe_commands'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PlaybookCommand.fromJson)
            .toList(),
        questionsForTeam: ((j['questions_for_team'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        escalationHint: (j['escalation_hint'] ?? '').toString(),
        provider: (j['provider'] ?? '').toString(),
      );
}

class GhostDraftOption {
  final String id;
  final String label;
  final String tone;
  final String body;

  const GhostDraftOption({
    required this.id,
    required this.label,
    required this.tone,
    required this.body,
  });

  factory GhostDraftOption.fromJson(Map<String, dynamic> j) => GhostDraftOption(
        id: (j['id'] ?? '').toString(),
        label: (j['label'] ?? 'Reply').toString(),
        tone: (j['tone'] ?? 'professional').toString(),
        body: (j['body'] ?? '').toString(),
      );
}

class WatchMission {
  final String id;
  final String title;
  final String naturalInstruction;
  final String triggerType;
  final String actionMode;
  final int minHits;
  final int hitCount;
  final String status; // active | triggered | expired | cancelled
  final String lastMatchSummary;
  final String lastMessageId;
  final DateTime? expiresAt;
  final DateTime? triggeredAt;

  const WatchMission({
    required this.id,
    required this.title,
    required this.naturalInstruction,
    required this.triggerType,
    required this.actionMode,
    required this.minHits,
    required this.hitCount,
    required this.status,
    required this.lastMatchSummary,
    required this.lastMessageId,
    required this.expiresAt,
    required this.triggeredAt,
  });

  factory WatchMission.fromJson(Map<String, dynamic> j) => WatchMission(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        naturalInstruction: (j['natural_instruction'] ?? '').toString(),
        triggerType: (j['trigger_type'] ?? 'keyword_match').toString(),
        actionMode: (j['action_mode'] ?? 'alert_vip').toString(),
        minHits: (j['min_hits'] as num?)?.toInt() ?? 1,
        hitCount: (j['hit_count'] as num?)?.toInt() ?? 0,
        status: (j['status'] ?? 'active').toString(),
        lastMatchSummary: (j['last_match_summary'] ?? '').toString(),
        lastMessageId: (j['last_message_id'] ?? '').toString(),
        expiresAt: DateTime.tryParse((j['expires_at'] ?? '').toString()),
        triggeredAt: DateTime.tryParse((j['triggered_at'] ?? '').toString()),
      );
}

class CorrelatedCluster {
  final String id;
  final String title;
  final String probableRootCause;
  final String confidence;
  final String status; // active | recovered
  final int alertCount;
  final int durationMinutes;
  final String startedAt;
  final String rootMessageId;
  final List<String> impactedHosts;
  final List<String> impactedBanks;

  const CorrelatedCluster({
    required this.id,
    required this.title,
    required this.probableRootCause,
    required this.confidence,
    required this.status,
    required this.alertCount,
    required this.durationMinutes,
    required this.startedAt,
    required this.rootMessageId,
    required this.impactedHosts,
    required this.impactedBanks,
  });

  factory CorrelatedCluster.fromJson(Map<String, dynamic> j) => CorrelatedCluster(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        probableRootCause: (j['probable_root_cause'] ?? '').toString(),
        confidence: (j['confidence'] ?? 'medium').toString(),
        status: (j['status'] ?? 'active').toString(),
        alertCount: (j['alert_count'] as num?)?.toInt() ?? 0,
        durationMinutes: (j['duration_minutes'] as num?)?.toInt() ?? 1,
        startedAt: (j['started_at'] ?? '').toString(),
        rootMessageId: (j['root_message_id'] ?? '').toString(),
        impactedHosts: ((j['impacted_hosts'] as List?) ?? const []).map((e) => e.toString()).toList(),
        impactedBanks: ((j['impacted_banks'] as List?) ?? const []).map((e) => e.toString()).toList(),
      );
}

class RcaReport {
  final String clusterId;
  final String title;
  final String whatsappText;
  final String emailText;

  const RcaReport({
    required this.clusterId,
    required this.title,
    required this.whatsappText,
    required this.emailText,
  });

  factory RcaReport.fromJson(Map<String, dynamic> j) => RcaReport(
        clusterId: (j['cluster_id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        whatsappText: (j['whatsapp_text'] ?? '').toString(),
        emailText: (j['email_text'] ?? '').toString(),
      );
}

class WritingDnaProfile {
  final bool enabled;
  final String learnedAt;
  final int sampleCount;
  final String overallStyle;
  final List<String> doUse;
  final List<String> avoid;
  final int bossSamples;
  final int teamSamples;
  final int clientSamples;
  final String bossTone;
  final List<String> bossGreetings;
  final String provider;

  const WritingDnaProfile({
    required this.enabled,
    required this.learnedAt,
    required this.sampleCount,
    required this.overallStyle,
    required this.doUse,
    required this.avoid,
    required this.bossSamples,
    required this.teamSamples,
    required this.clientSamples,
    required this.bossTone,
    required this.bossGreetings,
    required this.provider,
  });

  factory WritingDnaProfile.fromJson(Map<String, dynamic> j) {
    final bc = (j['bucket_counts'] as Map?) ?? const {};
    final bv = (j['boss_voice'] as Map?) ?? const {};
    return WritingDnaProfile(
      enabled: j['enabled'] == true,
      learnedAt: (j['learned_at'] ?? '').toString(),
      sampleCount: (j['sample_count'] as num?)?.toInt() ?? 0,
      overallStyle: (j['overall_style'] ?? '').toString(),
      doUse: ((j['do_use'] as List?) ?? const []).map((e) => e.toString()).toList(),
      avoid: ((j['avoid'] as List?) ?? const []).map((e) => e.toString()).toList(),
      bossSamples: (bc['boss'] as num?)?.toInt() ?? 0,
      teamSamples: (bc['teammate'] as num?)?.toInt() ?? 0,
      clientSamples: (bc['client'] as num?)?.toInt() ?? 0,
      bossTone: (bv['tone_summary'] ?? '').toString(),
      bossGreetings: ((bv['greeting_examples'] as List?) ?? const []).map((e) => e.toString()).toList(),
      provider: (j['provider'] ?? 'none').toString(),
    );
  }
}

class OpsEventItem {
  final String id;
  final String kind; // maintenance | deadline | freeze
  final String title;
  final String entity;
  final DateTime? startsAt;
  final DateTime? endsAt;
  final bool silenceAlerts;
  final String notes;
  final String status;

  const OpsEventItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.entity,
    required this.startsAt,
    required this.endsAt,
    required this.silenceAlerts,
    required this.notes,
    required this.status,
  });

  bool get isActiveNow {
    if (startsAt == null || endsAt == null) return false;
    final now = DateTime.now().toUtc();
    return !now.isBefore(startsAt!.toUtc()) && !now.isAfter(endsAt!.toUtc());
  }

  factory OpsEventItem.fromJson(Map<String, dynamic> j) => OpsEventItem(
        id: (j['id'] ?? '').toString(),
        kind: (j['kind'] ?? 'maintenance').toString(),
        title: (j['title'] ?? '').toString(),
        entity: (j['entity'] ?? 'General').toString(),
        startsAt: DateTime.tryParse((j['starts_at'] ?? '').toString()),
        endsAt: DateTime.tryParse((j['ends_at'] ?? '').toString()),
        silenceAlerts: j['silence_alerts'] == true,
        notes: (j['notes'] ?? '').toString(),
        status: (j['status'] ?? 'scheduled').toString(),
      );
}

class PreShiftBrief {
  final String localLabel;
  final int overnightTotal;
  final int overnightActNow;
  final int overnightWatch;
  final int openIncidentsCount;
  final int openCommitmentsCount;
  final String proactiveBossUpdate;
  final String proactiveWhatsapp;

  const PreShiftBrief({
    required this.localLabel,
    required this.overnightTotal,
    required this.overnightActNow,
    required this.overnightWatch,
    required this.openIncidentsCount,
    required this.openCommitmentsCount,
    required this.proactiveBossUpdate,
    required this.proactiveWhatsapp,
  });

  factory PreShiftBrief.fromJson(Map<String, dynamic> j) => PreShiftBrief(
        localLabel: (j['local_label'] ?? '').toString(),
        overnightTotal: (j['overnight_total'] as num?)?.toInt() ?? 0,
        overnightActNow: (j['overnight_act_now'] as num?)?.toInt() ?? 0,
        overnightWatch: (j['overnight_watch'] as num?)?.toInt() ?? 0,
        openIncidentsCount: (j['open_incidents_count'] as num?)?.toInt() ?? 0,
        openCommitmentsCount: (j['open_commitments_count'] as num?)?.toInt() ?? 0,
        proactiveBossUpdate: (j['proactive_boss_update'] ?? '').toString(),
        proactiveWhatsapp: (j['proactive_whatsapp'] ?? '').toString(),
      );
}

// --- Karl Duet v5.0 Personal Jarvis Models ---

class JarvisMemoryItem {
  final String id;
  final String category; // person | system | preference | personal | fact
  final String subjectKey;
  final String content;
  final String source;
  final DateTime? updatedAt;

  const JarvisMemoryItem({
    required this.id,
    required this.category,
    required this.subjectKey,
    required this.content,
    required this.source,
    required this.updatedAt,
  });

  factory JarvisMemoryItem.fromJson(Map<String, dynamic> j) => JarvisMemoryItem(
        id: (j['id'] ?? '').toString(),
        category: (j['category'] ?? 'fact').toString(),
        subjectKey: (j['subject_key'] ?? '').toString(),
        content: (j['content'] ?? '').toString(),
        source: (j['source'] ?? 'user').toString(),
        updatedAt: DateTime.tryParse((j['updated_at'] ?? '').toString()),
      );
}

class TribalOwnerItem {
  final String id;
  final String topicKey;
  final String topicLabel;
  final String ownerName;
  final String ownerEmail;
  final int mentionCount;
  final String lastSubject;
  final String sampleSnippet;

  const TribalOwnerItem({
    required this.id,
    required this.topicKey,
    required this.topicLabel,
    required this.ownerName,
    required this.ownerEmail,
    required this.mentionCount,
    required this.lastSubject,
    required this.sampleSnippet,
  });

  factory TribalOwnerItem.fromJson(Map<String, dynamic> j) => TribalOwnerItem(
        id: (j['id'] ?? '').toString(),
        topicKey: (j['topic_key'] ?? '').toString(),
        topicLabel: (j['topic_label'] ?? '').toString(),
        ownerName: (j['owner_name'] ?? '').toString(),
        ownerEmail: (j['owner_email'] ?? '').toString(),
        mentionCount: (j['mention_count'] as num?)?.toInt() ?? 1,
        lastSubject: (j['last_subject'] ?? '').toString(),
        sampleSnippet: (j['sample_snippet'] ?? '').toString(),
      );
}

class DejaVuInfo {
  final bool hasDejaVu;
  final String headline;
  final int pastCount;
  final List<TribalOwnerItem> likelyOwners;

  const DejaVuInfo({
    required this.hasDejaVu,
    required this.headline,
    required this.pastCount,
    required this.likelyOwners,
  });

  factory DejaVuInfo.fromJson(Map<String, dynamic> j) => DejaVuInfo(
        hasDejaVu: j['has_deja_vu'] == true,
        headline: (j['headline'] ?? '').toString(),
        pastCount: (j['past_count'] as num?)?.toInt() ?? 0,
        likelyOwners: ((j['likely_owners'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TribalOwnerItem.fromJson)
            .toList(),
      );
}

class SlaRadarItem {
  final String id;
  final String source;
  final String messageId;
  final String person;
  final String subject;
  final String summary;
  final bool isBoss;
  final int minutesWaiting;
  final String risk; // critical | elevated | watching
  final String stageLabel;

  const SlaRadarItem({
    required this.id,
    required this.source,
    required this.messageId,
    required this.person,
    required this.subject,
    required this.summary,
    required this.isBoss,
    required this.minutesWaiting,
    required this.risk,
    required this.stageLabel,
  });

  factory SlaRadarItem.fromJson(Map<String, dynamic> j) => SlaRadarItem(
        id: (j['id'] ?? '').toString(),
        source: (j['source'] ?? 'followup').toString(),
        messageId: (j['message_id'] ?? '').toString(),
        person: (j['person'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        isBoss: j['is_boss'] == true,
        minutesWaiting: (j['minutes_waiting'] as num?)?.toInt() ?? 0,
        risk: (j['risk'] ?? 'watching').toString(),
        stageLabel: (j['stage_label'] ?? '').toString(),
      );
}

class SlaRadarData {
  final String overallStatus; // green | amber | red
  final int criticalCount;
  final int elevatedCount;
  final int totalOpen;
  final List<SlaRadarItem> items;

  const SlaRadarData({
    required this.overallStatus,
    required this.criticalCount,
    required this.elevatedCount,
    required this.totalOpen,
    required this.items,
  });

  factory SlaRadarData.fromJson(Map<String, dynamic> j) => SlaRadarData(
        overallStatus: (j['overall_status'] ?? 'green').toString(),
        criticalCount: (j['critical_count'] as num?)?.toInt() ?? 0,
        elevatedCount: (j['elevated_count'] as num?)?.toInt() ?? 0,
        totalOpen: (j['total_open'] as num?)?.toInt() ?? 0,
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(SlaRadarItem.fromJson)
            .toList(),
      );
}

class PersonalTaskItem {
  final String id;
  final String title;
  final String notes;
  final String priority; // high | normal | low
  final String category; // work | personal
  final DateTime? remindAt;
  final bool reminded;
  final String status; // open | done

  const PersonalTaskItem({
    required this.id,
    required this.title,
    required this.notes,
    required this.priority,
    required this.category,
    required this.remindAt,
    required this.reminded,
    required this.status,
  });

  factory PersonalTaskItem.fromJson(Map<String, dynamic> j) => PersonalTaskItem(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        notes: (j['notes'] ?? '').toString(),
        priority: (j['priority'] ?? 'normal').toString(),
        category: (j['category'] ?? 'personal').toString(),
        remindAt: DateTime.tryParse((j['remind_at'] ?? '').toString()),
        reminded: j['reminded'] == true,
        status: (j['status'] ?? 'open').toString(),
      );
}

class EodWrapupData {
  final String dateLabel;
  final int triagedToday;
  final int noiseFiltered;
  final int criticalToday;
  final int incidentsRecovered;
  final int incidentsActive;
  final int tasksCompletedToday;
  final int tasksOpen;
  final List<String> carryOver;
  final String whatsappText;

  const EodWrapupData({
    required this.dateLabel,
    required this.triagedToday,
    required this.noiseFiltered,
    required this.criticalToday,
    required this.incidentsRecovered,
    required this.incidentsActive,
    required this.tasksCompletedToday,
    required this.tasksOpen,
    required this.carryOver,
    required this.whatsappText,
  });

  factory EodWrapupData.fromJson(Map<String, dynamic> j) => EodWrapupData(
        dateLabel: (j['date_label'] ?? '').toString(),
        triagedToday: (j['triaged_today'] as num?)?.toInt() ?? 0,
        noiseFiltered: (j['noise_filtered'] as num?)?.toInt() ?? 0,
        criticalToday: (j['critical_today'] as num?)?.toInt() ?? 0,
        incidentsRecovered: (j['incidents_recovered'] as num?)?.toInt() ?? 0,
        incidentsActive: (j['incidents_active'] as num?)?.toInt() ?? 0,
        tasksCompletedToday: (j['tasks_completed_today'] as num?)?.toInt() ?? 0,
        tasksOpen: (j['tasks_open'] as num?)?.toInt() ?? 0,
        carryOver: ((j['carry_over'] as List?) ?? const []).map((e) => e.toString()).toList(),
        whatsappText: (j['whatsapp_text'] ?? '').toString(),
      );
}

class TriageDeckCard {
  final String messageId;
  final String threadId;
  final String category;
  final String badge;
  final String sender;
  final String subject;
  final String summary;
  final DateTime? processedAt;
  final String suggestedReply;
  final String ownerHint;
  final String commitmentId;

  const TriageDeckCard({
    required this.messageId,
    required this.threadId,
    required this.category,
    required this.badge,
    required this.sender,
    required this.subject,
    required this.summary,
    required this.processedAt,
    required this.suggestedReply,
    required this.ownerHint,
    required this.commitmentId,
  });

  factory TriageDeckCard.fromJson(Map<String, dynamic> j) => TriageDeckCard(
        messageId: (j['message_id'] ?? '').toString(),
        threadId: (j['thread_id'] ?? '').toString(),
        category: (j['category'] ?? 'noc_watch').toString(),
        badge: (j['badge'] ?? 'ALERT').toString(),
        sender: (j['sender'] ?? '').toString(),
        subject: (j['subject'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        processedAt: DateTime.tryParse((j['processed_at'] ?? '').toString()),
        suggestedReply: (j['suggested_reply'] ?? '').toString(),
        ownerHint: (j['owner_hint'] ?? '').toString(),
        commitmentId: (j['commitment_id'] ?? '').toString(),
      );
}
