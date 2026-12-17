import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/mail_models.dart';
import '../models/models.dart';
import '../services/emailbot_api.dart';

/// What went wrong, in words for the screen.
String plainError(Object e) => switch (e) {
      ApiException(:final statusCode) when statusCode == 401 || statusCode == 403 =>
        'The server did not accept the access key. Check it under More, Server.',
      ApiException(:final message) => message,
      TimeoutException() => 'The server took too long. Try again.',
      _ => "Can't reach the server. Check your connection.",
    };

/// Today's list and the mail conversations, and everything that can be done with them.
/// Writing a reply never sends it: a reply leaves only through [send].
class MailDesk extends ChangeNotifier {
  final EmailBotApi api;

  MailDesk(this.api);

  static const views = ['yours', 'clients', 'waiting', 'all'];

  /// How many replies are written at the same time: quick, without emptying the AI services' free minutes.
  static const _together = 2;

  TodayBrief? today;
  String todayError = '';

  /// The lists by view, and the text being searched for.
  final Map<String, ConversationList> lists = {};
  final Map<String, String> listErrors = {};
  String search = '';
  List<GmailSearchItem>? gmail;
  bool searching = false;

  /// Replies written and waiting for a yes.
  List<PendingActionItem> drafts = const [];

  /// Conversations being answered right now, and those where it failed.
  final Set<String> writing = {};
  final Map<String, String> failed = {};

  /// By draft: what Jarvis could not know.
  final Map<String, String> missing = {};

  /// "Draft everything": how far it is. Null when it isn't running.
  ({int done, int total})? batch;
  bool _stopBatch = false;

  /// Already dealt with on this screen; the server may still list them for a moment.
  final Set<String> _gone = {};
  final Set<String> _sending = {};
  bool _disposed = false;

  ({int yours, int clients, int waiting}) get counts {
    final any = lists['yours'] ?? lists['clients'] ?? lists['waiting'] ?? lists['all'];
    return (yours: any?.yours ?? 0, clients: any?.clients ?? 0, waiting: any?.waiting ?? 0);
  }

  List<TodayItem> get items => [
        for (final i in today?.items ?? const <TodayItem>[])
          if (!_gone.contains(i.id)) i,
      ];

  List<ConversationRow> rows(String view) => [
        for (final r in lists[view]?.items ?? const <ConversationRow>[])
          if (view == 'all' || !_gone.contains('mail:${r.threadId}')) r,
      ];

  PendingActionItem? draftOf(String threadId) =>
      threadId.isEmpty ? null : drafts.where((d) => d.threadId == threadId).firstOrNull;

  /// The written replies, most pressing first.
  List<PendingActionItem> get toReview {
    final order = {
      for (final i in items) i.threadId,
      for (final r in rows('clients')) r.threadId,
      for (final r in rows('yours')) r.threadId,
    }.toList();
    int place(PendingActionItem d) {
      final at = order.indexOf(d.threadId);
      return at < 0 ? order.length : at;
    }

    final indexed = drafts.indexed.toList()
      ..sort((a, b) => place(a.$2) != place(b.$2) ? place(a.$2) - place(b.$2) : a.$1 - b.$1);
    return [for (final (_, d) in indexed) d];
  }

  bool isSending(String draftId) => _sending.contains(draftId);

  /// Conversations that wait for the user and have no reply written yet.
  List<String> get unwritten => {
        for (final i in items)
          if (i.action == 'draft' && i.kind != 'waiting' && i.threadId.isNotEmpty) i.threadId,
        for (final r in rows('yours')) r.threadId,
      }.where((t) => draftOf(t) == null && !writing.contains(t)).toList();

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  // --- Loading ---

  Future<void> loadToday() async {
    try {
      today = await api.getToday();
      todayError = '';
      _forgetDone();
    } catch (e) {
      todayError = plainError(e);
    }
    _tell();
  }

  /// Once the server agrees that something is done, it needs no hiding any more.
  void _forgetDone() {
    final listed = {
      for (final i in today?.items ?? const <TodayItem>[]) i.id,
      for (final r in lists['yours']?.items ?? const <ConversationRow>[]) 'mail:${r.threadId}',
      for (final r in lists['clients']?.items ?? const <ConversationRow>[]) 'mail:${r.threadId}',
      for (final r in lists['waiting']?.items ?? const <ConversationRow>[]) 'mail:${r.threadId}',
    };
    _gone.removeWhere((id) => !listed.contains(id));
  }

  Future<void> loadList(String view) async {
    final q = view == 'all' ? search : '';
    try {
      final got = await api.getConversations(view, search: q);
      if (view == 'all' && q != search) return; // typed on in the meantime
      lists[view] = got;
      listErrors.remove(view);
      _forgetDone();
    } catch (e) {
      listErrors[view] = plainError(e);
    }
    _tell();
  }

  Future<void> loadDrafts() async {
    drafts = await api.getPending();
    missing.removeWhere((id, _) => !drafts.any((d) => d.id == id));
    _tell();
  }

  /// Looks in the known conversations first and then through all of Gmail.
  Future<void> find(String text) async {
    search = text.trim();
    gmail = null;
    searching = search.isNotEmpty;
    _tell();
    await loadList('all');
    if (search.isEmpty) return;
    final q = search;
    List<GmailSearchItem> found = const [];
    try {
      found = await api.searchGmail(q);
    } catch (_) {
      // The conversations above are still there
    }
    if (q != search) return;
    final known = {for (final r in rows('all')) r.threadId};
    gmail = [for (final g in found) if (!known.contains(g.threadId)) g];
    searching = false;
    _tell();
  }

  // --- Replies ---

  /// Writes the reply for a conversation and puts it up for a yes. Null when it failed; see [failed].
  Future<PendingActionItem?> write(String threadId, {String notes = ''}) async {
    if (threadId.isEmpty || !writing.add(threadId)) return null;
    failed.remove(threadId);
    _tell();
    try {
      final got = await api.startReply(threadId, notes: notes);
      drafts = [got.draft, for (final d in drafts) if (d.id != got.draft.id && d.threadId != threadId) d];
      if (got.missing.isNotEmpty) missing[got.draft.id] = got.missing;
      return got.draft;
    } catch (e) {
      failed[threadId] = plainError(e);
      return null;
    } finally {
      writing.remove(threadId);
      _tell();
    }
  }

  /// Writes every reply that is still owed, a few at a time, so only the yes is left to the user.
  Future<int> writeAll() async {
    if (batch != null) return 0;
    final todo = unwritten;
    if (todo.isEmpty) return 0;
    _stopBatch = false;
    batch = (done: 0, total: todo.length);
    _tell();
    var next = 0, written = 0;
    Future<void> worker() async {
      while (next < todo.length && !_stopBatch) {
        if (await write(todo[next++]) != null) written++;
        batch = (done: (batch?.done ?? 0) + 1, total: todo.length);
        _tell();
      }
    }

    await Future.wait([for (var i = 0; i < _together; i++) worker()]);
    batch = null;
    _tell();
    return written;
  }

  /// Finishes the replies being written now and starts no more.
  void stopWriting() {
    _stopBatch = true;
    _tell();
  }

  bool get stopping => _stopBatch && batch != null;

  Future<String> send(PendingActionItem draft) async {
    if (!_sending.add(draft.id)) return '';
    _tell();
    try {
      final said = await api.sendPending(draft.id);
      _drop(draft);
      if (draft.threadId.isNotEmpty) _gone.add('mail:${draft.threadId}');
      return said;
    } finally {
      _sending.remove(draft.id);
      _tell();
    }
  }

  /// Throws the draft away. The conversation stays on the list.
  Future<void> discard(PendingActionItem draft) async {
    if (draft.isDelayedAck) {
      await api.cancelPending(draft.id);
    } else {
      await api.discardPending(draft.id);
    }
    _drop(draft);
    _tell();
  }

  Future<void> rewrite(PendingActionItem draft, String how) => _replace(draft, how);

  /// The user's own words, kept exactly.
  Future<void> setWords(PendingActionItem draft, String words) => _replace(draft, 'raw:$words');

  Future<void> _replace(PendingActionItem draft, String instruction) async {
    final changed = await api.revisePending(draft.id, instruction);
    drafts = [for (final d in drafts) d.id == draft.id ? changed : d];
    missing.remove(draft.id);
    _tell();
  }

  void _drop(PendingActionItem draft) {
    drafts = [for (final d in drafts) if (d.id != draft.id) d];
    missing.remove(draft.id);
  }

  // --- Clearing the list ---

  /// Takes an item off the list at once and puts it back if the server refuses. Returns how to undo it.
  Future<void Function()> done(String id) =>
      _clear(id, () => api.setTodayDone(id), () => api.setTodayDone(id, undo: true));

  Future<void Function()> later(String id, double hours) =>
      _clear(id, () => api.snoozeToday(id, hours: hours), () => api.snoozeToday(id, undo: true));

  Future<void Function()> _clear(String id, Future<void> Function() act, Future<void> Function() undo) async {
    _gone.add(id);
    _tell();
    try {
      await act();
    } catch (_) {
      _gone.remove(id);
      _tell();
      rethrow;
    }
    return () {
      _gone.remove(id);
      _tell();
      unawaited(undo().catchError((_) {}).whenComplete(loadToday));
    };
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
