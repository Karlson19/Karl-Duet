import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/models.dart';
import '../services/emailbot_api.dart';
import '../services/native_bridge.dart';
import '../services/notification_service.dart';
import 'autopilot.dart';
import 'attention.dart' as attention;
import 'attention.dart' show Attention;
import 'dictation.dart';
import 'mail_desk.dart';
import 'reply_round.dart';
import 'local_commands.dart';
import 'screen_orders.dart';

const String _kPrefUrl = 'emailbot_base_url';
const String _kPrefToken = 'emailbot_auth_token';
const String _kPrefDark = 'emailbot_dark_mode';
const String _kPrefWatchdog = 'karl_duet_watchdog_enabled';
const String _kPrefAutoSpeak = 'karl_duet_tts_auto_speak';
const String _kPrefWake = 'karl_duet_hey_jarvis';
const String _kPrefRest = 'karl_duet_rest_with_screen';
const String _kPrefScreen = 'karl_duet_screen_to_ai';
const String _kPrefOpenEar = 'karl_duet_listen_on_open';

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
  final EmailBotApi api;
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

  /// After an answer, how long you can simply carry on talking.
  @visibleForTesting
  Duration talkWindow = const Duration(seconds: 12);

  /// After you stop in the middle of a sentence, how long Jarvis waits for the rest.
  @visibleForTesting
  Duration restOfSentence = const Duration(milliseconds: 4500);

  /// After the app is opened, how long you can talk without saying the name.
  @visibleForTesting
  Duration openWindow = const Duration(seconds: 20);

  /// Whether opening the app is enough to be heard.
  bool listenOnOpen = true;

  /// The window is open only because the app was opened; nothing was said yet.
  bool _justOpened = false;

  /// The answer is being read aloud right now.
  bool _answering = false;

  static const _askedWindow = Duration(seconds: 25);
  static const _holdWindow = Duration(minutes: 3);

  /// "Hold on" was said: stay quiet until called back.
  bool _holding = false;

  /// The first half of a sentence, waiting for the second.
  String _half = '';
  Timer? _halfTimer;
  bool _jarvisAsked = false;

  /// What is being answered now, for when you add to it straight away ("… tomorrow").
  String _current = '';
  DateTime? _currentSince;
  bool _addsToCurrent = false;
  Completer<void>? _dropAnswer;

  /// Phrases in a row that were for somebody else in the room.
  int _notForMe = 0;

  /// The microphone was opened by the assistant button and closes when the conversation ends.
  bool _closeMicAfterTalk = false;

  /// Rest the microphone while the screen is off.
  bool restWithScreen = false;

  /// The note that was dictated last, so "read what I wrote" still works after typing has stopped.
  DateTime? _noteEndedAt;
  String _noteApp = '';

  bool _dictationPaused = false;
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

  AppController({EmailBotApi? api}) : api = api ?? EmailBotApi(baseUrl: _kCompileUrl, authToken: _kCompileToken) {
    NativeBridge.onPhrase = _onPhrase;
    NativeBridge.onPartial = _onPartial;
    NativeBridge.onWakeStopped = _onWakeStopped;
    NativeBridge.onAbilities = _onAbilities;
    NativeBridge.onActionResult = _onActionResult;
    NativeBridge.onCalled = _onCalled;
    NativeBridge.onVoicePack = _onVoicePack;
  }

  bool get isConfigured => api.normalizedBaseUrl.isNotEmpty && api.authToken.trim().isNotEmpty;

  /// Today's list, the mail conversations and the replies waiting for a yes.
  late final MailDesk desk = MailDesk(api);

  List<PendingActionItem> get pending => desk.drafts;
  set pending(List<PendingActionItem> drafts) => desk.drafts = drafts;

  /// What a tapped notification is about ("thread:…", "msg:…"), until the app has shown it.
  final opening = ValueNotifier<String?>(null);

  /// What the Mail tab counts: mail that waits for the user's own answer.
  int get mailBadge => desk.counts.yours;

  int get alertBadge =>
      incidents.where((i) => i.status == 'active').length + monitors.where((m) => m.lastStatus == 'down').length;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_kPrefUrl);
    final savedToken = prefs.getString(_kPrefToken);
    isDarkMode = prefs.getBool(_kPrefDark) ?? true;
    watchdogEnabled = prefs.getBool(_kPrefWatchdog) ?? false;
    ttsAutoSpeak = prefs.getBool(_kPrefAutoSpeak) ?? false;
    _screenAllowed = prefs.getBool(_kPrefScreen) ?? false;
    restWithScreen = prefs.getBool(_kPrefRest) ?? false;
    listenOnOpen = prefs.getBool(_kPrefOpenEar) ?? true;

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

    notifications.onOpen = (about) => opening.value = about;
    await notifications.init(onAction: _handleNotificationAction);
    if (watchdogEnabled) {
      await NativeBridge.setWatchdogEnabled(true);
    }

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (onScreen && pending.any((p) => p.isDelayedAck)) {
        notifyListeners();
      }
    });

    _periodicRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _checkConnection();
      // Off screen nobody looks: the server says when something happens, and the rest waits for the next look
      if (onScreen && isConfigured && !isLoading) refreshAll(silent: true);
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
    _lastEventId = null;
    final ok = await refreshAll();
    if (ok) {
      _connectWebSocket();
    }
    return ok;
  }

  /// Whether anybody can see the app. Off screen it only listens for news: asking for everything every half
  /// minute kept the mobile radio on all night.
  bool onScreen = true;

  void setOnScreen(bool value) {
    if (value == onScreen) return;
    onScreen = value;
    if (!value && _justOpened) _talkOver(); // looked and left without a word
    if (!value || !initialized) return;
    _checkConnection();
    freshen();
    unawaited(_hearOnOpen());
  }

  /// Looks again unless what is shown is only just loaded.
  void freshen() {
    final at = _loadedAt;
    if (!isConfigured || (at != null && DateTime.now().difference(at) < const Duration(seconds: 20))) return;
    refreshAll(silent: true);
  }

  /// A phone that changes masts can hold a dead connection without knowing it.
  void _checkConnection() {
    final heard = _heardAt;
    if (heard == null || _wsChannel == null || _reconnectTimer?.isActive == true) return;
    if (DateTime.now().difference(heard).inSeconds > EmailBotApi.quietSeconds + 45) _connectWebSocket();
  }

  /// When the server last said anything, and the last event it told about.
  DateTime? _heardAt;
  int? _lastEventId;
  DateTime? _loadedAt;
  DateTime? _restLoadedAt;
  Future<bool>? _refreshing;
  Future<bool>? _nextRefresh;

  /// What the first screens show. The rest follows when asked for, or every five minutes.
  Future<bool> refreshAll({bool silent = false}) {
    if (!isConfigured) return Future.value(false);
    final running = _refreshing;
    // Something may have changed since the running one asked, so one more follows it, but never a pile of them
    if (running != null) {
      return _nextRefresh ??= running.then((_) {
        _nextRefresh = null;
        return refreshAll(silent: silent);
      });
    }
    return _refreshing = _refresh(silent: silent).whenComplete(() => _refreshing = null);
  }

  /// One part that fails leaves what it showed before, and never takes the others down with it.
  Future<Object?> _part<T>(Future<T> Function() load, [void Function(T)? put]) async {
    try {
      final got = await load();
      if (!_disposed) put?.call(got);
      return null;
    } catch (e) {
      return e;
    }
  }

  Future<bool> _refresh({required bool silent}) async {
    if (!silent) {
      isLoading = true;
      notifyListeners();
    }
    final problems = await Future.wait([
      _part(api.getStatus, (v) => status = v),
      _part(desk.loadDrafts),
      _part(desk.loadToday),
      _part(() => desk.loadList('yours')),
      _part(() => api.getIncidents(hours: 24), (v) => incidents = v),
      _part(api.getMonitors, (v) => monitors = v),
    ]);
    // Without these two there is nothing to show, so then the server is out of reach
    final problem = problems[0] ?? problems[1];
    errorMessage = problem == null ? null : plainError(problem);
    if (problem == null) _loadedAt = DateTime.now();
    isLoading = false;
    if (_disposed) return false;
    if (problem == null) _syncHomeWidget();
    notifyListeners();
    final stale = _restLoadedAt == null || DateTime.now().difference(_restLoadedAt!) > const Duration(minutes: 5);
    if (problem == null && (!silent || stale)) unawaited(loadRest());
    return problem == null;
  }

  /// Everything behind the first screens: reports, rules, memory, the other mail lists.
  Future<void> loadRest() async {
    if (!isConfigured) return;
    _restLoadedAt = DateTime.now();
    unawaited(_loadVocabulary());
    await Future.wait([
      _part(() => desk.loadList('clients')),
      _part(() => desk.loadList('waiting')),
      _part(() => api.getInbox(limit: 100), (v) => inbox = v),
      _part(api.getFollowups, (v) => followups = v),
      _part(api.getBrief, (v) => brief = v),
      _part(api.getLlmHealth, (v) => llmHealth = v),
      _part(() => api.getAudit(limit: 50), (v) => audit = v),
      _part(api.getRules, (v) => rulesJson = v),
      _part(() => api.getAnalytics(days: 7), (v) => analytics = v),
      _part(api.getRunbook, (v) => runbooks = v),
      _part(() => api.getBlasts(hours: 24), (v) => blasts = v),
      _part(() => api.getWeeklyDigest(days: 7), (v) => weeklyDigest = v),
      _part(api.getEscalations, (v) => escalations = v),
      _part(() => api.getPredictions(days: 7), (v) => predictions = v),
      _part(api.getCommitments, (v) => commitments = v),
      _part(api.getMissions, (v) => missions = v),
      _part(() => api.getCorrelations(hours: 24), (v) => correlations = v),
      _part(api.getWritingDna, (v) => writingDna = v),
      _part(api.getOpsEvents, (v) => opsEvents = v),
      _part(api.getPreShiftBrief, (v) => preShiftBrief = v),
      _part(api.getMemories, (v) => memories = v),
      _part(api.getTribalOwners, (v) => tribalOwners = v),
      _part(api.getSlaRadar, (v) => slaRadar = v),
      _part(() => api.getPersonalTasks(status: 'open'), (v) => personalTasks = v),
    ]);
    if (_disposed) return;
    _syncHomeWidget();
    notifyListeners();
  }

  void _connectWebSocket() {
    if (!isConfigured || _disposed) return;
    _disconnectWebSocket();
    try {
      _heardAt = DateTime.now();
      _wsChannel = api.connectWebSocket(since: _lastEventId);
      _wsChannel!.ready.catchError((_) {});
      _wsSub = _wsChannel!.stream.listen(
        (raw) {
          if (_disposed) return;
          try {
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            final type = (msg['type'] ?? '').toString();
            _heardAt = DateTime.now();
            final id = (msg['id'] as num?)?.toInt();
            if (type == 'connected') {
              _lastEventId ??= id;
              wsConnected = true;
              _reconnectSeconds = 2;
              notifyListeners();
              return;
            }
            if (type == 'ping') return;
            if (id != null) _lastEventId = id;

            // Heard late: an answer that "goes out soon" has long gone out
            if (msg['missed'] == true && type == 'vip_ack_queued') return _refreshSoon();

            final data = (msg['data'] as Map?) ?? const {};
            _onServerEvent(type, data);
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  static const _mailEvents = {
    'conversation_changed',
    'draft_ready',
    'client_waiting',
    'today_changed',
    'action_updated',
    'task_updated',
    'email_processed',
    'vip_ack_queued',
    'incident_resolved',
    'monitor_recovered',
    'monitor_down',
    'followup_nudged',
    'followup_resolved',
  };

  void _onServerEvent(String type, Map data) {
    String s(String k) => (data[k] ?? '').toString();
    final push = pushNotificationsEnabled;
    if (type == 'vip_ack_queued') {
      final to = s('recipient').isEmpty ? 'a VIP' : s('recipient');
      liveEventBanner = 'A short answer to $to goes out soon unless you stop it.';
      if (push) {
        notifications.showVipAlarm(
          actionId: s('action_id'),
          threadId: s('thread_id'),
          title: 'Answering $to soon',
          body: '${s('subject')}\n${s('draft_body')}'.trim(),
        );
      }
    } else if (type == 'email_processed') {
      final kind = s('category').isEmpty ? 'mail' : s('category');
      final signal = s('signal_class').isEmpty ? (kind == 'noc_watch' ? 'noc_watch' : 'noc_act_now') : s('signal_class');
      final loud = kind == 'noc_act_now' || kind == 'vip';
      if (loud || (kind == 'noc_watch' && data['notified'] == true)) {
        liveEventBanner = s('subject');
        if (push) {
          notifications.showSignalAlert(
            signalClass: kind == 'vip' ? 'vip_boss' : (loud ? signal : 'noc_watch'),
            title: s('subject'),
            body: s('summary').isEmpty ? 'From ${s('sender')}' : s('summary'),
            messageId: s('message_id'),
          );
        }
      }
    } else if (type == 'client_waiting') {
      final who = s('name').isEmpty ? 'A client' : s('name');
      liveEventBanner = '$who has waited ${s('waited')} and nobody has answered.';
      if (push) {
        notifications.showStandardAlert(title: '$who is still waiting', body: '${s('subject')}. Nobody has answered for ${s('waited')}.', payload: 'thread:${s('thread_id')}');
      }
    } else if (type == 'draft_ready') {
      if (push && !desk.writing.contains(s('thread_id'))) {
        notifications.showStandardAlert(
          title: 'A reply is ready for you',
          body: [s('subject'), s('recipient')].where((t) => t.isNotEmpty).join('\nTo '),
          payload: 'thread:${s('thread_id')}',
        );
      }
    } else if (type == 'followup_nudged') {
      final subject = s('subject').replaceFirst(RegExp(r'^[^\w"]+'), '');
      final reminder = s('subject').startsWith('⏰') || s('recipient').startsWith('Jarvis');
      liveEventBanner = reminder ? subject : 'You promised an answer: $subject';
      if (push) {
        notifications.showUrgentAlert(
          title: reminder ? 'Reminder' : '${s('recipient').isEmpty ? 'Somebody' : s('recipient')} waits for your answer',
          body: subject,
          subText: reminder ? 'Reminder' : 'Promise',
          payload: s('thread_id').isEmpty ? 'today' : 'thread:${s('thread_id')}',
        );
      }
    }
    notifyListeners();
    if (!_mailEvents.contains(type)) _restLoadedAt = null; // something behind the first screens changed
    _refreshSoon();
  }

  Timer? _eventTimer;

  /// Alerts come in bursts; one look after the burst is enough.
  void _refreshSoon() {
    // Off screen the only thing that shows it is the home screen widget, and that can be ten minutes behind
    final at = _loadedAt;
    if (!onScreen && at != null && DateTime.now().difference(at) < const Duration(minutes: 10)) return;
    _eventTimer?.cancel();
    _eventTimer = Timer(const Duration(milliseconds: 700), () => refreshAll(silent: true));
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
      _reconnectSeconds = (_reconnectSeconds * 2).clamp(2, onScreen ? 20 : 60);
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
  ///
  /// [overheard]: said without Jarvis's name while a conversation was open. The answer is '' when it turns
  /// out to have been for somebody else.
  Future<String?> sendChatMessage(String text, {bool? speakReply, bool inCall = false, bool overheard = false}) async {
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

    final inApp = await _orderForApp(trimmed, overheard: overheard);
    if (inApp != null) {
      if (speak && !dictating && inApp.isNotEmpty) NativeBridge.speak(inApp);
      return inApp;
    }

    final historyPayload = chatTurns.where((t) => !t.onPhone).map((t) => t.toHistoryJson()).toList();
    final asked = ChatTurn(role: 'user', text: trimmed);
    chatTurns.add(asked);
    isChatThinking = true;
    notifyListeners();
    final drop = _dropAnswer = Completer<void>();

    try {
      final canOperate = await _handsOn();
      final onScreen = canOperate ? await NativeBridge.frontApp() : '';
      final resp = await Future.any<Map<String, dynamic>?>([
        api.chatWithAgent(trimmed, history: historyPayload, onScreen: onScreen, canOperate: canOperate, overheard: overheard),
        drop.future.then((_) => null),
      ]);
      if (resp == null || (overheard && resp['for_me'] == false)) {
        chatTurns.remove(asked);
        return '';
      }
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
        if (deviceAction?['type'] == 'do_on_phone') {
          // The job is what you said, word for word, never wording that came back from the server
          final said = chatTurns.where((t) => t.role == 'user').map((t) => t.text).toList()..removeLast();
          deviceAction = {
            'type': 'do_on_phone',
            'goal': trimmed,
            'earlier': said.skip(said.length > 3 ? said.length - 3 : 0).toList(),
          };
        }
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
      _dropAnswer = null;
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
    final job = _jobAwaitingOk;
    if (job != null) {
      _jobAwaitingOk = null;
      if (Autopilot.isYes(text)) return () => _allowScreenAndWork(job);
      if (Autopilot.isNo(text)) return () async => "Okay, I won't work inside apps.";
    }
    final command = parseLocalCommand(text, inCall: inCall);
    final order = command != null && command is! MailReplies;
    final answer = replyRound.answer(text, order: order);
    if (answer != null) return answer;
    if (order) replyRound.stop(); // a new subject: a later "send it" must not mean the mail
    return switch (command) {
      null => null,
      MailReplies(:final write) => write ? replyRound.writeAll : replyRound.begin,
      PhoneCommand(:final action) when action['contact'] == '' && action['phone'] == '' => () async {
          _askWho((action['type'] ?? '').toString());
          return 'Who should I message?';
        },
      PhoneCommand(:final action) when action['type'] == 'press' => () => _pressNamed(action),
      PhoneCommand(:final action) => () async => _wordsFor(await _runPhoneAction(action)),
      StartDictation(:final app) => () => startDictation(app: app),
      TypeWords(:final words) => () => _typeWords(words),
    };
  }

  Future<String> _typeWords(String words) async {
    switch (await NativeBridge.typeText(words)) {
      case TypeResult.done:
        return 'Typed.';
      case TypeResult.password:
        return "I don't type into password boxes.";
      case TypeResult.noHands:
        return _kNeedsHands;
      case TypeResult.noField:
        // No cursor yet: the message box on the screen is where it goes
        if ((await NativeBridge.frontApp()).isEmpty) return 'Tap where you want it first, then ask me again.';
        final done = await _work('Type "$words" in the box on this screen', const [], order: Write(words, send: false));
        return done['message'] as String;
    }
  }

  /// "Press new chat": the button by that name, or whatever the AI sees that it means.
  Future<String> _pressNamed(Map<String, dynamic> action) async {
    final result = await _runPhoneAction(action);
    if (result['ok'] == true || !await _handsOn() || (await NativeBridge.frontApp()).isEmpty) return _wordsFor(result);
    final done = await _work('Press ${action['label']}', const []);
    return done['not_here'] == true ? _wordsFor(result) : done['message'] as String;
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

  /// Going through the written replies out loud.
  late final ReplyRound replyRound = ReplyRound(desk);

  /// Jarvis asked something ("Send it?", "Which Ama?") and the next thing said answers it.
  bool get awaitingVoiceReply =>
      messageToConfirm != null ||
      _messageKindToAddress != null ||
      _jobAwaitingOk != null ||
      replyRound.open ||
      _pendingDeviceSuggestions.isNotEmpty;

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

  // --- Working inside other apps ---

  /// Whether Jarvis can work other apps. Android may switch his hands on after the app has started, so an
  /// old "no" is asked again.
  Future<bool> _handsOn() async {
    if (phoneAbilities['hands'] != true) phoneAbilities = await NativeBridge.abilities();
    return phoneAbilities['hands'] == true;
  }

  /// Opens an app, or does something in the one that is open. Null when [said] is for the assistant.
  /// '' means it was most likely said to somebody else.
  Future<String?> _orderForApp(String said, {required bool overheard}) async {
    if (!await _handsOn()) return null;
    if (_worker != null) return 'I am still busy with the last one. Say stop to end it.';
    final installed = _installedApps ??= await NativeBridge.installedApps();
    final both = openAndDo(said, installed);
    final app = both == null ? await NativeBridge.frontApp() : '';
    final goal = both?.then ?? said;

    final asked = ChatTurn(role: 'user', text: said, onPhone: true);
    Future<String> tell(Future<Map<String, dynamic>> Function() work) async {
      chatTurns.add(asked);
      phoneBusy = true;
      notifyListeners();
      try {
        final result = await work();
        final reply = (result['message'] ?? '').toString();
        if (result['not_here'] == true || (overheard && result['ok'] != true && messageToConfirm == null && _jobAwaitingOk == null)) {
          chatTurns.remove(asked);
          return '';
        }
        addPhoneReply(reply);
        return reply;
      } finally {
        phoneBusy = false;
        notifyListeners();
      }
    }

    Future<Map<String, dynamic>> open(String name) => NativeBridge.executeDeviceAction({'type': 'open_app', 'app': name});

    if (both != null) {
      return tell(() async {
        final opened = await open(both.app);
        if (opened['ok'] != true) return opened;
        for (var i = 0; i < 25 && plain(await NativeBridge.frontApp()) != plain(both.app); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        await NativeBridge.actOnScreen(const {'do': 'wait'}); // its first screen is still drawing
        final done = await _work(goal, const [], order: quickOrder(goal, app: both.app), sure: !overheard);
        return done['not_here'] == true ? {'ok': true, 'message': 'I opened ${both.app}.'} : done;
      });
    }

    final order = app.isEmpty ? null : quickOrder(goal, app: app);
    final name = appToOpen(said, installed, common: app.isEmpty);
    if (name != null) return tell(() => open(name));
    if (app.isEmpty || !(isForOpenApp(goal, app: app) || (order != null && order is! Press && order is! Find))) return null;
    final earlier = chatTurns.where((t) => t.role == 'user').map((t) => t.text).toList();
    final reply = await tell(() =>
        _work(goal, earlier.skip(earlier.length > 3 ? earlier.length - 3 : 0).toList(), order: order, sure: !overheard));
    return reply.isEmpty && !overheard ? null : reply;
  }

  Autopilot? _worker;
  bool _screenAllowed = false;
  List<String>? _installedApps;

  /// A job that waits for the one-time "may I send what's on the screen to the AI?".
  ({String goal, List<String> earlier})? _jobAwaitingOk;

  /// What Jarvis is doing in another app right now, or null.
  String? workingOn;

  void stopWorking() => _worker?.stop();

  /// Jobs that need the app worked step by step, not just opened.
  String? _jobIn(Map<String, dynamic> action) {
    String words(String key) => (action[key] ?? '').toString().replaceAll('_', ' ').trim();
    final app = words('app') == 'auto' ? '' : words('app');
    final using = app.isEmpty ? '' : ' with $app';
    return switch (action['type']) {
      'do_on_phone' => words('goal'),
      'book_ride' when words('destination').isNotEmpty => 'Get me a ride to ${words('destination')}$using',
      'order_food' when words('query').isNotEmpty => 'Order ${words('query')} for delivery$using',
      _ => null,
    };
  }

  /// Whether the words on the screen may go to the server and its AI while Jarvis works inside an app.
  bool get screenAllowed => _screenAllowed;

  Future<void> setScreenAllowed(bool on) async {
    _screenAllowed = on;
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setBool(_kPrefScreen, on);
    } catch (_) {}
  }

  Future<String> _allowScreenAndWork(({String goal, List<String> earlier}) job) async {
    await setScreenAllowed(true);
    return (await _work(job.goal, job.earlier))['message'] as String;
  }

  /// Carries out [goal] on the screen: [order] at once when the words on the screen are enough, else with the AI.
  Future<Map<String, dynamic>> _work(String goal, List<String> earlier, {ScreenOrder? order, bool sure = true}) async {
    Map<String, dynamic> say(bool ok, String message) => {'ok': ok, 'message': message, 'override_answer': true};
    if (_worker != null) return say(false, 'I am still busy with the last one. Say stop to end it.');
    final listenToo = !wakeWordEnabled && !jarvisActive; // so "stop" is heard while another app is open
    if (listenToo) await toggleWakeWord(true, remember: false);
    final worker = _worker = Autopilot(
      read: NativeBridge.readScreen,
      act: NativeBridge.actOnScreen,
      next: (goal, app, screen, history, userSaid) async => api.nextPhoneStep(
        goal: goal,
        app: app,
        screen: screen,
        history: history,
        userSaid: userSaid,
        installed: _installedApps ??= await NativeBridge.installedApps(),
      ),
      ask: _askAloud,
      openApp: (app) async => (await NativeBridge.executeDeviceAction({'type': 'open_app', 'app': app}))['ok'] == true,
      show: _showWork,
    );
    _showWork('Working on it');
    try {
      final quick = order == null ? null : await worker.quick(order, sure: sure);
      if (quick != null) return say(quick.ok, quick.message);
      if (!_screenAllowed) {
        _jobAwaitingOk = (goal: goal, earlier: earlier);
        return say(
            false,
            'For that I send the words on your screen to your AI while I work, never from bank or password screens. '
            'Is that okay?');
      }
      final done = await worker.run(earlier.isEmpty
          ? goal
          : '$goal\n(Said just before, for context: ${earlier.map((e) => '"$e"').join(', ')})');
      return {...say(done.ok, done.message), if (done.notHere) 'not_here': true};
    } finally {
      _worker = null;
      workingOn = null;
      notifyListeners();
      unawaited(NativeBridge.pill(''));
      if (listenToo) await toggleWakeWord(false, remember: false);
    }
  }

  void _showWork(String doing) {
    if (_worker == null) return;
    workingOn = doing;
    notifyListeners();
    unawaited(NativeBridge.pill(doing));
  }

  /// Asks out loud and waits for the answer. Two quiet turns count as no answer.
  Future<String?> _askAloud(String question) async {
    workingOn = question;
    notifyListeners();
    await NativeBridge.pill(question, listening: true);
    if (_inCall) {
      await NativeBridge.cue();
    } else {
      await NativeBridge.speakAndWait(question);
    }
    for (var tries = 0; tries < 2 && !_disposed; tries++) {
      unawaited(NativeBridge.pill(question, listening: true));
      final turn = await NativeBridge.listen();
      if (turn == null) return null;
      final said = (await turn.heard).text.replaceFirst(RegExp(r'^(?:hey )?jarvis[\s,.!]*', caseSensitive: false), '').trim();
      if (said.isNotEmpty) return said;
    }
    return null;
  }

  /// Something heard while Jarvis is busy in another app.
  void _heardWhileWorking(String heard) {
    final named = jarvisWakePhrase.firstMatch(heard);
    final words = (named?.group(1) ?? heard).trim();
    if (_stopWork.hasMatch(words)) {
      _worker?.stop();
      _showWork('Stopping');
    } else if (named != null && words.isNotEmpty) {
      _worker?.tell(words);
      _showWork(words);
    }
  }

  static final _stopWork = RegExp(
      r"^(?:(?:no|okay|please|just)[\s,]+)*(?:stop|stop (?:it|that|there|now|working)|cancel(?: (?:it|that))?|leave it|never ?mind|that'?s enough)(?:[\s,]+(?:jarvis|please|now|stop))*[.!]*$",
      caseSensitive: false);

  Future<Map<String, dynamic>> _runPhoneAction(Map<String, dynamic> action) async {
    final job = _jobIn(action);
    if (job != null && job.isNotEmpty && await _handsOn()) {
      final earlier = ((action['earlier'] as List?) ?? const []).map((e) => e.toString()).toList();
      return _work(job, earlier);
    }
    if (action['type'] == 'do_on_phone') return {'ok': false, 'message': _kNeedsHands, 'override_answer': true};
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
    replyRound.stop();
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
    payload = payload.split('|').first;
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
      var half = '';
      var asked = false;
      DateTime? holdUntil;
      while (jarvisActive && !_disposed) {
        jarvisPhase = 'listening';
        voicePartial = '';
        final holding = holdUntil != null && DateTime.now().isBefore(holdUntil);
        jarvisSubtitle = holding ? 'Take your time' : (half.isEmpty ? 'Listening…' : '$half…');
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

        var spoken = await _wordsOf(heard);
        if (!jarvisActive) break;

        if (spoken.isEmpty) {
          if (half.isEmpty) {
            jarvisHeard = '';
            if (holding) continue;
            // Quiet once after a question is thinking; quiet twice is somebody who has left
            if (++emptyTurns >= 2) break;
            continue;
          }
          spoken = half; // the rest never came
          half = '';
        } else {
          spoken = attention.join(half, spoken);
          half = '';
          switch (attention.judge(spoken, named: true, asked: asked || awaitingVoiceReply, holding: holding)) {
            case Attention.holdOn:
              holdUntil = DateTime.now().add(_holdWindow);
              continue;
            case Attention.resume || Attention.nothing:
              holdUntil = null;
              continue;
            case Attention.unfinished:
              half = spoken;
              continue;
            case Attention.goodbye:
              jarvisHeard = spoken;
              jarvisActive = false;
              continue;
            case Attention.command || Attention.unsure:
              break;
          }
        }
        holdUntil = null;
        emptyTurns = 0;
        final low = voiceCommandText(spoken);
        jarvisSubtitle = 'Heard: "$spoken"';
        jarvisHeard = spoken;
        jarvisReply = '';
        notifyListeners();

        if (messageToConfirm == null && jarvisExitCommand.hasMatch(low)) break;

        final replyToSpeak = await _noteOrder(spoken) ??
            await _spokenShortcut(spoken, emailReplies: true) ??
            await sendChatMessage(spoken, speakReply: false) ??
            _kBusyAnswer;

        if (dictating) break; // what comes next is typing, not a question
        if (!jarvisActive) break;
        jarvisPhase = 'speaking';
        jarvisSubtitle = replyToSpeak;
        notifyListeners();
        await _jarvisSay(replyToSpeak);
        asked = replyToSpeak.trimRight().endsWith('?');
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
      _closeMicAfterTalk ? _talkOver() : _showWakeIdle();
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
    if (restWithScreen) await NativeBridge.setRestWithScreen(true);
    if (wake) await toggleWakeWord(true);
    if (onScreen) await _hearOnOpen();
    await loadVoiceState();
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
    if (remember) {
      unawaited(_rememberWake(enabled));
      if (enabled) _closeMicAfterTalk = false;
    }
    if (enabled == wakeWordEnabled) return true;
    _wakeToggleBusy = true;
    _wakeWanted = enabled;
    try {
      if (!enabled) {
        wakeWordEnabled = false;
        _nextCommand = null;
        _closeMicAfterTalk = false;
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

  // --- A conversation: after the first "Hey Jarvis" you just talk ---

  /// "Hey Jarvis" is on, not just the microphone for the talk that is going on.
  bool get wakeWordStays => wakeWordEnabled && !_closeMicAfterTalk;

  /// What the orb shows on every page: is he listening to you, working on it, or speaking?
  String get talkPhase {
    if (!wakeWordEnabled || jarvisActive) return 'idle';
    if (_answering) return 'speaking';
    if (_followupOpen) return 'listening';
    return _wakeProcessing ? 'thinking' : 'idle';
  }

  bool get _followupOpen {
    final until = _wakeFollowupUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// For a while, the next thing said counts as a command without "Hey Jarvis".
  void _openFollowup(Duration window) {
    _wakeFollowupUntil = DateTime.now().add(window);
    _followupTimer?.cancel();
    _followupTimer = Timer(window, _talkOver);
  }

  /// Opening the app is like turning to somebody: for a moment you can just talk. It never asks for the
  /// microphone by itself, and says nothing when it was not needed.
  Future<void> _hearOnOpen() async {
    bool free() =>
        listenOnOpen && onScreen && !_disposed && !jarvisActive && !dictating && !_wakeProcessing && !_inCall && //
        _worker == null && !_followupOpen && !_wakeToggleBusy;
    if (!free() || await NativeBridge.musicPlaying()) return;
    if (!wakeWordEnabled) {
      if (phoneAbilities['mic'] != true || !free() || !await toggleWakeWord(true, remember: false)) return;
      _closeMicAfterTalk = true;
    }
    if (!free()) return;
    _openFollowup(openWindow);
    _justOpened = true;
    wakeWordStatus = 'Listening';
    notifyListeners();
    unawaited(NativeBridge.warmVoice());
    unawaited(NativeBridge.pill('Listening', listening: true));
  }

  Future<void> setListenOnOpen(bool on) async {
    listenOnOpen = on;
    if (!on && _justOpened) _talkOver();
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setBool(_kPrefOpenEar, on);
    } catch (_) {}
  }

  void _closeFollowup() {
    _justOpened = false;
    _playingIn = '';
    _followupTimer?.cancel();
    _wakeFollowupUntil = null;
    _holding = false;
    _jarvisAsked = false;
  }

  /// Nobody said anything more, or the goodbye was said.
  void _talkOver() {
    _closeFollowup();
    _forgetHalf();
    _notForMe = 0;
    _showWakeIdle();
    if (_closeMicAfterTalk && !_wakeProcessing && !dictating && _worker == null && !_disposed) {
      unawaited(toggleWakeWord(false, remember: false));
    }
  }

  void _forgetHalf() {
    _halfTimer?.cancel();
    _half = '';
  }

  /// The app in front while something plays: a video there, or a song. Then only orders about that app count,
  /// because the words of a song are nobody's command.
  String _playingIn = '';

  bool _fitsWhilePlaying(String said) =>
      _playingIn.isEmpty ||
      said.trim().split(RegExp(r'\s+')).length <= 8 &&
          (isForOpenApp(said, app: _playingIn) || quickOrder(said, app: _playingIn) != null);

  /// Jarvis has answered; you can simply go on. Not on a call, where somebody else is talking too, and not
  /// over music, unless it comes with the app you are in.
  Future<void> _keepTalking({required bool asked}) async {
    if (!wakeWordEnabled || dictating || _worker != null || _disposed) return;
    _playingIn = '';
    if (!asked) {
      if (_inCall) return _talkOver();
      if (await NativeBridge.musicPlaying()) {
        final app = onScreen ? '' : await NativeBridge.frontApp();
        if (app.isEmpty) return _talkOver();
        _playingIn = app;
      }
    }
    _pillTimer?.cancel();
    // With the app in front of you there is no hurry
    _openFollowup(asked ? _askedWindow : (onScreen ? talkWindow * 2 : talkWindow));
    _jarvisAsked = asked;
    wakeWordStatus = 'Listening';
    notifyListeners();
    unawaited(NativeBridge.pill('Listening', listening: true));
  }

  void _holdOn() {
    _forgetHalf();
    final asked = _jarvisAsked;
    _openFollowup(_holdWindow);
    _holding = true;
    _jarvisAsked = asked;
    wakeWordStatus = 'Take your time';
    notifyListeners();
    unawaited(NativeBridge.pill('Take your time', listening: true));
  }

  /// "Remind me to …": wait for the rest, but not for ever.
  void _waitForRest(String half, {required bool overheard}) {
    _half = half;
    _openFollowup(restOfSentence + const Duration(seconds: 2));
    wakeWordStatus = '$half…';
    notifyListeners();
    unawaited(NativeBridge.pill(wakeWordStatus, listening: true));
    _halfTimer?.cancel();
    _halfTimer = Timer(restOfSentence, () {
      final said = _half;
      _forgetHalf();
      if (said.isNotEmpty && !_wakeProcessing && wakeWordEnabled && !_disposed) unawaited(_obey(said, overheard: overheard));
    });
  }

  /// The assistant button was pressed, or "open Jarvis" was said to another assistant.
  Future<void> _onCalled(bool inApp) async {
    if (_disposed) return;
    if (_worker != null) return stopWorking();
    if (dictating) return stopDictation();
    if (inApp) {
      if (!jarvisActive) await startJarvisSession(briefing: false);
      return;
    }
    if (jarvisActive) await stopJarvisMode();
    if (!wakeWordEnabled) {
      if (!await toggleWakeWord(true, remember: false)) {
        unawaited(NativeBridge.pill(wakeWordStatus));
        return;
      }
      _closeMicAfterTalk = true;
    }
    _forgetHalf();
    _closeFollowup();
    await _obey('');
  }

  // --- The natural voice ---

  /// Whether the natural voice is on this phone.
  bool naturalVoice = false;

  /// Which of its ten voices speaks.
  int voiceSpeaker = 0;

  /// Download progress, or null when nothing is being fetched.
  int? voicePercent;
  String? voiceProblem;

  void _onVoicePack(Map<String, dynamic> state) {
    if (_disposed || state.isEmpty) return;
    naturalVoice = state['natural'] == true;
    voiceSpeaker = (state['speaker'] as num?)?.toInt() ?? 0;
    final percent = (state['percent'] as num?)?.toInt() ?? -1;
    voicePercent = percent < 0 ? null : percent;
    voiceProblem = state['problem'] as String?;
    notifyListeners();
  }

  Future<void> loadVoiceState() async => _onVoicePack(await NativeBridge.voiceState());

  Future<void> fetchNaturalVoice() async {
    if (voicePercent != null) return;
    voicePercent = 0;
    voiceProblem = null;
    notifyListeners();
    await NativeBridge.fetchVoice();
  }

  /// Switches to voice [speaker] and lets you hear it.
  Future<void> pickVoice(int speaker) async {
    _onVoicePack(await NativeBridge.pickVoice(speaker));
    unawaited(NativeBridge.speakAndWait("Hi, I'm Jarvis. You have two meetings today, and Ama is waiting for a reply."));
  }

  /// Rest the microphone (and its green dot) whenever the screen is off.
  Future<void> setRestWithScreen(bool on) async {
    restWithScreen = on;
    notifyListeners();
    await NativeBridge.setRestWithScreen(on);
    try {
      await (await SharedPreferences.getInstance()).setBool(_kPrefRest, on);
    } catch (_) {}
  }

  void _showWakeIdle() {
    if (_disposed || !wakeWordEnabled || jarvisActive || dictating || _followupOpen || _worker != null) return;
    wakeWordStatus = _kWakeIdle;
    notifyListeners();
    unawaited(NativeBridge.pill(''));
  }

  void _onPartial(String text, bool inCall) {
    if (_disposed || text.isEmpty || _worker != null) return;
    if (isRecordingVoice) {
      voicePartial = text;
      notifyListeners();
      return;
    }
    if (dictating) {
      _watchDictation();
      if (!_dictationPaused) unawaited(NativeBridge.pill(text, listening: true));
      return;
    }
    if (!wakeWordEnabled || jarvisActive) return;
    if (_wakeProcessing) {
      // Still talking right after asking: it belongs to the question
      final since = _currentSince;
      if (since != null && DateTime.now().difference(since) < const Duration(milliseconds: 1800)) _addsToCurrent = true;
      return;
    }
    if (_holding) return; // it is somebody else's turn; don't show their words
    var shown = text;
    if (_followupOpen) {
      if (_playingIn.isNotEmpty && !jarvisWakePhrase.hasMatch(text)) return; // a video that talks must not keep it open
      final asked = _jarvisAsked;
      _openFollowup(talkWindow); // still talking: don't let the window close on them
      _jarvisAsked = asked;
      if (_half.isNotEmpty) {
        _halfTimer?.cancel();
        shown = attention.join(_half, text);
      }
    } else {
      final call = jarvisWakePhrase.firstMatch(text);
      if (call == null) return;
      NativeBridge.warmVoice();
      shown = call.group(1)!.trim();
    }
    wakeWordStatus = shown.isEmpty ? 'Listening' : shown;
    notifyListeners();
    unawaited(NativeBridge.pill(wakeWordStatus, listening: true));
  }

  /// The command in [heard] ('' for "Hey Jarvis" alone), or null for talk that isn't for Jarvis.
  ({String text, bool named})? _commandIn(String heard, bool inCall) {
    final named = jarvisWakePhrase.firstMatch(heard) ?? _wakeInside.firstMatch(heard);
    if (named != null) {
      final command = named.group(1)!.trim();
      // Called by name with something new: the message that was waiting is no longer the subject
      if (command.isNotEmpty && parseMessageReply(command).$1 == MessageReply.none) _messageToConfirm = null;
      return (text: command, named: true);
    }
    // On a call the one or two words are enough: "speaker", "mute", "end the call"
    if (inCall && parseCallCommand(heard, named: false) != null) return (text: heard, named: true);
    if (!_followupOpen) return null;
    final waiting = messageToConfirm;
    if (waiting != null && !waiting.needsText && parseMessageReply(heard).$1 == MessageReply.none) {
      return null; // somebody else talking while Jarvis waits for a yes or no
    }
    return (text: heard, named: false);
  }

  Future<void> _onPhrase(String heard, bool inCall) async {
    if (_disposed) return;
    _inCall = inCall;
    if (_worker != null) return _heardWhileWorking(heard);
    if (dictating) {
      _typing = _typing.then((_) => _typePhrase(heard));
      return _typing;
    }
    if (!wakeWordEnabled || jarvisActive) return;
    final command = _commandIn(heard.trim(), inCall);
    if (_wakeProcessing) return _heardWhileAnswering(command, heard.trim());
    if (command == null) return _showWakeIdle();
    if (command.text.isEmpty) return _obey('');

    // Called by name again: whatever was left hanging is dropped
    final half = command.named ? '' : _half;
    _forgetHalf();
    final said = half.isEmpty ? command.text : attention.join(half, command.text);
    final named = command.named || half.isNotEmpty;
    if (!named && !_fitsWhilePlaying(said)) return;
    if (!named && messageToConfirm?.needsText == true) {
      return attention.soundsUnfinished(said) ? _waitForRest(said, overheard: false) : _obey(said); // the words of a message
    }
    switch (attention.judge(said, named: named, asked: _jarvisAsked || awaitingVoiceReply, holding: _holding)) {
      case Attention.holdOn:
        _holdOn();
      case Attention.resume:
        await _keepTalking(asked: _jarvisAsked);
        await NativeBridge.cue();
      case Attention.goodbye:
        _talkOver();
      case Attention.nothing:
        if (!_holding) unawaited(NativeBridge.pill('Listening', listening: true));
      case Attention.unfinished:
        _waitForRest(said, overheard: !named);
      case Attention.command:
        await _obey(said);
      case Attention.unsure:
        await _obey(said, overheard: true);
    }
  }

  /// Something was said while the last question is still being answered.
  void _heardWhileAnswering(({String text, bool named})? command, String heard) {
    // "Yes" before he has finished asking is still the answer. A message is only sent once it was read back
    if (_jobAwaitingOk != null && Autopilot.isYes(heard) || awaitingVoiceReply && Autopilot.isNo(heard)) {
      _nextCommand = heard;
      unawaited(NativeBridge.stopSpeaking());
      return;
    }
    // Called by name, told to stop, or given a clear order while he is reading the answer aloud: he stops
    // talking and listens. The microphone hears him too, so his own words don't count
    final order = attention.judge(heard) == Attention.command && !attention.isEcho(heard, wakeWordStatus);
    if (_answering && (command?.named == true || _stopWork.hasMatch(heard) || order)) {
      final next = command?.named == true ? command!.text : heard;
      if (next.isNotEmpty && !_stopWork.hasMatch(next)) _nextCommand = next;
      unawaited(NativeBridge.stopSpeaking());
      return;
    }
    final adds = _addsToCurrent && command?.named != true;
    _addsToCurrent = false;
    final dropping = _dropAnswer;
    if (adds && dropping != null && !dropping.isCompleted) {
      switch (attention.judge(heard)) {
        case Attention.nothing:
          return;
        case Attention.goodbye: // "never mind"
          _nextCommand = null;
        case Attention.holdOn:
          _nextCommand = null;
          _holding = true;
        default:
          _nextCommand = attention.join(_current, heard);
      }
      dropping.complete();
    } else if (command != null && command.text.isNotEmpty) {
      _nextCommand = command.text; // asked while busy: do it next
    }
  }

  Future<void> _obey(String command, {bool overheard = false}) async {
    freshen(); // off screen the lists may be minutes old
    _wakeProcessing = true;
    try {
      if (command.isEmpty) {
        wakeWordStatus = 'Listening';
        notifyListeners();
        _openFollowup(wakeFollowupWindow);
        unawaited(NativeBridge.warmVoice());
        unawaited(NativeBridge.pill('Listening', listening: true));
        await NativeBridge.cue();
        return;
      }
      final left = _wakeFollowupUntil?.difference(DateTime.now());
      _closeFollowup();
      _addsToCurrent = false;
      _current = command;
      _currentSince = DateTime.now();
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

      final reply = await _noteOrder(command) ??
          await _spokenShortcut(command, emailReplies: false) ??
          await sendChatMessage(command, speakReply: false, inCall: _inCall, overheard: overheard) ??
          _kBusyAnswer;
      if (dictating) return;
      if (reply.isEmpty) {
        // For somebody else in the room. After the second time, leave them to it.
        if (_nextCommand != null || _holding) return;
        if (++_notForMe < 2 && left != null && left > Duration.zero) {
          _openFollowup(left);
          unawaited(NativeBridge.pill('Listening', listening: true));
        }
        return;
      }
      _notForMe = 0;
      _answering = true;
      wakeWordStatus = reply;
      notifyListeners();
      final asks = awaitingVoiceReply || reply.trimRight().endsWith('?');
      await _answerAloud(reply);
      _answering = false;
      if (_nextCommand == null) await _keepTalking(asked: asks);
    } catch (e) {
      wakeWordStatus = 'That failed: $e';
      notifyListeners();
      await _answerAloud("Sorry, that didn't work.");
    } finally {
      _answering = false;
      _wakeProcessing = false;
      _currentSince = null;
      if (!_disposed) notifyListeners();
      final next = _nextCommand;
      _nextCommand = null;
      if (next != null && wakeWordEnabled && !dictating && !_disposed) {
        unawaited(_obey(next));
      } else if (_holding) {
        _holdOn();
      } else if (!_followupOpen && !dictating) {
        if (_closeMicAfterTalk && !(_pillTimer?.isActive ?? false)) {
          _talkOver();
        } else if (!(_pillTimer?.isActive ?? false)) {
          _showWakeIdle();
        }
      }
    }
  }

  /// "Read what I wrote", "give it a title", "close it" for the note dictated last or the one that is open.
  /// Null when [command] is about something else.
  Future<String?> _noteOrder(String command) async {
    final order = DictationSession.orderIn(command);
    if (order == null || messageToConfirm != null) return null;
    final ended = _noteEndedAt;
    final recent = ended != null && DateTime.now().difference(ended) < const Duration(minutes: 20);
    final front = await NativeBridge.frontApp();
    final onNote = front.isNotEmpty && (front == _noteApp || front.toLowerCase().contains('note'));
    // "Read it" can just as well mean a mail
    if (!onNote && !(recent && _aboutNote.hasMatch(command))) return null;
    final shown = onNote ? (await NativeBridge.pageText() ?? '').trim() : '';
    final page = shown.isNotEmpty ? shown : (recent ? _dictation.text.trim() : '');
    switch (order) {
      case ReadStep():
        return page.isEmpty ? "I can't see any writing. Tap inside the note and ask me again." : page;
      case CloseStep():
        if (!onNote) return null;
        await NativeBridge.closeEditor();
        return 'Saved and closed.';
      case TitleStep(:final title):
        if (!onNote) return 'Open the note first, then I can give it a title.';
        final name = title.isNotEmpty ? title : await _titleFor(page);
        if (name.isEmpty) return 'What should I call it?';
        return await NativeBridge.setNoteTitle(name) ? 'I called it $name.' : "I can't find the title box on this screen.";
      default:
        return null;
    }
  }

  static final _aboutNote = RegExp(r'\b(?:typed?|wrote|written|write|notes?|dictated?|page)\b', caseSensitive: false);

  Future<String> _titleFor(String page) async {
    if (page.isEmpty) return '';
    try {
      for (final step in await api.decideDictation('give it a title', written: page, named: true)) {
        final title = DictationSession.cleanTitle((step['text'] ?? '').toString());
        if (step['do'] == 'title' && title.isNotEmpty) return title;
      }
    } catch (_) {
      // Without the server, the opening words make a fair title
    }
    return DictationSession.titleFrom(page);
  }

  Future<void> _answerAloud(String reply) async {
    await NativeBridge.pill(reply, listening: awaitingVoiceReply);
    if (!_inCall && reply != 'Done.') return NativeBridge.speakAndWait(reply);
    // The other person would hear it, so on a call Jarvis answers on screen
    await NativeBridge.cue();
    _pillTimer?.cancel();
    _pillTimer = Timer(Duration(milliseconds: reply.length < 30 ? 1600 : 5000), _followupOpen ? _showWakeIdle : _talkOver);
  }

  // --- Dictation: speech typed into whatever app is open ---

  Future<String> startDictation({String? app}) async {
    if (dictating) return 'Already typing what you say.';
    if (!await _handsOn()) return _kNeedsHands;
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
    _forgetHalf();
    _stopWakeAfterDictation = !wakeWasOn;
    _dictation = DictationSession();
    _dictationPaused = false;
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

  /// [say]: what the Jarvis bar shows instead of the word count.
  Future<void> stopDictation({String? say}) async {
    if (!dictating) return;
    dictating = false;
    _dictationTimer?.cancel();
    _dictationPaused = false;
    final words = _dictation.wordCount;
    _noteEndedAt = DateTime.now();
    _noteApp = await NativeBridge.frontApp();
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
    unawaited(NativeBridge.pill(say ?? 'Typed $words ${words == 1 ? 'word' : 'words'}'));
    _pillTimer?.cancel();
    _pillTimer = Timer(const Duration(milliseconds: 1600), () => unawaited(NativeBridge.pill('')));
    await NativeBridge.cue();
    // "Give it a title" often comes just after "stop typing"
    if (_stopWakeAfterDictation) _closeMicAfterTalk = true;
    if (!wakeWordEnabled) return;
    _openFollowup(talkWindow);
    wakeWordStatus = 'Listening';
    notifyListeners();
  }

  Future<void> _typePhrase(String phrase) async {
    if (!dictating) return;
    _watchDictation();
    if (_dictationPaused) {
      final called = jarvisWakePhrase.firstMatch(phrase);
      final words = (called?.group(1) ?? phrase).trim();
      final back = attention.judge(words, named: called != null, holding: true);
      if (called == null && back != Attention.resume) return; // somebody else is being talked to
      _dictationPaused = false;
      unawaited(NativeBridge.pill('Typing what you say', listening: true));
      await NativeBridge.cue();
      if (words.isEmpty || back == Attention.resume) return;
      return _doSteps(_dictation.handle('Jarvis, $words'));
    }
    await _doSteps(_dictation.handle(phrase));
  }

  Future<void> _doSteps(List<DictationStep> steps) async {
    for (final step in steps) {
      if (!dictating) return;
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
        case PauseStep():
          _dictationPaused = true;
          _dictationTimer?.cancel();
          _dictationTimer = Timer(const Duration(minutes: 10), () => unawaited(stopDictation()));
          unawaited(NativeBridge.pill('Paused. Say "continue" to go on', listening: true));
        case TitleStep(:final title):
          await _giveTitle(title);
        case ReadStep():
          // What is really on the page, which may be more than was said just now
          final page = ((await NativeBridge.pageText())?.trim() ?? '');
          final said = _dictation.text.trim();
          // Much less than was said: the cursor is in some other box, like the title
          final text = page.length * 2 < said.length ? said : page;
          await NativeBridge.speakAndWait(text.isEmpty ? 'Nothing is written yet.' : text);
          _watchDictation();
        case CloseStep():
          final nowhere = _heldWords.trim().isNotEmpty; // never typed: stopping keeps it in the chat
          await stopDictation(say: nowhere ? null : 'Saved and closed');
          if (!nowhere) await NativeBridge.closeEditor();
        case OrderStep(:final order):
          await _orderFromNote(order);
        case UnsureStep(:final phrase, :final named):
          await _doSteps(await _decide(phrase, named));
      }
    }
  }

  /// Asks the assistant whether [phrase] is writing or an order. Without an answer it is writing:
  /// a line too many is easy to take back, a lost sentence is not.
  Future<List<DictationStep>> _decide(String phrase, bool named) async {
    unawaited(NativeBridge.pill(phrase, listening: true));
    final List<Map<String, dynamic>> decided;
    try {
      decided = await api.decideDictation(phrase, written: _dictation.text, named: named);
    } catch (_) {
      return _dictation.alone(phrase, named: named);
    }
    return [
      for (final step in decided)
        ...switch ((step['do'], (step['text'] ?? '').toString())) {
          ('title', final title) when title.isNotEmpty => [TitleStep(DictationSession.cleanTitle(title))],
          ('rewrite', final page) when page.isNotEmpty => _dictation.rewrite(page),
          ('undo', _) => _dictation.undo(),
          ('close', _) => const [CloseStep()],
          ('stop', _) => const [StopStep()],
          ('read', _) => const [ReadStep()],
          ('other', final order) => [OrderStep(order.isEmpty ? phrase : order)],
          (_, final words) => _dictation.write(words.isEmpty ? phrase : words),
        },
    ];
  }

  Future<void> _giveTitle(String title) async {
    if (title.isEmpty) return;
    if (_heldWords.isEmpty && await NativeBridge.setNoteTitle(title)) {
      unawaited(NativeBridge.pill('Title: $title', listening: true));
      return;
    }
    // No title box here: the first line is where people put one
    await _doSteps(_dictation.rewrite(_dictation.text.isEmpty ? '$title\n\n' : '$title\n\n${_dictation.text}'));
  }

  static final _sendNote = RegExp(
      r"^(?:please )?(?:send|share|forward|text|whatsapp|message) (?:it|this|that|the note|this note|everything)(?: over)? to (.+?)(?: (?:on|via|by|through|with) (whatsapp|sms|text|message)s?)?[.!]*$",
      caseSensitive: false);

  /// An order about something else ends the typing. "Send this to Ama" takes the note along.
  Future<void> _orderFromNote(String order) async {
    final page = _dictation.text.trim();
    await stopDictation();
    final to = _sendNote.firstMatch(order);
    if (to != null && page.isNotEmpty) {
      final sms = (to.group(2) ?? 'whatsapp').toLowerCase() != 'whatsapp';
      final result = await _runPhoneAction(
          {'type': sms ? 'sms_draft' : 'whatsapp_draft', 'contact': to.group(1), 'phone': '', 'text': page});
      final reply = _wordsFor(result);
      addPhoneReply(reply);
      await _answerAloud(reply);
      if (awaitingVoiceReply) _openFollowup(const Duration(seconds: 20));
      return;
    }
    if (wakeWordEnabled) await _obey(order);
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
    _halfTimer?.cancel();
    _pillTimer?.cancel();
    _dictationTimer?.cancel();
    _eventTimer?.cancel();
    desk.dispose();
    opening.dispose();
    super.dispose();
  }
}
