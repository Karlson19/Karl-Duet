import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/mail_models.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import '../widgets/ask_bar.dart';
import '../widgets/calm.dart';
import '../widgets/draft_card.dart';
import 'conversation_screen.dart';
import 'review_screen.dart';
import 'work_pages.dart';

/// The day: one sentence, the few things that need you, and a way to have Jarvis do them.
class TodayScreen extends StatefulWidget {
  final AppController controller;

  /// Says it to Jarvis at once.
  final ValueChanged<String> onTell;

  /// Puts the words in front of Jarvis to be finished.
  final ValueChanged<String> onAsk;
  final VoidCallback onMail;
  final VoidCallback onAlerts;
  final VoidCallback onConnections;

  const TodayScreen({
    super.key,
    required this.controller,
    required this.onTell,
    required this.onAsk,
    required this.onMail,
    required this.onAlerts,
    required this.onConnections,
  });

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  final _input = TextEditingController();

  /// Items whose reply is shown here.
  final Set<String> _open = {};

  MailDesk get _desk => widget.controller.desk;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _tell(String words) {
    if (words.trim().isEmpty) return;
    _input.clear();
    FocusScope.of(context).unfocus();
    widget.onTell(words.trim());
  }

  Future<void> _start(TodayItem item) async {
    switch (item.action) {
      case 'draft' || 'review' when item.threadId.isNotEmpty:
        setState(() => _open.add(item.id));
        if (_desk.draftOf(item.threadId) == null) await _desk.write(item.threadId);
      case 'done':
        await _done(item);
      default:
        widget.onAlerts();
    }
  }

  void _read(TodayItem item) {
    if (item.threadId.isNotEmpty) {
      ConversationScreen.open(
        context,
        widget.controller,
        threadId: item.threadId,
        subject: item.title,
        onAsk: widget.onAsk,
      );
    } else if (item.kind == 'alerts' || item.kind == 'monitor') {
      widget.onAlerts();
    }
  }

  Future<void> _done(TodayItem item) => _clear(() => _desk.done(item.id), 'Done.');

  Future<void> _later(TodayItem item) async {
    final hours = await askWhenLater(context);
    if (hours != null) await _clear(() => _desk.later(item.id, hours), 'Put away until later.');
  }

  Future<void> _clear(Future<VoidCallback> Function() act, String said) async {
    HapticFeedback.mediumImpact();
    try {
      final undo = await act();
      if (mounted) say(context, said, undo: undo);
    } catch (e) {
      if (mounted) say(context, plainError(e));
    }
  }

  Future<void> _writeAll() async {
    final n = await _desk.writeAll();
    if (!mounted || n == 0) return;
    HapticFeedback.mediumImpact();
    say(context, n == 1 ? 'One reply is ready for your yes.' : '$n replies are ready for your yes.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListenableBuilder(
            listenable: _desk,
            builder: (context, _) => RefreshIndicator(
              onRefresh: widget.controller.refreshAll,
              child: ListView(
                padding: const EdgeInsets.only(top: 20, bottom: 20),
                children: [
                  Measure(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                      child: _page(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Measure(
          child: AskBar(controller: widget.controller, input: _input, onSend: _tell, heroTag: 'jarvis-orb-today'),
        ),
      ],
    );
  }

  Widget _page(BuildContext context) {
    final theme = Theme.of(context);
    final today = _desk.today;
    if (today == null) {
      return _desk.todayError.isEmpty
          ? const Placeholders(rows: 4, height: 120)
          : Nothing(
              title: 'Your day is out of reach',
              detail: _desk.todayError,
              action: OfferButton(text: 'Try again', onPressed: widget.controller.refreshAll),
            );
    }
    final items = _desk.items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text(today.greeting, style: theme.textTheme.headlineMedium)),
        const SizedBox(height: 8),
        Text(
          items.isEmpty && today.items.isNotEmpty ? 'That was everything.' : today.line,
          style: theme.textTheme.bodyLarge?.copyWith(fontSize: 17, height: 1.45),
        ),
        _Offer(desk: _desk, onWriteAll: _writeAll, onReview: () => ReviewScreen.open(context, widget.controller, onAsk: widget.onAsk)),
        const SizedBox(height: 8),
        for (final (i, item) in items.indexed) ...[
          if (i > 0) const Divider(height: 1),
          _Item(
            key: ValueKey(item.id),
            item: item,
            desk: _desk,
            open: _open.contains(item.id),
            onStart: () => _start(item),
            onRead: () => _read(item),
            onDone: () => _done(item),
            onLater: () => _later(item),
            onClose: () => setState(() => _open.remove(item.id)),
          ),
        ],
        if (items.isEmpty && _desk.todayError.isEmpty) ...[
          const SectionTitle('While it is quiet'),
          LinkRow(
            icon: Icons.history_rounded,
            title: 'While you were away',
            detail: 'The last 8 hours in a minute.',
            onTap: () => showCatchUp(context, widget.controller),
          ),
          LinkRow(
            icon: Icons.assignment_turned_in_outlined,
            title: 'Write the shift handover',
            detail: 'From what happened in the last 12 hours.',
            onTap: () => showHandover(context, widget.controller),
          ),
          LinkRow(
            icon: Icons.manage_search_rounded,
            title: 'Ask about a client',
            detail: 'What was promised, what is open, who has it.',
            onTap: () => widget.onAsk('What is open with '),
          ),
        ],
        if (today.more > 0) ...[
          const Divider(height: 1),
          LinkRow(
            icon: Icons.mail_outline_rounded,
            title: today.more == 1 ? 'One more can wait' : '${today.more} more can wait',
            detail: 'They are in Mail, most pressing first.',
            onTap: widget.onMail,
          ),
        ],
        if (today.meetings.isNotEmpty) ...[
          const SectionTitle('Meetings'),
          for (final m in today.meetings)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(m, style: theme.textTheme.bodyLarge),
            ),
        ],
        if (today.quiet.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(today.quiet, style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45)),
        ],
        for (final note in today.notes) ...[
          const SizedBox(height: 16),
          Notice(
            icon: Icons.event_busy_outlined,
            text: note,
            action: note.contains('calendar') ? 'Connect' : null,
            onAction: widget.onConnections,
          ),
        ],
        if (_desk.todayError.isNotEmpty) ...[
          const SizedBox(height: 16),
          Notice(
            icon: Icons.cloud_off_rounded,
            text: _desk.todayError,
            action: 'Try again',
            onAction: widget.controller.refreshAll,
          ),
        ],
      ],
    );
  }
}

/// Doing all of it at once: write every reply, then go through them.
class _Offer extends StatelessWidget {
  final MailDesk desk;
  final VoidCallback onWriteAll;
  final VoidCallback onReview;

  const _Offer({required this.desk, required this.onWriteAll, required this.onReview});

  @override
  Widget build(BuildContext context) {
    final batch = desk.batch;
    final todo = desk.unwritten.length, ready = desk.drafts.length;
    final Widget child;
    if (batch != null) {
      child = WorkingLine(
        text: desk.stopping ? 'Finishing the ones I started…' : 'Writing your replies: ${batch.done} of ${batch.total} ready',
        action: desk.stopping ? null : 'Stop',
        onAction: desk.stopWriting,
      );
    } else if (todo > 1 || ready > 1) {
      child = Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          if (todo > 1) OfferButton(icon: Icons.edit_rounded, text: 'Write all $todo replies', onPressed: onWriteAll),
          if (ready > 1)
            todo > 1
                ? OutlinedButton(
                    style: quietButton(context),
                    onPressed: onReview,
                    child: Text('Go through the $ready ready'),
                  )
                : OfferButton(text: 'Go through $ready replies', onPressed: onReview),
        ],
      );
    } else {
      return const SizedBox.shrink();
    }
    return Padding(padding: const EdgeInsets.only(top: 18, bottom: 4), child: child);
  }
}

class _Item extends StatelessWidget {
  final TodayItem item;
  final MailDesk desk;
  final bool open;
  final VoidCallback onStart;
  final VoidCallback onRead;
  final VoidCallback onDone;
  final VoidCallback onLater;
  final VoidCallback onClose;

  const _Item({
    super.key,
    required this.item,
    required this.desk,
    required this.open,
    required this.onStart,
    required this.onRead,
    required this.onDone,
    required this.onLater,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = mutedOf(context);
    final draft = desk.draftOf(item.threadId);
    final writing = desk.writing.contains(item.threadId);
    final problem = desk.failed[item.threadId];
    final readable = item.threadId.isNotEmpty || item.kind == 'alerts' || item.kind == 'monitor';
    final start = switch (item.action) {
      'done' => 'Done',
      _ when item.threadId.isEmpty => 'Look at it',
      _ when draft != null => 'See the reply',
      _ when item.kind == 'waiting' => 'Write a reminder',
      _ => 'Write the reply',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: readable ? onRead : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        if (item.urgent)
                          TextSpan(text: 'Urgent  ', style: TextStyle(color: badOf(context))),
                        TextSpan(text: item.title),
                      ],
                    ),
                    style: theme.textTheme.titleLarge?.copyWith(fontSize: 17, height: 1.3),
                  ),
                  if (item.meta.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(item.meta, style: theme.textTheme.bodySmall),
                    ),
                  if (item.detail.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(item.detail, style: theme.textTheme.bodyLarge?.copyWith(height: 1.45)),
                    ),
                  if (item.suggestion.isNotEmpty && !(open && draft != null))
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        item.suggestion,
                        style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.primary, height: 1.45),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (writing)
            const WorkingLine(text: 'Reading the mail and its files, then writing…')
          else if (open && draft != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 6),
              child: DraftCard(key: ValueKey(draft.id), desk: desk, draft: draft, onGone: onClose),
            )
          else ...[
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(problem, style: theme.textTheme.bodyMedium?.copyWith(color: badOf(context))),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: item.kind == 'event'
                          ? null
                          : OutlinedButton(
                              style: quietButton(context).copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 44))),
                              onPressed: onStart,
                              child: Text(problem == null ? start : 'Try again'),
                            ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Later',
                    onPressed: onLater,
                    icon: Icon(Icons.schedule_rounded, size: 21, color: muted),
                  ),
                  if (item.action != 'done')
                    IconButton(
                      tooltip: 'Done with it',
                      onPressed: onDone,
                      icon: Icon(Icons.check_rounded, size: 22, color: muted),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
