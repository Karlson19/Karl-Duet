import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/mail_models.dart';
import '../models/models.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException(this.statusCode, this.message);

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class EmailBotApi {
  String baseUrl;
  String authToken;
  final http.Client _client;

  EmailBotApi({
    required this.baseUrl,
    required this.authToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  String get normalizedBaseUrl => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (authToken.trim().isNotEmpty) 'Authorization': 'Bearer ${authToken.trim()}',
      };

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse('$normalizedBaseUrl$path');
    return query == null ? base : base.replace(queryParameters: query);
  }

  /// Seconds between the server's signs of life when nothing happens. Each one wakes the phone's mobile
  /// radio for a while, so they are as rare as the connection survives.
  static const quietSeconds = 180;

  /// [since]: the last event received, so the server can tell what was missed in between.
  Uri buildWebSocketUri({int? since}) {
    final httpUri = Uri.parse('$normalizedBaseUrl/api/ws');
    final wsScheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(
      scheme: wsScheme,
      queryParameters: {'token': authToken.trim(), 'ping': '$quietSeconds', if (since != null) 'since': '$since'},
    );
  }

  WebSocketChannel connectWebSocket({int? since}) {
    return WebSocketChannel.connect(buildWebSocketUri(since: since));
  }

  Future<Map<String, dynamic>> _decode(http.Response resp) async {
    dynamic decoded;
    try {
      decoded = resp.body.isEmpty ? <String, dynamic>{} : jsonDecode(resp.body);
    } catch (_) {
      decoded = {'detail': resp.body};
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return decoded is Map<String, dynamic> ? decoded : {'data': decoded};
    }
    final detail = decoded is Map ? (decoded['detail'] ?? resp.reasonPhrase ?? 'Request failed') : resp.body;
    throw ApiException(resp.statusCode, detail.toString());
  }

  Future<bool> checkHealth() async {
    final resp = await _client.get(_uri('/api/health')).timeout(const Duration(seconds: 6));
    return resp.statusCode == 200;
  }

  Future<BotStatus> getStatus() async {
    final resp = await _client.get(_uri('/api/status'), headers: _headers).timeout(const Duration(seconds: 10));
    return BotStatus.fromJson(await _decode(resp));
  }

  Future<List<InboxItem>> getInbox({String? category, int limit = 80}) async {
    final q = <String, String>{'limit': '$limit'};
    if (category != null && category.isNotEmpty) q['category'] = category;
    final resp = await _client.get(_uri('/api/inbox', q), headers: _headers).timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(InboxItem.fromJson)
        .toList();
  }

  Future<MessageDetail> getMessageDetail(String messageId) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    return MessageDetail.fromJson(await _decode(resp));
  }

  Future<String> getMessageWhatsapp(String messageId) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId/whatsapp'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    final body = await _decode(resp);
    return (body['whatsapp_text'] ?? '').toString();
  }

  Future<List<PendingActionItem>> getPending() async {
    final resp = await _client.get(_uri('/api/pending'), headers: _headers).timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PendingActionItem.fromJson)
        .toList();
  }

  Future<String> sendPending(String actionId) async {
    final resp = await _client
        .post(_uri('/api/pending/$actionId/send'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    final body = await _decode(resp);
    return (body['message'] ?? 'Sent').toString();
  }

  Future<String> cancelPending(String actionId) async {
    final resp = await _client
        .post(_uri('/api/pending/$actionId/cancel'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return (body['message'] ?? 'Cancelled').toString();
  }

  Future<String> discardPending(String actionId) async {
    final resp = await _client
        .post(_uri('/api/pending/$actionId/discard'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return (body['message'] ?? 'Discarded').toString();
  }

  Future<PendingActionItem> revisePending(String actionId, String instruction) async {
    final resp = await _client
        .post(
          _uri('/api/pending/$actionId/revise'),
          headers: _headers,
          body: jsonEncode({'instruction': instruction}),
        )
        .timeout(const Duration(seconds: 45));
    final body = await _decode(resp);
    return PendingActionItem.fromJson((body['action'] as Map<String, dynamic>));
  }

  Future<List<FollowUpEntry>> getFollowups() async {
    final resp = await _client.get(_uri('/api/followups'), headers: _headers).timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(FollowUpEntry.fromJson)
        .toList();
  }

  Future<String> markFollowupDone(String id) async {
    final resp = await _client
        .post(_uri('/api/followups/$id/done'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return (body['message'] ?? 'Marked done').toString();
  }

  Future<String> snoozeFollowup(String id, {int minutes = 60}) async {
    final resp = await _client
        .post(
          _uri('/api/followups/$id/snooze'),
          headers: _headers,
          body: jsonEncode({'minutes': minutes}),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return (body['message'] ?? 'Snoozed').toString();
  }

  Future<MorningBrief> getBrief({int lookbackHours = 16}) async {
    final resp = await _client
        .get(_uri('/api/brief', {'lookback_hours': '$lookbackHours'}), headers: _headers)
        .timeout(const Duration(seconds: 10));
    return MorningBrief.fromJson(await _decode(resp));
  }

  Future<void> setPaused({required bool pause, double? hours}) async {
    if (pause) {
      final resp = await _client
          .post(
            _uri('/api/control/pause'),
            headers: _headers,
            body: jsonEncode(hours != null ? {'hours': hours} : <String, dynamic>{}),
          )
          .timeout(const Duration(seconds: 10));
      await _decode(resp);
    } else {
      final resp = await _client.post(_uri('/api/control/resume'), headers: _headers).timeout(const Duration(seconds: 10));
      await _decode(resp);
    }
  }

  Future<void> setWatchQuiet({required bool quiet, double? hours}) async {
    if (quiet) {
      final resp = await _client
          .post(
            _uri('/api/control/quiet'),
            headers: _headers,
            body: jsonEncode(hours != null ? {'hours': hours} : <String, dynamic>{}),
          )
          .timeout(const Duration(seconds: 10));
      await _decode(resp);
    } else {
      final resp = await _client.post(_uri('/api/control/unquiet'), headers: _headers).timeout(const Duration(seconds: 10));
      await _decode(resp);
    }
  }

  Future<void> updateRuntimeToggles({
    bool? vipAutoAckEnabled,
    bool? autoArchiveFyi,
    bool? autoMarkFyiRead,
  }) async {
    final payload = <String, dynamic>{};
    if (vipAutoAckEnabled != null) payload['vip_auto_ack_enabled'] = vipAutoAckEnabled;
    if (autoArchiveFyi != null) payload['auto_archive_fyi'] = autoArchiveFyi;
    if (autoMarkFyiRead != null) payload['auto_mark_fyi_read'] = autoMarkFyiRead;
    final resp = await _client
        .post(_uri('/api/control/settings'), headers: _headers, body: jsonEncode(payload))
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<int> markInboxRead({String scope = 'all_inbox'}) async {
    final resp = await _client
        .post(
          _uri('/api/inbox/mark-read'),
          headers: _headers,
          body: jsonEncode({'scope': scope}),
        )
        .timeout(const Duration(seconds: 30));
    final body = await _decode(resp);
    return (body['marked_read'] as num?)?.toInt() ?? 0;
  }

  // --- Connections (Google Calendar, ...) ---

  Future<Map<String, dynamic>> getConnections() async {
    final resp = await _client.get(_uri('/api/connections'), headers: _headers).timeout(const Duration(seconds: 20));
    return _decode(resp);
  }

  Future<Map<String, dynamic>> startConnection(String connectorId, String redirectUri) async {
    final resp = await _client
        .post(
          _uri('/api/connections/$connectorId/start'),
          headers: _headers,
          body: jsonEncode({'redirect_uri': redirectUri}),
        )
        .timeout(const Duration(seconds: 15));
    return _decode(resp);
  }

  Future<Map<String, dynamic>> saveIcalConnection(String url) async {
    final resp = await _client
        .post(
          _uri('/api/connections/ical'),
          headers: _headers,
          body: jsonEncode({'url': url.trim()}),
        )
        .timeout(const Duration(seconds: 25));
    return _decode(resp);
  }

  Future<Map<String, dynamic>> deleteIcalConnection() async {
    final resp = await _client
        .delete(_uri('/api/connections/ical'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    return _decode(resp);
  }

  Future<Map<String, dynamic>> finishConnection({required String state, String? code, String? error}) async {
    final resp = await _client
        .post(
          _uri('/api/connections/finish'),
          headers: _headers,
          body: jsonEncode({'state': state, 'code': code, 'error': error}),
        )
        .timeout(const Duration(seconds: 40));
    return _decode(resp);
  }

  Future<int> triggerPoll() async {
    final resp = await _client.post(_uri('/api/poll'), headers: _headers).timeout(const Duration(seconds: 30));
    final body = await _decode(resp);
    return (body['processed'] as num?)?.toInt() ?? 0;
  }

  Future<PendingActionItem> simulateVip({bool delayed = true}) async {
    final resp = await _client
        .post(
          _uri('/api/test/simulate-vip'),
          headers: _headers,
          body: jsonEncode({'delayed': delayed}),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return PendingActionItem.fromJson(body['action'] as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> getRules() async {
    final resp = await _client.get(_uri('/api/rules'), headers: _headers).timeout(const Duration(seconds: 10));
    return await _decode(resp);
  }

  Future<Map<String, dynamic>> saveRules(Map<String, dynamic> rules) async {
    final resp = await _client
        .put(_uri('/api/rules'), headers: _headers, body: jsonEncode(rules))
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return (body['rules'] as Map<String, dynamic>?) ?? rules;
  }

  Future<LlmHealth> getLlmHealth() async {
    final resp = await _client.get(_uri('/api/llm/health'), headers: _headers).timeout(const Duration(seconds: 10));
    return LlmHealth.fromJson(await _decode(resp));
  }

  Future<List<AuditEntry>> getAudit({int limit = 60}) async {
    final resp = await _client
        .get(_uri('/api/audit', {'limit': '$limit'}), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(AuditEntry.fromJson)
        .toList();
  }

  Future<Map<String, dynamic>> chatWithAgent(
    String message, {
    List<Map<String, String>> history = const [],
    String onScreen = '',
    bool canOperate = false,
    bool overheard = false,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/chat'),
          headers: _headers,
          body: jsonEncode({
            'message': message,
            'history': history,
            'on_screen': onScreen,
            'can_operate': canOperate,
            'overheard': overheard,
          }),
        )
        .timeout(const Duration(seconds: 45));
    return await _decode(resp);
  }

  /// While dictating: is [phrase] words for the page or an order about it? Steps of {do, text}.
  Future<List<Map<String, dynamic>>> decideDictation(String phrase, {String written = '', bool named = false}) async {
    final resp = await _client
        .post(
          _uri('/api/dictation/decide'),
          headers: _headers,
          body: jsonEncode({'phrase': phrase, 'written': written, 'named': named}),
        )
        .timeout(const Duration(seconds: 5));
    final body = await _decode(resp);
    return ((body['steps'] as List?) ?? const []).whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  /// The next thing to press or type in the open app to get [goal] done.
  Future<Map<String, dynamic>> nextPhoneStep({
    required String goal,
    required String app,
    required List<Map<String, dynamic>> screen,
    required List<String> history,
    required List<String> userSaid,
    required List<String> installed,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/phone/step'),
          headers: _headers,
          body: jsonEncode({
            'goal': goal,
            'app': app,
            'screen': screen,
            'history': history,
            'user_said': userSaid,
            'installed': installed,
          }),
        )
        .timeout(const Duration(seconds: 30));
    return await _decode(resp);
  }

  // --- Karl Duet v2.0 Power-Up APIs ---

  Future<String> transcribeVoice(Uint8List audioBytes, {String filename = 'voice.wav'}) async {
    final isWav = audioBytes.length >= 4 &&
        audioBytes[0] == 0x52 &&
        audioBytes[1] == 0x49 &&
        audioBytes[2] == 0x46 &&
        audioBytes[3] == 0x46;
    final resp = await _client
        .post(
          _uri('/api/voice/transcribe'),
          headers: _headers,
          body: jsonEncode({
            'audio_b64': base64Encode(audioBytes),
            'filename': isWav ? 'voice.wav' : filename,
            'content_type': isWav ? 'audio/wav' : 'audio/mp4',
          }),
        )
        .timeout(const Duration(seconds: 35));
    final body = await _decode(resp);
    return (body['text'] ?? '').toString().trim();
  }

  /// Client, system and people names the speech recognizer should expect.
  Future<List<String>> getVoiceVocabulary() async {
    final resp = await _client
        .get(_uri('/api/voice/vocabulary'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['terms'] as List?) ?? const []).map((e) => e.toString()).toList();
  }

  Future<List<IncidentItem>> getIncidents({int hours = 24}) async {
    final resp = await _client
        .get(_uri('/api/incidents', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(IncidentItem.fromJson)
        .toList();
  }

  Future<void> resolveIncident(String key) async {
    final encoded = Uri.encodeComponent(key);
    final resp = await _client
        .post(_uri('/api/incidents/$encoded/resolve'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<ShiftHandover> getHandover({int hours = 12}) async {
    final resp = await _client
        .get(_uri('/api/handover', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return ShiftHandover.fromJson(await _decode(resp));
  }

  Future<AnalyticsData> getAnalytics({int days = 7}) async {
    final resp = await _client
        .get(_uri('/api/analytics', {'days': '$days'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return AnalyticsData.fromJson(await _decode(resp));
  }

  Future<void> setShiftMode(String mode) async {
    final resp = await _client
        .post(
          _uri('/api/control/shift'),
          headers: _headers,
          body: jsonEncode({'mode': mode}),
        )
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<CatchupBrief> getCatchup({int hours = 8}) async {
    final resp = await _client
        .get(_uri('/api/catchup', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return CatchupBrief.fromJson(await _decode(resp));
  }

  Future<List<RunbookNote>> getRunbook() async {
    final resp = await _client
        .get(_uri('/api/runbook'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(RunbookNote.fromJson)
        .toList();
  }

  Future<RunbookNote> saveRunbookNote({
    String? id,
    required String keyword,
    required String title,
    required String steps,
    String replyTemplate = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/runbook'),
          headers: _headers,
          body: jsonEncode({
            if (id != null && id.isNotEmpty) 'id': id,
            'keyword': keyword,
            'title': title,
            'steps': steps,
            'reply_template': replyTemplate,
          }),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return RunbookNote.fromJson(body['note'] as Map<String, dynamic>);
  }

  Future<void> deleteRunbookNote(String id) async {
    final resp = await _client
        .delete(_uri('/api/runbook/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  // --- Today and Mail ---

  Future<TodayBrief> getToday() async {
    final resp = await _client.get(_uri('/api/today'), headers: _headers).timeout(const Duration(seconds: 30));
    return TodayBrief.fromJson(await _decode(resp));
  }

  Future<void> setTodayDone(String id, {bool undo = false}) async {
    final resp = await _client
        .post(_uri('/api/today/done'), headers: _headers, body: jsonEncode({'id': id, 'undo': undo}))
        .timeout(const Duration(seconds: 15));
    await _decode(resp);
  }

  Future<void> snoozeToday(String id, {double hours = 3, bool undo = false}) async {
    final resp = await _client
        .post(_uri('/api/today/snooze'), headers: _headers, body: jsonEncode({'id': id, 'hours': hours, 'undo': undo}))
        .timeout(const Duration(seconds: 15));
    await _decode(resp);
  }

  Future<ConversationList> getConversations(String view, {String search = '', int limit = 60}) async {
    final resp = await _client
        .get(
          _uri('/api/conversations', {'view': view, if (search.isNotEmpty) 'q': search, 'limit': '$limit'}),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 20));
    return ConversationList.fromJson(await _decode(resp));
  }

  Future<ConversationDetail> getConversation(String threadId) async {
    final resp = await _client
        .get(_uri('/api/conversations/$threadId'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    return ConversationDetail.fromJson(await _decode(resp));
  }

  /// Writes the reply and says what only the user can know. It reads the attached files first, so it may take a while.
  Future<({PendingActionItem draft, String missing})> startReply(String threadId, {String notes = ''}) async {
    final resp = await _client
        .post(_uri('/api/conversations/$threadId/start'), headers: _headers, body: jsonEncode({'notes': notes}))
        .timeout(const Duration(seconds: 120));
    final body = await _decode(resp);
    return (
      draft: PendingActionItem.fromJson((body['action'] as Map).cast<String, dynamic>()),
      missing: (body['missing'] ?? '').toString(),
    );
  }

  Future<MagicReplyDraft> generateMagicReply(
    String messageId, {
    required String notes,
    String tone = 'professional',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/magic-reply'),
          headers: _headers,
          body: jsonEncode({'notes': notes, 'tone': tone}),
        )
        .timeout(const Duration(seconds: 45));
    return MagicReplyDraft.fromJson(await _decode(resp));
  }

  Future<String> sendOrDraftDirectReply(
    String messageId, {
    required String bodyText,
    String mode = 'draft',
    String? toOverride,
    List<String>? cc,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/reply'),
          headers: _headers,
          body: jsonEncode({
            'body_text': bodyText,
            'mode': mode,
            if (toOverride != null && toOverride.isNotEmpty) 'to_override': toOverride,
            'cc': ?cc,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final body = await _decode(resp);
    return (body['status'] ?? mode).toString();
  }

  Future<String> forwardMessage(
    String messageId, {
    required String toEmail,
    String note = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/forward'),
          headers: _headers,
          body: jsonEncode({'to_email': toEmail, 'note': note}),
        )
        .timeout(const Duration(seconds: 20));
    final body = await _decode(resp);
    return (body['status'] ?? 'forwarded').toString();
  }

  Future<void> quickMarkRead(String messageId, {bool archive = false}) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/mark-read'),
          headers: _headers,
          body: jsonEncode({'archive': archive}),
        )
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<void> quickSnooze(
    String messageId, {
    int minutes = 30,
    String subject = '',
    String sender = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/snooze'),
          headers: _headers,
          body: jsonEncode({'minutes': minutes, 'subject': subject, 'sender': sender}),
        )
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<List<GmailSearchItem>> searchGmail(String query, {int limit = 25}) async {
    final resp = await _client
        .get(_uri('/api/gmail/search', {'q': query, 'limit': '$limit'}), headers: _headers)
        .timeout(const Duration(seconds: 20));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(GmailSearchItem.fromJson)
        .toList();
  }

  // --- v2.1 APIs: Live Blasts, Weekly Digest, Plain-English Rule Builder, Smart Escalations ---

  Future<List<BlastCampaignItem>> getBlasts({int hours = 24}) async {
    final resp = await _client
        .get(_uri('/api/blasts', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(BlastCampaignItem.fromJson)
        .toList();
  }

  Future<WeeklyDigestData> getWeeklyDigest({int days = 7}) async {
    final resp = await _client
        .get(_uri('/api/weekly-digest', {'days': '$days'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return WeeklyDigestData.fromJson(await _decode(resp));
  }

  Future<RuleProposalPreview> proposeRule(String instruction) async {
    final resp = await _client
        .post(
          _uri('/api/rules/propose'),
          headers: _headers,
          body: jsonEncode({'instruction': instruction}),
        )
        .timeout(const Duration(seconds: 45));
    return RuleProposalPreview.fromJson(await _decode(resp));
  }

  Future<String> applyProposedRule(Map<String, dynamic> proposal) async {
    final resp = await _client
        .post(
          _uri('/api/rules/apply'),
          headers: _headers,
          body: jsonEncode({'proposal': proposal}),
        )
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return 'Rule "${body['name'] ?? ''}" applied & hot-reloaded!';
  }

  Future<List<EscalationRoute>> getEscalations() async {
    final resp = await _client
        .get(_uri('/api/escalations'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(EscalationRoute.fromJson)
        .toList();
  }

  Future<EscalationRoute> saveEscalationRoute({
    String? id,
    required String teamName,
    required String keywords,
    String email = '',
    String whatsappGroup = '',
    String noteTemplate = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/escalations'),
          headers: _headers,
          body: jsonEncode({
            if (id != null && id.isNotEmpty) 'id': id,
            'team_name': teamName,
            'keywords': keywords,
            'email': email,
            'whatsapp_group': whatsappGroup,
            'note_template': noteTemplate,
          }),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return EscalationRoute.fromJson(body['route'] as Map<String, dynamic>);
  }

  Future<void> deleteEscalationRoute(String id) async {
    final resp = await _client
        .delete(_uri('/api/escalations/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  // --- v3.0 APIs: Thread Timeline, Predictions, Owed Commitments, Live Endpoint Monitors ---

  Future<ThreadTimelineData> getMessageThread(String messageId) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId/thread'), headers: _headers)
        .timeout(const Duration(seconds: 20));
    return ThreadTimelineData.fromJson(await _decode(resp));
  }

  Future<List<PredictiveWarning>> getPredictions({int days = 7}) async {
    final resp = await _client
        .get(_uri('/api/predictions', {'days': '$days'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PredictiveWarning.fromJson)
        .toList();
  }

  Future<List<CommitmentItem>> getCommitments() async {
    final resp = await _client
        .get(_uri('/api/commitments'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(CommitmentItem.fromJson)
        .toList();
  }

  Future<Map<String, dynamic>> scanCommitments() async {
    final resp = await _client
        .post(_uri('/api/commitments/scan'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    return await _decode(resp);
  }

  Future<void> markCommitmentDone(String id) async {
    final resp = await _client
        .post(_uri('/api/commitments/$id/done'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<List<MonitoredEndpoint>> getMonitors() async {
    final resp = await _client
        .get(_uri('/api/monitors'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MonitoredEndpoint.fromJson)
        .toList();
  }

  Future<MonitoredEndpoint> saveMonitor({
    String? id,
    required String name,
    required String url,
    String method = 'GET',
    int expectedStatus = 200,
    bool enabled = true,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/monitors'),
          headers: _headers,
          body: jsonEncode({
            if (id != null && id.isNotEmpty) 'id': id,
            'name': name,
            'url': url,
            'method': method,
            'expected_status': expectedStatus,
            'enabled': enabled,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final body = await _decode(resp);
    return MonitoredEndpoint.fromJson(body['endpoint'] as Map<String, dynamic>);
  }

  Future<int> checkMonitorsNow() async {
    final resp = await _client
        .post(_uri('/api/monitors/check'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    final body = await _decode(resp);
    return (body['checked'] as num?)?.toInt() ?? 0;
  }

  Future<void> deleteMonitor(String id) async {
    final resp = await _client
        .delete(_uri('/api/monitors/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  // --- v4.0 APIs: Playbook, Ghost Drafts, Attachments/Vision, Missions, Correlator/RCA, Writing DNA, Maintenance Shield, Pre-Shift Brief ---

  Future<ActionPlaybook> getPlaybook(String messageId, {bool refresh = false}) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId/playbook', {'refresh': '$refresh'}), headers: _headers)
        .timeout(const Duration(seconds: 45));
    return ActionPlaybook.fromJson(await _decode(resp));
  }

  Future<ActionPlaybook> togglePlaybookStep(String messageId, String stepId, bool done) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/playbook/step'),
          headers: _headers,
          body: jsonEncode({'step_id': stepId, 'done': done}),
        )
        .timeout(const Duration(seconds: 10));
    return ActionPlaybook.fromJson(await _decode(resp));
  }

  Future<String> draftPlaybookUpdate(String messageId, String findings) async {
    final resp = await _client
        .post(
          _uri('/api/messages/$messageId/playbook/draft-update'),
          headers: _headers,
          body: jsonEncode({'findings': findings}),
        )
        .timeout(const Duration(seconds: 40));
    final body = await _decode(resp);
    return (body['reply_text'] ?? '').toString();
  }

  Future<List<GhostDraftOption>> getGhostDrafts(String messageId, {bool refresh = false}) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId/ghost-drafts', {'refresh': '$refresh'}), headers: _headers)
        .timeout(const Duration(seconds: 35));
    final body = await _decode(resp);
    return ((body['options'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(GhostDraftOption.fromJson)
        .toList();
  }

  Future<List<AttachmentInfo>> analyzeAttachments(String messageId, {bool refresh = false}) async {
    final resp = await _client
        .post(_uri('/api/messages/$messageId/attachments/analyze', {'refresh': '$refresh'}), headers: _headers)
        .timeout(const Duration(seconds: 60));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(AttachmentInfo.fromJson)
        .toList();
  }

  Future<List<WatchMission>> getMissions() async {
    final resp = await _client
        .get(_uri('/api/missions'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(WatchMission.fromJson)
        .toList();
  }

  Future<WatchMission> createMission({
    required String instruction,
    String threadId = '',
    String senderHint = '',
    String subjectHint = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/missions'),
          headers: _headers,
          body: jsonEncode({
            'instruction': instruction,
            'thread_id': threadId,
            'sender_hint': senderHint,
            'subject_hint': subjectHint,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final body = await _decode(resp);
    return WatchMission.fromJson(body['mission'] as Map<String, dynamic>);
  }

  Future<void> cancelMission(String id) async {
    final resp = await _client
        .delete(_uri('/api/missions/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<List<CorrelatedCluster>> getCorrelations({int hours = 24}) async {
    final resp = await _client
        .get(_uri('/api/correlations', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(CorrelatedCluster.fromJson)
        .toList();
  }

  Future<RcaReport> getRcaReport(String clusterId, {int hours = 48}) async {
    final resp = await _client
        .get(_uri('/api/correlations/$clusterId/rca', {'hours': '$hours'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return RcaReport.fromJson(await _decode(resp));
  }

  Future<WritingDnaProfile> getWritingDna() async {
    final resp = await _client
        .get(_uri('/api/writing-dna'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    return WritingDnaProfile.fromJson(await _decode(resp));
  }

  Future<WritingDnaProfile> learnWritingDna() async {
    final resp = await _client
        .post(_uri('/api/writing-dna/learn'), headers: _headers)
        .timeout(const Duration(seconds: 60));
    return WritingDnaProfile.fromJson(await _decode(resp));
  }

  Future<WritingDnaProfile> toggleWritingDna(bool enabled) async {
    final resp = await _client
        .post(
          _uri('/api/writing-dna/toggle'),
          headers: _headers,
          body: jsonEncode({'enabled': enabled}),
        )
        .timeout(const Duration(seconds: 10));
    return WritingDnaProfile.fromJson(await _decode(resp));
  }

  Future<List<OpsEventItem>> getOpsEvents() async {
    final resp = await _client
        .get(_uri('/api/ops-events'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(OpsEventItem.fromJson)
        .toList();
  }

  Future<OpsEventItem> createOpsEvent({
    required String kind,
    required String title,
    required String entity,
    required String startsAt,
    required String endsAt,
    bool silenceAlerts = true,
    String notes = '',
  }) async {
    final resp = await _client
        .post(
          _uri('/api/ops-events'),
          headers: _headers,
          body: jsonEncode({
            'kind': kind,
            'title': title,
            'entity': entity,
            'starts_at': startsAt,
            'ends_at': endsAt,
            'silence_alerts': silenceAlerts,
            'notes': notes,
          }),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return OpsEventItem.fromJson(body['event'] as Map<String, dynamic>);
  }

  Future<int> scanOpsEvents() async {
    final resp = await _client
        .post(_uri('/api/ops-events/scan'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    final body = await _decode(resp);
    return (body['added'] as num?)?.toInt() ?? 0;
  }

  Future<void> deleteOpsEvent(String id) async {
    final resp = await _client
        .delete(_uri('/api/ops-events/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<PreShiftBrief> getPreShiftBrief() async {
    final resp = await _client
        .get(_uri('/api/preshift-brief'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return PreShiftBrief.fromJson(await _decode(resp));
  }

  // --- v5.0 Personal Jarvis APIs ---

  Future<List<JarvisMemoryItem>> getMemories({String? category}) async {
    final resp = await _client
        .get(
          _uri('/api/memories', category != null ? {'category': category} : null),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(JarvisMemoryItem.fromJson)
        .toList();
  }

  Future<JarvisMemoryItem> createMemory(String content, {String category = ''}) async {
    final resp = await _client
        .post(
          _uri('/api/memories'),
          headers: _headers,
          body: jsonEncode({'content': content, 'category': category}),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return JarvisMemoryItem.fromJson(body['memory'] as Map<String, dynamic>);
  }

  Future<void> deleteMemory(String id) async {
    final resp = await _client
        .delete(_uri('/api/memories/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<List<TribalOwnerItem>> getTribalOwners({String query = ''}) async {
    final resp = await _client
        .get(_uri('/api/tribal', query.isNotEmpty ? {'q': query} : null), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TribalOwnerItem.fromJson)
        .toList();
  }

  Future<int> mineTribalKnowledge({int days = 30}) async {
    final resp = await _client
        .post(_uri('/api/tribal/mine', {'days': '$days'}), headers: _headers)
        .timeout(const Duration(seconds: 15));
    final body = await _decode(resp);
    return (body['mined_topics'] as num?)?.toInt() ?? 0;
  }

  Future<DejaVuInfo> getMessageDejaVu(String messageId) async {
    final resp = await _client
        .get(_uri('/api/messages/$messageId/deja-vu'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return DejaVuInfo.fromJson(await _decode(resp));
  }

  Future<SlaRadarData> getSlaRadar() async {
    final resp = await _client
        .get(_uri('/api/sla-radar'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    return SlaRadarData.fromJson(await _decode(resp));
  }

  Future<Map<String, dynamic>> draftSlaInterim(String itemId) async {
    final resp = await _client
        .post(_uri('/api/sla-radar/$itemId/interim-draft'), headers: _headers)
        .timeout(const Duration(seconds: 35));
    return await _decode(resp);
  }

  Future<List<PersonalTaskItem>> getPersonalTasks({String status = 'open'}) async {
    final resp = await _client
        .get(_uri('/api/tasks', {'status': status}), headers: _headers)
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PersonalTaskItem.fromJson)
        .toList();
  }

  Future<PersonalTaskItem> createPersonalTask(String text, {String? category}) async {
    final resp = await _client
        .post(
          _uri('/api/tasks'),
          headers: _headers,
          body: jsonEncode({
            'text': text,
            'category': ?category,
          }),
        )
        .timeout(const Duration(seconds: 10));
    final body = await _decode(resp);
    return PersonalTaskItem.fromJson(body['task'] as Map<String, dynamic>);
  }

  Future<void> completePersonalTask(String id, {bool done = true}) async {
    final resp = await _client
        .post(
          _uri('/api/tasks/$id/complete'),
          headers: _headers,
          body: jsonEncode({'done': done}),
        )
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<void> deletePersonalTask(String id) async {
    final resp = await _client
        .delete(_uri('/api/tasks/$id'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(resp);
  }

  Future<EodWrapupData> getEodWrapup() async {
    final resp = await _client
        .get(_uri('/api/eod-wrapup'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return EodWrapupData.fromJson(await _decode(resp));
  }

  Future<List<TriageDeckCard>> getTriageDeck({int limit = 20}) async {
    final resp = await _client
        .get(_uri('/api/triage-deck', {'limit': '$limit'}), headers: _headers)
        .timeout(const Duration(seconds: 12));
    final body = await _decode(resp);
    return ((body['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TriageDeckCard.fromJson)
        .toList();
  }
}
