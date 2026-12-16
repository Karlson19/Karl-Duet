import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/models.dart';
import '../services/emailbot_api.dart';
import '../services/native_bridge.dart';
import '../services/notification_service.dart';
import 'dictation.dart';
import 'local_commands.dart';

const String _kPrefUrl = 'emailbot_base_url';
const String _kPrefToken = 'emailbot_auth_token';
const String _kPrefDark = 'emailbot_dark_mode';
const String _kPrefWatchdog = 'karl_duet_watchdog_enabled';
const String _kPrefAutoSpeak = 'karl_duet_tts_auto_speak';
const String _kPrefWake = 'karl_duet_hey_jarvis';

const String _kCompileUrl = String.fromEnvironment(
  'EMAILBOT_URL',
  defaultValue: 'http://127.0.0.1:8080',
);
const String _kCompileToken = String.fromEnvironment(
  'EMAILBOT_TOKEN',
  defaultValue: '',
);

/// Lower-cases a spoken command, straightens curly quotes, drops a leading "Jarvis," and
/// trailing punctuation, so the command patterns below can require a whole-sentence match.
String voiceCommandText(String spoken) {
  var t = spoken.toLowerCase().replaceAll('’', "'").trim();
  t = t.replaceFirst(RegExp(r"^(?:(?:hey|ok|okay)\s+)?jarvis\b[\s,:.!?-]*"), '');
  t = t.replaceFirst(RegExp(r'[\s.!?,]+$'), '');
  return t.replaceAll(RegExp(r'[,;:]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

final jarvisExitCommand = RegExp(
    r"^(?:(?:ok(?:ay)?|alright|thanks?|thank\s+you)\s+)*(?:stop|exit|goodbye|bye|done|that'?s\s+all|that\s+will\s+be\s+all|i'?m\s+done|stop\s+(?:listening|jarvis))(?:\s+jarvis)?(?:\s+thanks?|\s+thank\s+you)?$");
final jarvisSendCommand = RegExp(
    r"^(?:yes\s+|ok(?:ay)?\s+)?(?:please\s+)?(?:send|approve(?:\s+and\s+send)?)(?:\s+(?:it|that|the\s+(?:reply|draft|email)))?(?:\s+now)?(?:\s+please)?$");
final jarvisCancelCommand = RegExp(
    r"^(?:no\s+)?(?:please\s+)?(?:cancel|discard)(?:\s+(?:it|that|the\s+(?:reply|draft|email)))?(?:\s+please)?$");
final jarvisMarkAllReadCommand = RegExp(
    r"^(?:please\s+)?mark\s+(?:all|everything)(?:\s+(?:my\s+)?(?:emails?|mail|inbox))?\s+(?:as\s+)?read(?:\s+please)?$");
final jarvisSyncCommand = RegExp(r"^(?:please\s+)?(?:sync|refresh|check)\s+(?:my\s+|the\s+)?inbox(?:\s+now)?(?:\s+please)?$");

/// "Hey Jarvis …", including the ways recognizers mishear it. Without "hey", only close spellings count.
final jarvisWakePhrase = RegExp(
    r"^(?:(?:hey|hi|ok|okay|yo)[\s,]+(?:jarvis|jervis|jarvas|javis|charvis|travis)|jarvis|jervis|javis|(?:hey\s+)?karl\s+duet)\b[,:.!?\s]*(.*)$",
    caseSensitive: false,
    dotAll: true);

/// "Hey Jarvis" said part-way through a longer stretch of talk.
final _wakeInside = RegExp(r'\b(?:hey|ok|okay)[\s,]+jarvis\b[,:.!?\s]*(.*)$', caseSensitive: false, dotAll: true);
final _standDown = RegExp(r'^(?:please )?(?:stop listening|go to sleep|stand down|turn (?:yourself )?off)(?: (?:please|now))*$');

/// A message Jarvis has read back and will send only after a yes.
class MessageToConfirm {
  final Map<String, dynamic> action;

  /// Jarvis knows who, and is waiting to hear what to say.
  final bool needsText;
  final DateTime until;
  const MessageToConfirm(this.action, {required this.needsText, required this.until});

  String get app => action['type'] == 'whatsapp_draft' ? 'WhatsApp' : 'SMS';
  String get to {
    final name = (action['contact'] ?? '').toString();
    return name.isEmpty ? (action['phone'] ?? '').toString() : name;
  }

  String get phone => (action['phone'] ?? '').toString();
  String get text => (action['text'] ?? '').toString();
}

class AppController extends ChangeNotifier {
  late final EmailBotApi api;
  final NotificationService notifications = NotificationService();

  bool initialized = false;
  bool isDarkMode = true;
  bool isLoading = false;
  bool isPolling = false;
  bool isMarkingRead = false;
  bool isChatThinking = false;

  /// The phone is carrying out what was just asked (sending a message can take a few seconds).
  bool phoneBusy = false;
  bool isRecordingVoice = false;
  bool isTranscribingVoice = false;
  bool jarvisActive = false;
  String jarvisPhase = 'idle'; // idle | speaking | listening | thinking
  String jarvisSubtitle = '';
  bool wakeWordEnabled = false;
  String wakeWordStatus = 'Off';
  bool _wakeProcessing = false;
  bool _wakeToggleBusy = false;
  DateTime? _wakeFollowupUntil;
  List<Map<String, dynamic>> _pendingDeviceSuggestions = const [];
  DateTime? _pendingSuggestionsExpiresAt;

  /// After "Hey Jarvis" alone, how long the next phrase counts as the command.
  @visibleForTesting
  Duration wakeFollowupWindow = const Duration(seconds: 10);
  Timer? _followupTimer;
  Timer? _pillTimer;
  String? _nextCommand;
  bool _wakeWanted = false;
  bool _inCall = false;

  /// Words heard so far while the microphone is open.
  String voicePartial = '';

  /// What the user has allowed on this phone: mic, hands, notifications, onDeviceSpeech.
  Map<String, bool> phoneAbilities = const {};

  /// True while Jarvis types whatever is said into the open app.
  bool dictating = false;
  DictationSession _dictation = DictationSession();
  String _heldWords = '';
  bool _stopWakeAfterDictation = false;
  Timer? _dictationTimer;
  Future<void> _typing = Future.value();

  MessageToConfirm? _messageToConfirm;
  ListeningTurn? _capture;
  DateTime? _vocabularyLoadedAt;
  bool pushNotificationsEnabled = true;
  bool watchdogEnabled = false;
  bool ttsAutoSpeak = false;
  bool wsConnected = false;
  String? errorMessage;
  String? liveEventBanner;

  BotStatus? status;
  List<InboxItem> inbox = const [];
  List<PendingActionItem> pending = const [];
  List<FollowUpEntry> followups = const [];
  MorningBrief? brief;
  LlmHealth? llmHealth;
  List<AuditEntry> audit = const [];
  Map<String, dynamic>? rulesJson;
  List<IncidentItem> incidents = const [];
  AnalyticsData? analytics;
  List<RunbookNote> runbooks = const [];
  List<BlastCampaignItem> blasts = const [];
  WeeklyDigestData? weeklyDigest;
  List<EscalationRoute> escalations = const [];
  List<PredictiveWarning> predictions = const [];
  List<CommitmentItem> commitments = const [];
  List<MonitoredEndpoint> monitors = const [];
  List<WatchMission> missions = const [];
  List<CorrelatedCluster> correlations = const [];
  WritingDnaProfile? writingDna;
  List<OpsEventItem> opsEvents = const [];
  PreShiftBrief? preShiftBrief;
  List<JarvisMemoryItem> memories = const [];
  List<TribalOwnerItem> tribalOwners = const [];
  SlaRadarData? slaRadar;
  List<PersonalTaskItem> personalTasks = const [];
  bool isLearningDna = false;
  final List<ChatTurn> chatTurns = [];

  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _reconnectTimer;
  Timer? _countdownTimer;
  Timer? _periodicRefreshTimer;
  int _reconnectSeconds = 2;
  bool _disposed = false;

  AppController() {
    api = EmailBotApi(baseUrl: _kCompileUrl, authToken: _kCompileToken);
    NativeBridge.onPhrase = _onPhrase;
    NativeBridge.onPartial = _onPartial;
    NativeBridge.onWakeStopped = _onWakeStopped;
    NativeBridge.onAbilities = _onAbilities;
    NativeBridge.onActionResult = _onActionResult;
  }

  bool get isConfigured => api.normalizedBaseUrl.isNotEmpty && api.authToken.trim().isNotEmpty;

  int get urgentBadgeCount => pending.length + followups.length + commitments.length;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_kPrefUrl);
    final savedToken = prefs.getString(_kPrefToken);
    isDarkMode = prefs.getBool(_kPrefDark) ?? true;
    watchdogEnabled = prefs.getBool(_kPrefWatchdog) ?? false;
    ttsAutoSpeak = prefs.getBool(_kPrefAutoSpeak) ?? false;

    if (savedUrl != null && savedUrl.isNotEmpty) {
      api.baseUrl = savedUrl;
    }
    if (savedToken != null && savedToken.isNotEmpty) {
      api.authToken = savedToken;
    } else if (_kCompileToken.isNotEmpty) {
      api.authToken = _kCompileToken;
    }

    initialized = true;
    notifyListeners();

    // Before anything that can wait on a prompt: after a restart in the background, hearing
    // "Hey Jarvis" again is the reason this is running at all.
    unawaited(_restoreVoice(wake: prefs.getBool(_kPrefWake) ?? false));

    await notifications.init(onAction: _handleNotificationAction);
    if (watchdogEnabled) {
      await NativeBridge.setWatchdogEnabled(true);
    }

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (pending.any((p) => p.isDelayedAck)) {
        notifyListeners();
      }
    });

    _periodicRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (isConfigured && !isLoading) {
        refreshAll(silent: true);
      }
    });

    if (isConfigured) {
      await refreshAll();
      _connectWebSocket();
    }
  }

  Future<void> toggleTheme() async {
    isDarkMode = !isDarkMode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPrefDark, isDarkMode);
  }

  Future<bool> saveConnection(String url, String token) async {
    api.baseUrl = url.trim();
    api.authToken = token.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPrefUrl, api.baseUrl);
    await prefs.setString(_kPrefToken, api.authToken);

    _disconnectWebSocket();
    final ok = await refreshAll();
    if (ok) {
      _connectWebSocket();
    }
    return ok;
  }

  Future<bool> refreshAll({bool silent = false}) async {
    if (!isConfigured) return false;
    if (!silent) {
      isLoading = true;
      errorMessage = null;
      notifyListeners();
    }
    try {
      final results = await Future.wait<dynamic>([
        api.getStatus(),
        api.getInbox(limit: 100),
        api.getPending(),
        api.getFollowups(),
        api.getBrief(),
        api.getLlmHealth(),
        api.getAudit(limit: 50),
        api.getRules(),
        api.getIncidents(hours: 24).catchError((_) => <IncidentItem>[]),
        api.getAnalytics(days: 7).catchError((_) => AnalyticsData.fromJson(const {})),
        api.getRunbook().catchError((_) => <RunbookNote>[]),
        api.getBlasts(hours: 24).catchError((_) => <BlastCampaignItem>[]),
        api.getWeeklyDigest(days: 7).catchError((_) => WeeklyDigestData.fromJson(const {})),
        api.getEscalations().catchError((_) => <EscalationRoute>[]),
        api.getPredictions(days: 7).catchError((_) => <PredictiveWarning>[]),
        api.getCommitments().catchError((_) => <CommitmentItem>[]),
        api.getMonitors().catchError((_) => <MonitoredEndpoint>[]),
        api.getMissions().catchError((_) => <WatchMission>[]),
        api.getCorrelations(hours: 24).catchError((_) => <CorrelatedCluster>[]),
        api.getWritingDna().catchError((_) => WritingDnaProfile.fromJson(const {})),
        api.getOpsEvents().catchError((_) => <OpsEventItem>[]),
        api.getPreShiftBrief().catchError((_) => PreShiftBrief.fromJson(const {})),
        api.getMemories().catchError((_) => <JarvisMemoryItem>[]),
        api.getTribalOwners().catchError((_) => <TribalOwnerItem>[]),
        api.getSlaRadar().catchError((_) => SlaRadarData.fromJson(const {})),
        api.getPersonalTasks(status: 'open').catchError((_) => <PersonalTaskItem>[]),
      ]);
      unawaited(_loadVocabulary());
      status = results[0] as BotStatus;
      inbox = results[1] as List<InboxItem>;
      pending = results[2] as List<PendingActionItem>;
      followups = results[3] as List<FollowUpEntry>;
      brief = results[4] as MorningBrief;
      llmHealth = results[5] as LlmHealth;
      audit = results[6] as List<AuditEntry>;
      rulesJson = results[7] as Map<String, dynamic>;
      incidents = results[8] as List<IncidentItem>;
      analytics = results[9] as AnalyticsData;
      runbooks = results[10] as List<RunbookNote>;
      blasts = results[11] as List<BlastCampaignItem>;
      weeklyDigest = results[12] as WeeklyDigestData;
      escalations = results[13] as List<EscalationRoute>;
      predictions = results[14] as List<PredictiveWarning>;
      commitments = results[15] as List<CommitmentItem>;
      monitors = results[16] as List<MonitoredEndpoint>;
      missions = results[17] as List<WatchMission>;
      correlations = results[18] as List<CorrelatedCluster>;
      writingDna = results[19] as WritingDnaProfile;
      opsEvents = results[20] as List<OpsEventItem>;
      preShiftBrief = results[21] as PreShiftBrief;
      memories = results[22] as List<JarvisMemoryItem>;
      tribalOwners = results[23] as List<TribalOwnerItem>;
      slaRadar = results[24] as SlaRadarData;
      personalTasks = results[25] as List<PersonalTaskItem>;
      errorMessage = null;
      _syncHomeWidget();
      return true;
    } catch (e) {
      errorMessage = e.toString();
      return false;
    } finally {
      isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _connectWebSocket() {
    if (!isConfigured || _disposed) return;
    _disconnectWebSocket();
    try {
      _wsChannel = api.connectWebSocket();
      _wsChannel!.ready.catchError((_) {});
      _wsSub = _wsChannel!.stream.listen(
        (raw) {
          if (_disposed) return;
          try {
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            final type = (msg['type'] ?? '').toString();
            if (type == 'connected') {
              wsConnected = true;
              _reconnectSeconds = 2;
              notifyListeners();
              return;
            }
            if (type == 'ping') return;

            final data = (msg['data'] as Map?) ?? const {};
            if (type == 'vip_ack_queued') {
              final subj = (data['subject'] ?? '').toString();
              final rec = (data['recipient'] ?? 'VIP').toString();
              final aid = (data['action_id'] ?? '').toString();
              liveEventBanner = 'VIP Auto-Ack queued for $rec';
              if (pushNotificationsEnabled) {
                notifications.showVipAlarm(
                  actionId: aid,
                  title: '🚨 VIP Boss Auto-Ack ($rec)',
                  body: '$subj — "${data['draft_body'] ?? ''}"',
                );
              }
            } else if (type == 'email_processed') {
              final cat = (data['category'] ?? 'mail').toString();
              final subj = (data['subject'] ?? '').toString();
              final sender = (data['sender'] ?? '').toString();
              final mid = (data['message_id'] ?? '').toString();
              final sig = (data['signal_class'] ?? (cat == 'noc_watch' ? 'noc_watch' : 'noc_act_now')).toString();
              final notified = data['notified'] == true;
              if (cat == 'noc_act_now' || cat == 'vip') {
                liveEventBanner = subj;
                if (pushNotificationsEnabled) {
                  notifications.showSignalAlert(
                    signalClass: cat == 'vip' ? 'vip_boss' : sig,
                    title: sig == 'outage_storm'
                        ? 'OUTAGE STORM · $subj'
                        : sig == 'blast_stalled'
                            ? 'BLAST STALLED · $subj'
                            : '[ACT NOW] $subj',
                    body: (data['summary'] ?? 'From: $sender').toString(),
                    messageId: mid,
                  );
                }
              } else if (cat == 'noc_watch' && notified) {
                liveEventBanner = 'Watch: $subj';
                if (pushNotificationsEnabled) {
                  notifications.showSignalAlert(
                    signalClass: 'noc_watch',
                    title: '[WATCH] $subj',
                    body: (data['summary'] ?? 'From: $sender').toString(),
                    messageId: mid,
                  );
                }
              }
            } else if (type == 'followup_nudged') {
              final subj = (data['subject'] ?? '').toString();
              final rec = (data['recipient'] ?? 'VIP').toString();
              final isPersonalReminder = subj.startsWith('⏰') || rec.startsWith('Jarvis');
              final isSlaWarning = subj.startsWith('🔥');
              liveEventBanner = isPersonalReminder ? subj : '⏰ Follow-up due: $subj';
              if (pushNotificationsEnabled) {
                notifications.showUrgentAlert(
                  title: isPersonalReminder
                      ? 'Jarvis Reminder'
                      : (isSlaWarning ? 'Boss SLA Alert ($rec)' : '⏰ Follow-Up Reminder ($rec)'),
                  body: isPersonalReminder
                      ? subj
                      : (isSlaWarning
                          ? '$subj — Open Karl Duet to send a 1-tap interim update.'
                          : 'You acked "$subj" earlier — send your real update!'),
                  subText: isPersonalReminder ? 'REMINDER' : (isSlaWarning ? 'SLA RISK' : 'FOLLOW-UP'),
                );
              }
            }
            refreshAll(silent: true);
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _disconnectWebSocket() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    try {
      _wsChannel?.sink.close();
    } catch (_) {}
    _wsChannel = null;
    wsConnected = false;
  }

  void _scheduleReconnect() {
    if (_disposed || !isConfigured) return;
    wsConnected = false;
    notifyListeners();
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: _reconnectSeconds), () {
      _reconnectSeconds = (_reconnectSeconds * 2).clamp(2, 20);
      _connectWebSocket();
    });
  }

  void clearBanner() {
    liveEventBanner = null;
    notifyListeners();
  }

  // --- User actions ---

  Future<String> triggerManualPoll() async {
    isPolling = true;
    notifyListeners();
    try {
      final count = await api.triggerPoll();
      await refreshAll(silent: true);
      return count == 0 ? 'Inbox synced — no new emails.' : 'Synced $count new email(s)!';
    } finally {
      isPolling = false;
      notifyListeners();
    }
  }

  Future<String> togglePaused(bool pause, {double? hours}) async {
    await api.setPaused(pause: pause, hours: hours);
    await refreshAll(silent: true);
    return pause ? 'VIP Auto-Ack paused.' : 'VIP Auto-Ack resumed.';
  }

  Future<String> toggleWatchQuiet(bool quiet, {double? hours}) async {
    await api.setWatchQuiet(quiet: quiet, hours: hours);
    await refreshAll(silent: true);
    return quiet ? '2 NOC Watch pings muted.' : '2 NOC Watch pings restored.';
  }

  Future<String> updateToggles({
    bool? vipAutoAckEnabled,
    bool? autoArchiveFyi,
    bool? autoMarkFyiRead,
  }) async {
    await api.updateRuntimeToggles(
      vipAutoAckEnabled: vipAutoAckEnabled,
      autoArchiveFyi: autoArchiveFyi,
      autoMarkFyiRead: autoMarkFyiRead,
    );
    await refreshAll(silent: true);
    return 'Settings updated live.';
  }

  Future<String> markInboxRead({String scope = 'all_inbox'}) async {
    isMarkingRead = true;
    notifyListeners();
    try {
      final count = await api.markInboxRead(scope: scope);
      await refreshAll(silent: true);
      return count == 0
          ? 'No unread messages matched that scope.'
          : 'Marked $count email(s) as read in Gmail!';
    } finally {
      isMarkingRead = false;
      notifyListeners();
    }
  }

  Future<String> sendAction(String id) async {
    final msg = await api.sendPending(id);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> cancelAction(String id) async {
    final msg = await api.cancelPending(id);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> discardAction(String id) async {
    final msg = await api.discardPending(id);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> reviseAction(String id, String instruction) async {
    await api.revisePending(id, instruction);
    await refreshAll(silent: true);
    return 'Draft revised and updated in Gmail.';
  }

  Future<String> markFollowupDone(String id) async {
    final msg = await api.markFollowupDone(id);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> snoozeFollowup(String id, {int minutes = 60}) async {
    final msg = await api.snoozeFollowup(id, minutes: minutes);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> saveRules(Map<String, dynamic> updated) async {
    rulesJson = await api.saveRules(updated);
    await refreshAll(silent: true);
    return 'Rules saved & hot-reloaded on backend!';
  }

  Future<String> createDemoVipCard({bool delayed = true}) async {
    final created = await api.simulateVip(delayed: delayed);
    await refreshAll(silent: true);
    if (pushNotificationsEnabled) {
      await notifications.showUrgentAlert(
        title: '🚨 Simulated VIP Boss Card',
        body: '${created.subject} — Tap Cancel or Send Now in Queue.',
      );
    }
    return delayed
        ? 'Simulated VIP countdown card added to Queue (no real email).'
        : 'Simulated VIP approval draft added to Queue (no real email).';
  }

  // --- Claude Duet Agent Chat ---

  static const _kEmptyAnswer = "Sorry, I didn't get an answer for that. Try asking again.";
  static const _kBusyAnswer = 'Still working on your last question. Give me a second.';
  static const _kOfflineAnswer = "I couldn't reach your server just now. Try again in a moment.";

  static String _extractSpokenSim(String low) {
    final m = RegExp(
      r'\b(?:on|using|via|with|from)\s+(?:my\s+)?(mtn|telecel|vodafone|voda|airteltigo|airtel\s*tigo|at|tigo|airtel|glo|sim\s*1|sim\s*one|first\s+sim|sim\s*2|sim\s*two|second\s+sim)\b',
      caseSensitive: false,
    ).firstMatch(low);
    if (m == null) return '';
    final raw = (m.group(1) ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    const map = {
      'mtn': 'mtn',
      'telecel': 'telecel',
      'vodafone': 'telecel',
      'voda': 'telecel',
      'airteltigo': 'airteltigo',
      'airtel tigo': 'airteltigo',
      'at': 'airteltigo',
      'tigo': 'airteltigo',
      'airtel': 'airteltigo',
      'glo': 'glo',
      'sim 1': 'sim1',
      'sim1': 'sim1',
      'sim one': 'sim1',
      'first sim': 'sim1',
      'sim 2': 'sim2',
      'sim2': 'sim2',
      'sim two': 'sim2',
      'second sim': 'sim2',
    };
    return map[raw] ?? raw;
  }

  /// Match a hands-free spoken choice ("1", "option 2", "first one on MTN", "yes", "Mummy Work", "cancel")
  /// against pending contact suggestions so calling works 100% autonomously without touching the screen.
  @visibleForTesting
  static Map<String, dynamic>? matchVoiceSuggestionPick(
    String raw,
    List<Map<String, dynamic>> suggestions,
  ) {
    if (suggestions.isEmpty) return null;
    final low = voiceCommandText(raw);
    if (low.isEmpty) return null;

    if (RegExp(r'^(?:no|nope|cancel|never\s*mind|forget\s+it|none)$').hasMatch(low)) {
      return const {'_cancel': true};
    }

    final simOverride = _extractSpokenSim(low);
    final strippedSim = low
        .replaceAll(
          RegExp(
            r'\b(?:on|using|via|with|from)\s+(?:my\s+)?(?:mtn|telecel|vodafone|voda|airteltigo|airtel\s*tigo|at|tigo|airtel|glo|sim\s*1|sim\s*one|first\s+sim|sim\s*2|sim\s*two|second\s+sim)(?:\s+(?:sim|line|network|card))?\b',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    Map<String, dynamic>? pickIndex(int idx) {
      if (idx < 0 || idx >= suggestions.length) return null;
      final rawAct = suggestions[idx]['action'];
      if (rawAct is! Map) return null;
      final act = rawAct.map((k, v) => MapEntry(k.toString(), v));
      if (simOverride.isNotEmpty) {
        act['sim'] = simOverride;
      }
      return {
        'name': (suggestions[idx]['name'] ?? '').toString(),
        'spoken_name': (suggestions[idx]['spoken_name'] ?? suggestions[idx]['name'] ?? '').toString(),
        'action': act,
      };
    }

    // 1. Single-option confirmation ("yes", "yeah", "call her", "go ahead", "yes on MTN")
    if (suggestions.length == 1 &&
        RegExp(r'^(?:yes|yeah|yep|yup|sure|ok|okay|go\s+ahead|do\s+it|call(?:\s+(?:her|him|them|it|now))?)$')
            .hasMatch(strippedSim)) {
      return pickIndex(0);
    }

    // 2. Ordinal / numeric picks ("1", "option 2", "call the first one", "pick number 2 on MTN")
    final ordPatterns = <int, RegExp>{
      0: RegExp(r'^(?:(?:option|number|choice|pick|select|call)\s+)*(?:the\s+)?(?:1|one|first)(?:\s+one)?$'),
      1: RegExp(r'^(?:(?:option|number|choice|pick|select|call)\s+)*(?:the\s+)?(?:2|two|second)(?:\s+one)?$'),
      2: RegExp(r'^(?:(?:option|number|choice|pick|select|call)\s+)*(?:the\s+)?(?:3|three|third)(?:\s+one)?$'),
      3: RegExp(r'^(?:(?:option|number|choice|pick|select|call)\s+)*(?:the\s+)?(?:4|four|fourth)(?:\s+one)?$'),
    };
    for (final entry in ordPatterns.entries) {
      if (entry.value.hasMatch(strippedSim)) {
        return pickIndex(entry.key);
      }
    }

    // 3. Name match against suggestions ("mummy work", "call john osei on mtn")
    final cleanedTarget = strippedSim
        .replaceFirst(RegExp(r'^(?:call|dial|phone|ring|pick|choose|select|whatsapp)\s+'), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleanedTarget.length >= 2) {
      final targetWords = cleanedTarget.split(' ').where((w) => w.isNotEmpty).toList();
      int bestIdx = -1;
      int bestScore = 0;
      for (var i = 0; i < suggestions.length; i++) {
        final rawName = (suggestions[i]['spoken_name'] ?? suggestions[i]['name'] ?? '').toString();
        final normName = rawName
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (normName.isEmpty) continue;
        var score = 0;
        if (normName == cleanedTarget) {
          score = 100;
        } else if (normName.contains(cleanedTarget) || cleanedTarget.contains(normName)) {
          score = 80;
        } else if (targetWords.isNotEmpty && targetWords.every((w) => normName.contains(w))) {
          score = 70;
        }
        if (score > bestScore) {
          bestScore = score;
          bestIdx = i;
        }
      }
      if (bestIdx >= 0 && bestScore >= 70) {
        return pickIndex(bestIdx);
      }
    }
    return null;
  }

  /// Asks Jarvis and returns the answer it showed, or null if a previous question is still running.
  /// [speakReply]: null follows the Auto-Speak setting; voice questions pass true (voice in, voice
  /// out), and callers that speak the answer themselves (Jarvis mode, wake word) pass false.
  Future<String?> sendChatMessage(String text, {bool? speakReply, bool inCall = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final speak = speakReply ?? ttsAutoSpeak;

    // Anything the phone can do alone happens at once, even while a question is still loading
    final job = _phoneJob(trimmed, inCall: inCall);
    if (job != null) {
      chatTurns.add(ChatTurn(role: 'user', text: trimmed, onPhone: true));
      notifyListeners();
      final before = _pendingDeviceSuggestions;
      phoneBusy = true;
      final String reply;
      try {
        reply = await job();
      } finally {
        phoneBusy = false;
      }
      final asked = _pendingDeviceSuggestions;
      addPhoneReply(reply, suggestions: identical(before, asked) ? const [] : asked);
      if (speak && !dictating) NativeBridge.speak(reply);
      return reply;
    }
    if (isChatThinking) return null;

    // Hands-free autonomous voice picker: if Jarvis just read numbered contact options, resolve locally in 0ms!
    final exp = _pendingSuggestionsExpiresAt;
    if (_pendingDeviceSuggestions.isNotEmpty && exp != null && DateTime.now().isBefore(exp)) {
      final picked = matchVoiceSuggestionPick(trimmed, _pendingDeviceSuggestions);
      if (picked != null) {
        _pendingDeviceSuggestions = const [];
        _pendingSuggestionsExpiresAt = null;
        chatTurns.add(ChatTurn(role: 'user', text: trimmed));
        if (picked['_cancel'] == true) {
          const msg = 'Cancelled.';
          chatTurns.add(ChatTurn(role: 'assistant', text: msg, providerTag: 'on your phone'));
          notifyListeners();
          if (speak) NativeBridge.speak(msg);
          return msg;
        }
        final action = (picked['action'] as Map).map((k, v) => MapEntry(k.toString(), v));
        final execRes = await _runPhoneAction(action);
        final said = _wordsFor(execRes);
        final replyText = said.isNotEmpty ? said : 'Calling ${picked['spoken_name']}.';
        chatTurns.add(
          ChatTurn(
            role: 'assistant',
            text: replyText,
            deviceAction: action,
            providerTag: 'on your phone',
            onPhone: true,
            actionExecuted: execRes['ok'] == true && !awaitingVoiceReply,
            deviceActionStatus: (execRes['message'] ?? '').toString().trim(),
          ),
        );
        notifyListeners();
        if (speak) NativeBridge.speak(replyText);
        return replyText;
      }
      // Unrelated new question: clear stale suggestions and proceed normally
      _pendingDeviceSuggestions = const [];
      _pendingSuggestionsExpiresAt = null;
    }

    final historyPayload = chatTurns.where((t) => !t.onPhone).map((t) => t.toHistoryJson()).toList();
    chatTurns.add(ChatTurn(role: 'user', text: trimmed));
    isChatThinking = true;
    notifyListeners();

    try {
      final resp = await api.chatWithAgent(trimmed, history: historyPayload);
      final highlights =
          ((resp['highlights'] as List?) ?? const []).map((e) => e.toString()).toList();
      final prov = (resp['provider'] ?? '').toString();
      final ms = (resp['latency_ms'] as num?)?.toInt();
      final rawAnswer = (resp['answer'] ?? '').toString().trim();
      final answerText = rawAnswer.isEmpty ? _kEmptyAnswer : rawAnswer; // never a silent blank reply
      final rawDeviceAction = resp['device_action'];
      Map<String, dynamic>? deviceAction;
      if (rawDeviceAction is Map && rawDeviceAction.isNotEmpty) {
        deviceAction = _safeServerAction(rawDeviceAction.map((k, v) => MapEntry(k.toString(), v)));
      }
      var effectiveAnswer = answerText;
      var turn = ChatTurn(
        role: 'assistant',
        text: answerText,
        highlights: highlights,
        suggestedAction: (resp['suggested_action'] ?? 'none').toString(),
        suggestedActionLabel: (resp['suggested_action_label'] ?? '').toString(),
        deviceAction: deviceAction,
        providerTag: prov.isNotEmpty ? '$prov${ms != null ? ' · ${ms}ms' : ''}' : '',
      );
      chatTurns.add(turn);
      if (deviceAction != null) {
        final execRes = await _runPhoneAction(deviceAction);
        final ok = execRes['ok'] == true && !awaitingVoiceReply;
        final statusMsg = (execRes['message'] ?? '').toString().trim();
        final spokenOverride = (execRes['spoken'] ?? '').toString().trim();
        final suggestions = _pendingDeviceSuggestions;
        turn.actionExecuted = ok;
        turn.deviceActionStatus = statusMsg;
        turn.deviceSuggestions = suggestions;
        if (execRes['override_answer'] == true && statusMsg.isNotEmpty) {
          effectiveAnswer = statusMsg;
          turn = ChatTurn(
            role: 'assistant',
            text: effectiveAnswer,
            highlights: highlights,
            suggestedAction: turn.suggestedAction,
            suggestedActionLabel: turn.suggestedActionLabel,
            deviceAction: deviceAction,
            providerTag: turn.providerTag,
            actionExecuted: ok,
            deviceActionStatus: statusMsg,
            deviceSuggestions: suggestions,
          );
          chatTurns[chatTurns.length - 1] = turn;
        } else if (spokenOverride.isNotEmpty) {
          effectiveAnswer = spokenOverride;
        }
      }
      if (speak) NativeBridge.speak(effectiveAnswer);
      return effectiveAnswer;
    } catch (e) {
      chatTurns.add(
        ChatTurn(
          role: 'assistant',
          text: 'Could not reach the agent right now: $e',
        ),
      );
      if (speak) NativeBridge.speak(_kOfflineAnswer);
      return _kOfflineAnswer;
    } finally {
      isChatThinking = false;
      notifyListeners();
    }
  }

  static bool _deviceActionLeavesApp(Map<String, dynamic> action) {
    const externalTypes = {
      'spotify_play',
      'maps_navigate',
      'maps_search',
      'order_food',
      'book_ride',
      'youtube_search',
      'whatsapp_draft',
      'sms_draft',
      'call_dial',
      'open_app',
    };
    return externalTypes.contains((action['type'] ?? '').toString());
  }

  // --- Things the phone does by itself ---

  /// What [text] asks the phone to do, or null when it is a question for the server.
  Future<String> Function()? _phoneJob(String text, {required bool inCall}) {
    final waiting = messageToConfirm;
    if (waiting != null) {
      final (reply, words) = parseMessageReply(text);
      if (reply == MessageReply.cancel) return () async => cancelMessage();
      if (reply == MessageReply.change) return () => _reword(waiting, words);
      if (waiting.needsText) return () => _reword(waiting, text.replaceFirst(_tellThem, ''));
      if (reply == MessageReply.send) return confirmMessage;
      _messageToConfirm = null; // a new subject: a later "yes" must not send the old message
    }
    final kind = _messageKindToAddress;
    if (kind != null) {
      _messageKindToAddress = null;
      if (parseMessageReply(text).$1 == MessageReply.cancel) return () async => 'Okay.';
      final to = parseLocalCommand(text, inCall: inCall) == null ? parseRecipient(text) : null;
      if (to != null) {
        return () async => _wordsFor(await _runPhoneAction(
            {'type': kind, 'contact': to.contact, 'phone': to.phone, 'text': to.text}));
      }
    }
    return switch (parseLocalCommand(text, inCall: inCall)) {
      null => null,
      PhoneCommand(:final action) when action['contact'] == '' && action['phone'] == '' => () async {
          _askWho((action['type'] ?? '').toString());
          return 'Who should I message?';
        },
      PhoneCommand(:final action) => () async => _wordsFor(await _runPhoneAction(action)),
      StartDictation(:final app) => () => startDictation(app: app),
      TypeWords(:final words) => () async => switch (await NativeBridge.typeText(words)) {
            TypeResult.done => 'Typed.',
            TypeResult.noField => 'Tap where you want it first, then ask me again.',
            TypeResult.password => "I don't type into password boxes.",
            TypeResult.noHands => _kNeedsHands,
          },
    };
  }

  static const _kNeedsHands = 'Switch on Jarvis hands first. It is under System, Phone control.';
  static final _tellThem = RegExp(r'^(?:tell|ask) (?:him|her|them)(?: that)?\s+', caseSensitive: false);

  /// The message waiting for a yes, if any.
  MessageToConfirm? get messageToConfirm {
    final m = _messageToConfirm;
    return m != null && DateTime.now().isBefore(m.until) ? m : null;
  }

  /// "Send a WhatsApp message" without a name: the kind of message, while waiting to hear who it is for.
  String? _messageKind;
  DateTime _messageKindUntil = DateTime.fromMillisecondsSinceEpoch(0);

  String? get _messageKindToAddress =>
      DateTime.now().isBefore(_messageKindUntil) ? _messageKind : null;
  set _messageKindToAddress(String? kind) => _messageKind = kind;

  void _askWho(String kind) {
    _messageKind = kind;
    _messageKindUntil = DateTime.now().add(const Duration(seconds: 60));
  }

  /// Jarvis asked something ("Send it?", "Which Ama?") and the next thing said answers it.
  bool get awaitingVoiceReply =>
      messageToConfirm != null || _messageKindToAddress != null || _pendingDeviceSuggestions.isNotEmpty;

  Future<String> confirmMessage() async {
    final m = messageToConfirm;
    if (m == null || m.needsText) return 'There is no message waiting.';
    _messageToConfirm = null;
    notifyListeners();
    return _wordsFor(await _runPhoneAction(m.action));
  }

  /// Adds what the phone answered to the chat, as if Jarvis had said it.
  void addPhoneReply(String text, {List<Map<String, dynamic>> suggestions = const []}) {
    chatTurns.add(ChatTurn(
      role: 'assistant',
      text: text,
      providerTag: 'on your phone',
      onPhone: true,
      deviceSuggestions: suggestions,
    ));
    notifyListeners();
  }

  String cancelMessage() {
    _messageToConfirm = null;
    notifyListeners();
    return 'Okay, not sent.';
  }

  Future<String> _reword(MessageToConfirm m, String text) async =>
      _wordsFor(await _runPhoneAction({...m.action, 'text': text.trim()}..remove('confirmed')));

  static String _wordsFor(Map<String, dynamic> result) {
    final spoken = (result['spoken'] ?? '').toString().trim();
    return spoken.isNotEmpty ? spoken : (result['message'] ?? '').toString().trim();
  }

  Future<Map<String, dynamic>> _runPhoneAction(Map<String, dynamic> action) async {
    final result = await NativeBridge.executeDeviceAction(action);
    _noteResult(result);
    return result;
  }

  void _noteResult(Map<String, dynamic> result) {
    _pendingDeviceSuggestions = _parseDeviceSuggestions(result['suggestions']);
    _pendingSuggestionsExpiresAt =
        _pendingDeviceSuggestions.isEmpty ? null : DateTime.now().add(const Duration(seconds: 90));
    final next = result['action'];
    final needsText = result['needs_text'] == true;
    _messageToConfirm = next is Map && (needsText || result['needs_confirm'] == true)
        ? MessageToConfirm(
            next.map((k, v) => MapEntry(k.toString(), v)),
            needsText: needsText,
            until: DateTime.now().add(const Duration(seconds: 90)),
          )
        : null;
  }

  /// Emails can talk an AI into things, so what comes back from the server never gets to send a
  /// message unasked or reach the controls that only your own words may use.
  static Map<String, dynamic>? _safeServerAction(Map<String, dynamic> action) {
    const onlyOnYourWord = {
      'call_control', 'press', 'toggle', 'screen', 'new_note', 'phone_info', 'contact_number', //
    };
    if (onlyOnYourWord.contains(action['type'])) return null;
    return action..remove('confirmed');
  }

  /// Something that had to wait for a permission prompt has now finished.
  void _onActionResult(Map<String, dynamic> result) {
    if (_disposed) return;
    _noteResult(result);
    final reply = _wordsFor(result);
    if (reply.isEmpty) return;
    addPhoneReply(reply);
    unawaited(NativeBridge.speak(reply));
  }

  static List<Map<String, dynamic>> _parseDeviceSuggestions(dynamic raw) {
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is Map) {
        final mapped = item.map((k, v) => MapEntry(k.toString(), v));
        final act = mapped['action'];
        if (act is Map) {
          mapped['action'] = act.map((k, v) => MapEntry(k.toString(), v));
        }
        out.add(mapped);
      }
    }
    return out;
  }

  Future<String> executeDeviceActionForTurn(ChatTurn turn, {Map<String, dynamic>? overrideAction}) async {
    final action = overrideAction ?? turn.deviceAction;
    if (action == null || action.isEmpty) return 'No device action attached.';
    final execRes = await _runPhoneAction(action);
    turn.actionExecuted = execRes['ok'] == true && !awaitingVoiceReply;
    turn.deviceActionStatus = (execRes['message'] ?? '').toString();
    if (_pendingDeviceSuggestions.isNotEmpty || turn.actionExecuted) {
      turn.deviceSuggestions = _pendingDeviceSuggestions;
    }
    notifyListeners();
    return turn.deviceActionStatus.isNotEmpty
        ? turn.deviceActionStatus
        : (turn.actionExecuted ? 'Action executed.' : 'Action could not run.');
  }

  Future<String> executeChatAction(ChatTurn turn) async {
    String result;
    switch (turn.suggestedAction) {
      case 'sync_now':
        result = await triggerManualPoll();
        break;
      case 'mark_inbox_read':
        result = await markInboxRead(scope: 'all_inbox');
        break;
      case 'mark_fyi_watch_read':
        result = await markInboxRead(scope: 'fyi_and_watch');
        break;
      case 'pause_vip':
        result = await togglePaused(true);
        break;
      case 'resume_vip':
        result = await togglePaused(false);
        break;
      case 'quiet_watch':
        result = await toggleWatchQuiet(true);
        break;
      case 'unquiet_watch':
        result = await toggleWatchQuiet(false);
        break;
      default:
        return 'No action to execute.';
    }
    turn.actionExecuted = true;
    notifyListeners();
    return result;
  }

  /// Starts a fresh page and returns the old one, so it can be put back with [restoreChat].
  List<ChatTurn> clearChat() {
    final old = List.of(chatTurns);
    chatTurns.clear();
    _messageToConfirm = null;
    _messageKind = null;
    _pendingDeviceSuggestions = const [];
    notifyListeners();
    return old;
  }

  void restoreChat(List<ChatTurn> old) {
    chatTurns.insertAll(0, old);
    notifyListeners();
  }

  // --- Karl Duet v2.0 Power-Up Controllers ---

  void _syncHomeWidget() {
    final st = status;
    if (st == null) return;
    NativeBridge.updateHomeWidget(
      actNow: st.activeIncidentCount > 0 ? st.activeIncidentCount : st.metric('noc_act_now'),
      pending: pending.length,
      followups: followups.length,
      noiseCrushed: analytics?.noiseCrushed ?? st.metric('noc_fyi'),
      shiftMode: st.shiftMode,
      online: wsConnected,
    );
  }

  Future<void> _handleNotificationAction(String actionId, String? payload) async {
    if (payload == null || payload.isEmpty) return;
    try {
      if (actionId == 'cancel_ack' && payload.startsWith('action:')) {
        await cancelAction(payload.substring(7));
      } else if (actionId == 'send_ack' && payload.startsWith('action:')) {
        await sendAction(payload.substring(7));
      } else if (actionId == 'mark_read' && payload.startsWith('msg:')) {
        await quickMarkMessageRead(payload.substring(4));
      } else if (actionId == 'snooze_30' && payload.startsWith('msg:')) {
        await quickSnoozeMessage(payload.substring(4), minutes: 30);
      }
    } catch (_) {}
  }

  Future<bool> toggleWatchdog(bool enabled) async {
    watchdogEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPrefWatchdog, enabled);
    return NativeBridge.setWatchdogEnabled(enabled);
  }

  Future<void> toggleTtsAutoSpeak(bool enabled) async {
    ttsAutoSpeak = enabled;
    if (!enabled) await NativeBridge.stopSpeaking();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPrefAutoSpeak, enabled);
  }

  Future<bool> startVoiceCapture() async {
    voicePartial = '';
    _capture = await NativeBridge.listen(hold: true);
    isRecordingVoice = _capture != null;
    notifyListeners();
    return isRecordingVoice;
  }

  Future<String?> stopVoiceAndTranscribe() async {
    final turn = _capture;
    if (turn == null || !isRecordingVoice) return null;
    _capture = null;
    isRecordingVoice = false;
    isTranscribingVoice = true;
    notifyListeners();
    try {
      await NativeBridge.finishListening();
      return await _wordsOf(await turn.heard);
    } finally {
      voicePartial = '';
      isTranscribingVoice = false;
      notifyListeners();
    }
  }

  Future<void> cancelVoiceCapture() async {
    _capture = null;
    isRecordingVoice = false;
    voicePartial = '';
    notifyListeners();
    await NativeBridge.cancelListening();
  }

  /// The phone's own words when it found any (a fraction of a second), else the server's Whisper.
  Future<String> _wordsOf(HeardTurn turn) async {
    final wav = turn.wav;
    if (turn.text.isNotEmpty || wav == null || wav.isEmpty) return turn.text;
    jarvisSubtitle = 'Transcribing on your server…';
    notifyListeners();
    return (await api.transcribeVoice(wav)).trim();
  }

  Future<void> speakText(String text) => NativeBridge.speak(text);

  Future<void> stopSpeaking() => NativeBridge.stopSpeaking();

  // --- Jarvis voice overlay: captions, hold-to-talk, interrupt ---

  /// What Jarvis last heard you say (shown as a live caption).
  String jarvisHeard = '';

  /// What Jarvis is saying, or last said (shown as a live caption).
  String jarvisReply = '';

  bool _jarvisSkipBriefing = false;
  bool _jarvisHolding = false;
  Future<void>? _jarvisLoop;

  /// True while the user presses and holds the orb to keep talking.
  bool get jarvisHolding => _jarvisHolding;

  /// True while a Jarvis session is still winding down after it was stopped.
  bool get jarvisBusy => _jarvisLoop != null;

  /// Opens a Jarvis voice session. With [briefing], Jarvis speaks the live
  /// morning brief first; otherwise it goes straight to listening.
  Future<void> startJarvisSession({bool briefing = true}) async {
    if (jarvisActive || _jarvisLoop != null) return;
    jarvisHeard = '';
    jarvisReply = '';
    _jarvisSkipBriefing = !briefing;
    final loop = startJarvisMorningMode();
    _jarvisSkipBriefing = false;
    _jarvisLoop = loop;
    try {
      await loop;
    } finally {
      _jarvisLoop = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// Press-and-hold started: keep listening past the usual window until
  /// release. Pressing while Jarvis speaks interrupts it.
  void beginJarvisHold() {
    _jarvisHolding = true;
    if (isRecordingVoice) NativeBridge.holdListening(true);
    if (jarvisActive && jarvisPhase == 'speaking') {
      NativeBridge.stopSpeaking();
    }
    notifyListeners();
  }

  /// Press released. With [submit], the current listening turn ends now and
  /// what was said goes to Jarvis.
  void endJarvisHold({required bool submit}) {
    _jarvisHolding = false;
    if (isRecordingVoice) submit ? NativeBridge.finishListening() : NativeBridge.holdListening(false);
    notifyListeners();
  }

  /// Ends the current listening turn early ("I'm done talking").
  void finishJarvisTurn() => NativeBridge.finishListening();

  /// Cuts Jarvis off mid-sentence; the session moves on to listening.
  Future<void> interruptJarvis() => NativeBridge.stopSpeaking();

  Future<void> _jarvisSay(String text) {
    jarvisReply = text;
    notifyListeners();
    return NativeBridge.speakAndWait(text);
  }

  Future<void> speakMorningBriefing() async {
    final b = brief;
    final st = status;
    final activeInc = incidents.where((i) => i.status == 'active').toList();
    final buf = StringBuffer();
    buf.write('Karl Duet briefing. ');
    if (pending.isNotEmpty) {
      buf.write('You have ${pending.length} pending VIP approval action. ');
    }
    if (followups.isNotEmpty) {
      buf.write('${followups.length} open follow-ups awaiting your update. ');
    }
    if (activeInc.isNotEmpty) {
      buf.write('${activeInc.length} active critical incidents, led by ${activeInc.first.title}. ');
    } else {
      buf.write('No active critical server incidents right now. ');
    }
    if (b != null) {
      buf.write(
        'Over the last ${b.lookbackHours} hours, ${b.totalProcessed} emails were triaged and ${b.fyiCount} routine alerts were filtered silently.',
      );
    } else if (st != null) {
      buf.write('${st.metric('noc_fyi')} routine alerts filtered today.');
    }
    await NativeBridge.speak(buf.toString());
  }

  Future<String> setShiftMode(String mode) async {
    await api.setShiftMode(mode);
    await refreshAll(silent: true);
    const labels = {
      'on_shift': 'On-Shift mode active — full NOC & VIP alerts.',
      'night_watch': 'Night Watch active — 2 NOC Watch muted, Act Now & VIP loud.',
      'off_shift': 'Off-Shift active — only VIP Boss & multi-server storms break through.',
      'pto': 'PTO mode active — auto-sends paused & routine alerts silenced.',
    };
    return labels[mode] ?? 'Shift mode updated.';
  }

  Future<CatchupBrief> fetchCatchup({int hours = 8}) => api.getCatchup(hours: hours);

  Future<String> resolveIncident(String key) async {
    await api.resolveIncident(key);
    await refreshAll(silent: true);
    return 'Incident marked resolved.';
  }

  Future<ShiftHandover> fetchHandover({int hours = 12}) => api.getHandover(hours: hours);

  Future<String> saveRunbookNote({
    String? id,
    required String keyword,
    required String title,
    required String steps,
    String replyTemplate = '',
  }) async {
    await api.saveRunbookNote(
      id: id,
      keyword: keyword,
      title: title,
      steps: steps,
      replyTemplate: replyTemplate,
    );
    await refreshAll(silent: true);
    return 'Runbook note saved!';
  }

  Future<String> deleteRunbookNote(String id) async {
    await api.deleteRunbookNote(id);
    await refreshAll(silent: true);
    return 'Runbook note removed.';
  }

  Future<String> quickMarkMessageRead(String messageId, {bool archive = false}) async {
    await api.quickMarkRead(messageId, archive: archive);
    return archive ? 'Marked read & archived in Gmail.' : 'Marked read in Gmail.';
  }

  Future<String> quickSnoozeMessage(
    String messageId, {
    int minutes = 30,
    String subject = '',
    String sender = '',
  }) async {
    await api.quickSnooze(messageId, minutes: minutes, subject: subject, sender: sender);
    await refreshAll(silent: true);
    return 'Snoozed for ${minutes}m — added to Follow-Ups!';
  }

  Future<List<GmailSearchItem>> searchGmail(String query) => api.searchGmail(query);

  Future<RuleProposalPreview> proposeRuleFromEnglish(String instruction) =>
      api.proposeRule(instruction);

  Future<String> applyProposedRule(Map<String, dynamic> proposal) async {
    final msg = await api.applyProposedRule(proposal);
    await refreshAll(silent: true);
    return msg;
  }

  Future<String> saveEscalationRoute({
    String? id,
    required String teamName,
    required String keywords,
    String email = '',
    String whatsappGroup = '',
    String noteTemplate = '',
  }) async {
    await api.saveEscalationRoute(
      id: id,
      teamName: teamName,
      keywords: keywords,
      email: email,
      whatsappGroup: whatsappGroup,
      noteTemplate: noteTemplate,
    );
    await refreshAll(silent: true);
    return 'Escalation route saved.';
  }

  Future<String> deleteEscalationRoute(String id) async {
    await api.deleteEscalationRoute(id);
    await refreshAll(silent: true);
    return 'Escalation route removed.';
  }

  Future<void> testAlertSignature(String signalClass) =>
      notifications.testSignature(signalClass);

  // --- v3.0 Controllers: Commitments, Monitors, Hands-Free Jarvis Mode ---

  Future<String> scanCommitments() async {
    final res = await api.scanCommitments();
    await refreshAll(silent: true);
    return 'Scanned inbox: ${res['added'] ?? 0} new owed reply(s), ${res['auto_closed'] ?? 0} auto-cleared.';
  }

  Future<String> markCommitmentDone(String id) async {
    await api.markCommitmentDone(id);
    await refreshAll(silent: true);
    return 'Marked owed reply done.';
  }

  Future<String> saveMonitor({
    String? id,
    required String name,
    required String url,
    String method = 'GET',
    int expectedStatus = 200,
    bool enabled = true,
  }) async {
    await api.saveMonitor(
      id: id,
      name: name,
      url: url,
      method: method,
      expectedStatus: expectedStatus,
      enabled: enabled,
    );
    await refreshAll(silent: true);
    return 'Endpoint monitor saved & checked!';
  }

  Future<String> checkMonitorsNow() async {
    final n = await api.checkMonitorsNow();
    await refreshAll(silent: true);
    return 'Probed $n endpoint(s).';
  }

  Future<String> deleteMonitor(String id) async {
    await api.deleteMonitor(id);
    await refreshAll(silent: true);
    return 'Monitor removed.';
  }

  /// Build concise spoken morning summary text.
  String buildSpokenBriefingScript() {
    final activeInc = incidents.where((i) => i.status == 'active').toList();
    final stalled = blasts.where((b) => b.isStalled).toList();
    final downMons = monitors.where((m) => m.lastStatus == 'down').toList();
    final buf = StringBuffer('Karl Duet morning brief. ');
    if (pending.isNotEmpty) {
      buf.write('You have ${pending.length} pending VIP approval action. ');
    }
    if (commitments.isNotEmpty) {
      buf.write('${commitments.length} owed replies waiting on you. ');
    }
    if (downMons.isNotEmpty) {
      buf.write('Warning: ${downMons.first.name} endpoint is down. ');
    }
    if (stalled.isNotEmpty) {
      buf.write('Alert: ${stalled.first.account} SMS blast appears stalled. ');
    }
    if (activeInc.isNotEmpty) {
      buf.write('${activeInc.length} active critical incidents, led by ${activeInc.first.title}. ');
    } else {
      buf.write('All critical servers are calm right now. ');
    }
    if (predictions.isNotEmpty) {
      buf.write('Early warning: ${predictions.first.title}. ');
    }
    buf.write('How can I help? Say a command or say stop to exit.');
    return buf.toString();
  }

  /// Hands-free conversation: speak the brief, listen until you pause, answer, and listen again.
  Future<void> startJarvisMorningMode() async {
    if (jarvisActive) return;
    jarvisActive = true;
    jarvisPhase = 'speaking';
    jarvisSubtitle = 'Delivering live morning brief…';
    notifyListeners();
    _closeFollowup();

    try {
      await _jarvisSay(_jarvisSkipBriefing ? '' : buildSpokenBriefingScript());

      var emptyTurns = 0;
      while (jarvisActive && !_disposed) {
        jarvisPhase = 'listening';
        voicePartial = '';
        jarvisSubtitle = 'Listening… speak naturally (say "stop" to finish)';
        notifyListeners();

        // The phone decides when you have finished: at your first real pause, however long you talk
        final turn = await NativeBridge.listen(hold: _jarvisHolding);
        if (turn == null || !jarvisActive) {
          if (turn != null) await NativeBridge.cancelListening();
          jarvisSubtitle = 'Microphone permission required — tap Mic once to grant.';
          break;
        }
        isRecordingVoice = true;
        notifyListeners();
        final heard = await turn.heard;
        isRecordingVoice = false;
        voicePartial = '';
        if (!jarvisActive) break;

        jarvisPhase = 'thinking';
        jarvisSubtitle = 'Working on it…';
        notifyListeners();

        final spoken = await _wordsOf(heard);
        if (!jarvisActive) break;

        if (spoken.isEmpty) {
          emptyTurns++;
          jarvisHeard = '';
          if (emptyTurns >= 2) {
            jarvisSubtitle = 'Standing by — Jarvis Mode ended.';
            break;
          }
          jarvisPhase = 'speaking';
          jarvisSubtitle = 'Didn\'t catch that — try again or say stop.';
          notifyListeners();
          await _jarvisSay('I did not catch that. What would you like me to do?');
          continue;
        }
        emptyTurns = 0;
        final low = voiceCommandText(spoken);
        jarvisSubtitle = 'Heard: "$spoken"';
        jarvisHeard = spoken;
        jarvisReply = '';
        notifyListeners();

        if (jarvisExitCommand.hasMatch(low)) {
          jarvisPhase = 'speaking';
          notifyListeners();
          await _jarvisSay('Standing by. Have a smooth shift.');
          break;
        }

        final replyToSpeak = await _spokenShortcut(spoken, emailReplies: true) ??
            await sendChatMessage(spoken, speakReply: false) ??
            _kBusyAnswer;

        if (dictating) break; // what comes next is typing, not a question
        if (!jarvisActive) break;
        jarvisPhase = 'speaking';
        jarvisSubtitle = replyToSpeak;
        notifyListeners();
        await _jarvisSay(replyToSpeak);
        if (awaitingVoiceReply) continue;
        final lastTurn = chatTurns.isNotEmpty ? chatTurns.last : null;
        final lastAction = lastTurn?.deviceAction;
        if (lastTurn != null &&
            lastTurn.actionExecuted &&
            lastAction != null &&
            _deviceActionLeavesApp(lastAction)) {
          break;
        }
      }
    } catch (e) {
      jarvisSubtitle = 'Jarvis error: $e';
    } finally {
      jarvisActive = false;
      jarvisPhase = 'idle';
      isRecordingVoice = false;
      if (!_disposed) notifyListeners();
      _showWakeIdle();
    }
  }

  /// Commands that work in every voice mode, or null. A shortcut fires only when the whole sentence
  /// is the command: "who's the sender?" once matched "send" and approved a pending reply.
  Future<String?> _spokenShortcut(String spoken, {required bool emailReplies}) async {
    if (messageToConfirm != null) return null; // "send it" means that message
    final low = voiceCommandText(spoken);
    if (jarvisMarkAllReadCommand.hasMatch(low)) return markInboxRead(scope: 'all_inbox');
    if (jarvisSyncCommand.hasMatch(low)) return triggerManualPoll();
    if (emailReplies && pending.isNotEmpty) {
      if (jarvisCancelCommand.hasMatch(low)) return cancelAction(pending.first.id);
      if (jarvisSendCommand.hasMatch(low)) return sendAction(pending.first.id);
    }
    if (low.startsWith('watch ') || low.contains('watch mission')) {
      final m = await createWatchMission(instruction: spoken);
      return 'Watch mission activated: ${m.title}.';
    }
    return null;
  }

  Future<void> stopJarvisMode() async {
    jarvisActive = false;
    jarvisPhase = 'idle';
    if (isRecordingVoice) {
      isRecordingVoice = false;
      await NativeBridge.cancelListening();
    }
    await NativeBridge.stopSpeaking();
    notifyListeners();
  }

  // --- v4.0 Controllers: Watch Missions, Writing DNA, Maintenance Shield ---

  Future<WatchMission> createWatchMission({
    required String instruction,
    String threadId = '',
    String senderHint = '',
    String subjectHint = '',
  }) async {
    final created = await api.createMission(
      instruction: instruction,
      threadId: threadId,
      senderHint: senderHint,
      subjectHint: subjectHint,
    );
    await refreshAll(silent: true);
    return created;
  }

  Future<void> cancelWatchMission(String id) async {
    await api.cancelMission(id);
    await refreshAll(silent: true);
  }

  Future<WritingDnaProfile> learnWritingDna() async {
    isLearningDna = true;
    notifyListeners();
    try {
      final profile = await api.learnWritingDna();
      writingDna = profile;
      return profile;
    } finally {
      isLearningDna = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> toggleWritingDna(bool enabled) async {
    writingDna = await api.toggleWritingDna(enabled);
    notifyListeners();
  }

  Future<void> createOpsEvent({
    required String kind,
    required String title,
    required String entity,
    required String startsAt,
    required String endsAt,
    bool silenceAlerts = true,
    String notes = '',
  }) async {
    await api.createOpsEvent(
      kind: kind,
      title: title,
      entity: entity,
      startsAt: startsAt,
      endsAt: endsAt,
      silenceAlerts: silenceAlerts,
      notes: notes,
    );
    await refreshAll(silent: true);
  }

  Future<int> scanOpsEvents() async {
    final added = await api.scanOpsEvents();
    await refreshAll(silent: true);
    return added;
  }

  Future<void> deleteOpsEvent(String id) async {
    await api.deleteOpsEvent(id);
    await refreshAll(silent: true);
  }

  // --- v5.0 Personal Jarvis Controllers ---

  Future<JarvisMemoryItem> addMemory(String content, {String category = ''}) async {
    final created = await api.createMemory(content, category: category);
    await refreshAll(silent: true);
    return created;
  }

  Future<void> deleteMemory(String id) async {
    await api.deleteMemory(id);
    await refreshAll(silent: true);
  }

  Future<int> mineTribalKnowledge() async {
    final count = await api.mineTribalKnowledge();
    await refreshAll(silent: true);
    return count;
  }

  Future<PersonalTaskItem> addPersonalTask(String text, {String? category}) async {
    final created = await api.createPersonalTask(text, category: category);
    await refreshAll(silent: true);
    return created;
  }

  Future<void> completePersonalTask(String id, {bool done = true}) async {
    await api.completePersonalTask(id, done: done);
    await refreshAll(silent: true);
  }

  Future<void> deletePersonalTask(String id) async {
    await api.deletePersonalTask(id);
    await refreshAll(silent: true);
  }

  // --- "Hey Jarvis": always listening, on the phone ---

  Future<void> _restoreVoice({required bool wake}) async {
    if (!NativeBridge.isAndroid) return;
    phoneAbilities = await NativeBridge.abilities();
    if (wake) await toggleWakeWord(true);
    if (!_disposed) notifyListeners();
  }

  /// [remember]: keep this choice after the app or the phone restarts.
  Future<bool> toggleWakeWord(bool enabled, {bool remember = true}) async {
    if (!NativeBridge.isAndroid) {
      wakeWordEnabled = false;
      wakeWordStatus = 'Android only';
      notifyListeners();
      return false;
    }
    // Ignore taps while a start or stop is still in flight
    if (_wakeToggleBusy) return wakeWordEnabled;
    if (remember) unawaited(_rememberWake(enabled));
    if (enabled == wakeWordEnabled) return true;
    _wakeToggleBusy = true;
    _wakeWanted = enabled;
    try {
      if (!enabled) {
        wakeWordEnabled = false;
        _nextCommand = null;
        _closeFollowup();
        wakeWordStatus = 'Off';
        notifyListeners();
        await NativeBridge.stopWakeWord();
        await NativeBridge.pill('');
        return true;
      }
      if (jarvisActive) await stopJarvisMode();
      wakeWordStatus = 'Starting…';
      notifyListeners();
      final start = await NativeBridge.startWakeWord();
      wakeWordEnabled = start == WakeStart.on;
      wakeWordStatus = switch (start) {
        WakeStart.on => _kWakeIdle,
        WakeStart.needsMic => 'Allow the microphone to start',
        WakeStart.unsupported => "This phone can't recognise speech on its own",
      };
      notifyListeners();
      return wakeWordEnabled;
    } finally {
      _wakeToggleBusy = false;
    }
  }

  static const _kWakeIdle = 'Listening for “Hey Jarvis”';

  Future<void> _rememberWake(bool enabled) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(_kPrefWake, enabled);
    } catch (_) {}
  }

  void _onWakeStopped(String reason) {
    if (_disposed) return;
    wakeWordEnabled = false;
    _closeFollowup();
    if (dictating) unawaited(stopDictation());
    wakeWordStatus = reason.isEmpty ? 'Off' : reason;
    notifyListeners();
  }

  void _onAbilities(Map<String, bool> abilities) {
    if (_disposed) return;
    phoneAbilities = abilities;
    notifyListeners();
    // The microphone was just allowed: carry on with the tap that asked for it
    if (_wakeWanted && !wakeWordEnabled && abilities['mic'] == true) unawaited(toggleWakeWord(true));
  }

  Future<void> openPhoneSetting(String which) => NativeBridge.openAbilitySettings(which);

  bool get _followupOpen {
    final until = _wakeFollowupUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// For a while, the next thing said counts as a command without "Hey Jarvis".
  void _openFollowup(Duration window) {
    _wakeFollowupUntil = DateTime.now().add(window);
    _followupTimer?.cancel();
    _followupTimer = Timer(window, () {
      _wakeFollowupUntil = null;
      _showWakeIdle();
    });
  }

  void _closeFollowup() {
    _followupTimer?.cancel();
    _wakeFollowupUntil = null;
  }

  void _showWakeIdle() {
    if (_disposed || !wakeWordEnabled || jarvisActive || dictating || _followupOpen) return;
    wakeWordStatus = _kWakeIdle;
    notifyListeners();
    unawaited(NativeBridge.pill(''));
  }

  void _onPartial(String text, bool inCall) {
    if (_disposed || text.isEmpty) return;
    if (isRecordingVoice) {
      voicePartial = text;
      notifyListeners();
      return;
    }
    if (dictating) {
      _watchDictation();
      unawaited(NativeBridge.pill(text, listening: true));
      return;
    }
    if (!wakeWordEnabled || jarvisActive || _wakeProcessing) return;
    var shown = text;
    if (_followupOpen) {
      _openFollowup(wakeFollowupWindow); // still talking: don't let the window close on them
    } else {
      final call = jarvisWakePhrase.firstMatch(text);
      if (call == null) return;
      shown = call.group(1)!.trim();
    }
    wakeWordStatus = shown.isEmpty ? 'Listening' : shown;
    notifyListeners();
    unawaited(NativeBridge.pill(wakeWordStatus, listening: true));
  }

  /// The command in [heard] ('' for "Hey Jarvis" alone), or null for talk that isn't for Jarvis.
  String? _commandIn(String heard, bool inCall) {
    final named = jarvisWakePhrase.firstMatch(heard) ?? _wakeInside.firstMatch(heard);
    if (named != null) {
      final command = named.group(1)!.trim();
      // Called by name with something new: the message that was waiting is no longer the subject
      if (command.isNotEmpty && parseMessageReply(command).$1 == MessageReply.none) _messageToConfirm = null;
      return command;
    }
    // On a call the one or two words are enough: "speaker", "mute", "end the call"
    if (inCall && parseCallCommand(heard, named: false) != null) return heard;
    if (!_followupOpen) return null;
    final waiting = messageToConfirm;
    if (waiting != null && !waiting.needsText && parseMessageReply(heard).$1 == MessageReply.none) {
      return null; // somebody else talking while Jarvis waits for a yes or no
    }
    return heard;
  }

  Future<void> _onPhrase(String heard, bool inCall) async {
    if (_disposed) return;
    _inCall = inCall;
    if (dictating) {
      _typing = _typing.then((_) => _typePhrase(heard));
      return _typing;
    }
    if (!wakeWordEnabled || jarvisActive) return;
    final command = _commandIn(heard.trim(), inCall);
    if (command == null) return _showWakeIdle();
    if (_wakeProcessing) {
      if (command.isNotEmpty) _nextCommand = command; // asked while busy: do it next
      return;
    }
    await _obey(command);
  }

  Future<void> _obey(String command) async {
    _wakeProcessing = true;
    try {
      if (command.isEmpty) {
        wakeWordStatus = 'Listening';
        notifyListeners();
        _openFollowup(wakeFollowupWindow);
        unawaited(NativeBridge.pill('Listening', listening: true));
        await NativeBridge.cue();
        return;
      }
      _closeFollowup();
      wakeWordStatus = command;
      notifyListeners();
      unawaited(NativeBridge.pill(command));

      final low = voiceCommandText(command);
      if (_standDown.hasMatch(low)) {
        await NativeBridge.speakAndWait('Okay, I stopped listening.');
        await toggleWakeWord(false);
        return;
      }
      if (messageToConfirm == null && jarvisExitCommand.hasMatch(low)) return;

      final reply = await _spokenShortcut(command, emailReplies: false) ??
          await sendChatMessage(command, speakReply: false, inCall: _inCall) ??
          _kBusyAnswer;
      if (dictating) return;
      wakeWordStatus = reply;
      notifyListeners();
      await _answerAloud(reply);
      // Jarvis asked something back, so the answer shouldn't need "Hey Jarvis" again
      if (awaitingVoiceReply || reply.endsWith('?')) _openFollowup(const Duration(seconds: 20));
    } catch (e) {
      wakeWordStatus = 'That failed: $e';
      notifyListeners();
      await _answerAloud("Sorry, that didn't work.");
    } finally {
      _wakeProcessing = false;
      final next = _nextCommand;
      _nextCommand = null;
      if (next != null && wakeWordEnabled && !dictating && !_disposed) {
        unawaited(_obey(next));
      } else if (!(_pillTimer?.isActive ?? false)) {
        _showWakeIdle();
      }
    }
  }

  Future<void> _answerAloud(String reply) async {
    await NativeBridge.pill(reply, listening: awaitingVoiceReply);
    if (!_inCall && reply != 'Done.') return NativeBridge.speakAndWait(reply);
    // The other person would hear it, so on a call Jarvis answers on screen
    await NativeBridge.cue();
    _pillTimer?.cancel();
    _pillTimer = Timer(Duration(milliseconds: reply.length < 30 ? 1600 : 5000), _showWakeIdle);
  }

  // --- Dictation: speech typed into whatever app is open ---

  Future<String> startDictation({String? app}) async {
    if (dictating) return 'Already typing what you say.';
    phoneAbilities = await NativeBridge.abilities();
    if (phoneAbilities['hands'] != true) return _kNeedsHands;
    final wakeWasOn = wakeWordEnabled;
    if (!wakeWasOn && !await toggleWakeWord(true, remember: false)) return wakeWordStatus;
    if (app != null) {
      final opened = await _runPhoneAction({'type': 'new_note', 'app': app});
      if (opened['ok'] != true) {
        if (!wakeWasOn) await toggleWakeWord(false, remember: false);
        return _wordsFor(opened);
      }
    }
    _closeFollowup();
    _stopWakeAfterDictation = !wakeWasOn;
    _dictation = DictationSession();
    _heldWords = '';
    dictating = true;
    wakeWordStatus = 'Typing what you say';
    notifyListeners();
    _watchDictation();
    await NativeBridge.setDictating(true);
    unawaited(NativeBridge.pill('Start talking. Say "stop typing" to finish', listening: true));
    await NativeBridge.cue();
    return 'Typing what you say. Say "stop typing" to finish.';
  }

  /// Left on by accident, dictation would type a whole conversation: stop after two quiet minutes.
  void _watchDictation() {
    _dictationTimer?.cancel();
    _dictationTimer = Timer(const Duration(minutes: 2), () => unawaited(stopDictation()));
  }

  Future<void> stopDictation() async {
    if (!dictating) return;
    dictating = false;
    _dictationTimer?.cancel();
    final words = _dictation.wordCount;
    if (_heldWords.trim().isNotEmpty) {
      // Never lose what was said just because no text box was open
      chatTurns.add(ChatTurn(
        role: 'assistant',
        text: "I couldn't find a text box, so here is what you said:\n\n${_heldWords.trim()}",
        providerTag: 'on your phone',
        onPhone: true,
      ));
      _heldWords = '';
    }
    notifyListeners();
    await NativeBridge.setDictating(false);
    unawaited(NativeBridge.pill('Typed $words ${words == 1 ? 'word' : 'words'}'));
    _pillTimer?.cancel();
    _pillTimer = Timer(const Duration(milliseconds: 1600), () => unawaited(NativeBridge.pill('')));
    await NativeBridge.cue();
    if (_stopWakeAfterDictation) {
      await toggleWakeWord(false, remember: false);
    } else {
      wakeWordStatus = _kWakeIdle;
      notifyListeners();
    }
  }

  Future<void> _typePhrase(String phrase) async {
    if (!dictating) return;
    _watchDictation();
    final command = jarvisWakePhrase.firstMatch(phrase)?.group(1)?.trim() ?? '';
    final steps = _dictation.handle(phrase);
    // "Hey Jarvis, …" ends the typing and does what was asked
    if (command.isNotEmpty && steps.whereType<StopStep>().isEmpty) {
      await stopDictation();
      if (wakeWordEnabled) await _obey(command);
      return;
    }
    for (final step in steps) {
      switch (step) {
        case TypeStep(:final text):
          await _typeOrHold(text);
        case InsertHeldStep():
          await _typeOrHold('');
        case EraseStep(:final count):
          if (_heldWords.isEmpty) {
            await NativeBridge.eraseBack(count);
          } else {
            _heldWords = _heldWords.substring(0, (_heldWords.length - count).clamp(0, _heldWords.length));
          }
        case StopStep():
          await stopDictation();
      }
    }
  }

  Future<void> _typeOrHold(String text) async {
    final all = _heldWords + text;
    if (all.isEmpty) return;
    switch (await NativeBridge.typeText(all)) {
      case TypeResult.done:
        _heldWords = '';
      case TypeResult.noField:
        _heldWords = all;
        unawaited(NativeBridge.pill('Tap where this should go, then say "type it"', listening: true));
      case TypeResult.password:
        chatTurns.add(ChatTurn(role: 'assistant', text: "I don't type into password boxes.", onPhone: true));
        await stopDictation();
      case TypeResult.noHands:
        _heldWords = all;
        await stopDictation();
    }
  }

  /// Teaches the phone's recognizer the names in your mail, at most once an hour.
  Future<void> _loadVocabulary() async {
    final last = _vocabularyLoadedAt;
    if (!NativeBridge.isAndroid || (last != null && DateTime.now().difference(last).inMinutes < 60)) return;
    _vocabularyLoadedAt = DateTime.now();
    try {
      await NativeBridge.setVocabulary(await api.getVoiceVocabulary());
    } catch (_) {
      _vocabularyLoadedAt = null; // server not reachable yet: try again on the next refresh
    }
  }

  void setPushEnabled(bool enabled) {
    pushNotificationsEnabled = enabled;
    notifyListeners();
  }

  Future<void> sendTestPush() => notifications.sendTestPush();

  @override
  void dispose() {
    _disposed = true;
    if (wakeWordEnabled) {
      NativeBridge.stopWakeWord();
    }
    _disconnectWebSocket();
    _countdownTimer?.cancel();
    _periodicRefreshTimer?.cancel();
    _followupTimer?.cancel();
    _pillTimer?.cancel();
    _dictationTimer?.cancel();
    super.dispose();
  }
}
