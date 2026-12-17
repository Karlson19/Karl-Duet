import 'package:flutter/material.dart';

import '../models/mail_models.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import '../widgets/calm.dart';
import '../widgets/draft_card.dart';
import '../widgets/file_sheet.dart';
import 'mail_page.dart';

/// Who has the ball, in one sentence.
String standingOf(ConversationRow r) {
  final client = r.client.isEmpty ? 'The client' : r.client;
  return switch (r.state) {
    'yours' => 'Waiting for your answer${_since(r)}.',
    'client_waiting' => r.owner.isEmpty
        ? '$client has no answer yet${_since(r)}.'
        : '$client wrote again${_since(r)}. ${r.owner} answered before.',
    'handled' => r.owner.isEmpty ? 'The team has answered.' : '${r.owner} is on it. Nothing for you to do.',
    'waiting' => 'You wrote last${_since(r)}. Now it is their turn.',
    _ => 'Between colleagues. Nothing is asked of you.',
  };
}

String _since(ConversationRow r) {
  final at = r.waitingSince;
  if (at == null) return '';
  final gone = DateTime.now().difference(at);
  if (gone.inMinutes < 60) return ', ${gone.inMinutes} min now';
  if (gone.inHours < 24) return ', ${gone.inHours} ${gone.inHours == 1 ? 'hour' : 'hours'} now';
  return ', since ${sinceWhen(at)}';
}

/// One mail conversation: who wrote what to whom, the files, and the reply.
class ConversationScreen extends StatefulWidget {
  final AppController controller;
  final String threadId;
  final String subject;

  /// Puts words in front of Jarvis, on the Jarvis screen.
  final ValueChanged<String> onAsk;

  const ConversationScreen({
    super.key,
    required this.controller,
    required this.threadId,
    required this.subject,
    required this.onAsk,
  });

  static Future<void> open(
    BuildContext context,
    AppController controller, {
    required String threadId,
    required String subject,
    required ValueChanged<String> onAsk,
  }) =>
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) =>
            ConversationScreen(controller: controller, threadId: threadId, subject: subject, onAsk: onAsk),
      ));

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> {
  ConversationDetail? _detail;

  String get _subject => (_detail?.row.subject ?? '').isNotEmpty ? _detail!.row.subject : widget.subject;
  String _problem = '';
  bool _early = false;
  final _notes = TextEditingController();
  final _scroll = ScrollController();
  final _draftKey = GlobalKey();

  static const _recent = 2;

  MailDesk get _desk => widget.controller.desk;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _notes.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final got = await widget.controller.api.getConversation(widget.threadId);
      if (mounted) {
        setState(() {
          _detail = got;
          _problem = '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _problem = plainError(e));
    }
  }

  /// With a reply on the table this changes it; without one it says what the reply must contain.
  Future<void> _tell(String words) async {
    FocusScope.of(context).unfocus();
    final draft = _desk.draftOf(widget.threadId);
    _notes.clear();
    if (draft != null && words.isNotEmpty && !draft.isDelayedAck) {
      await attempt(context, () async {
        await _desk.rewrite(draft, words);
        return 'Changed the reply.';
      });
    } else {
      await _desk.write(widget.threadId, notes: words);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _draftKey.currentContext;
      if (at != null && at.mounted) {
        Scrollable.ensureVisible(at, duration: const Duration(milliseconds: 220), curve: easeOut, alignment: 0.2);
      }
    });
  }

  Future<void> _byHand() async {
    final d = _detail;
    if (d == null || d.replyMessageId.isEmpty) return;
    final sent = await showCalmSheet<bool>(
      context,
      title: 'Write it yourself',
      builder: (_) => _WriteByHand(controller: widget.controller, detail: d),
    );
    if (sent == true && mounted) {
      say(context, 'Sent.');
      await _load();
      await widget.controller.refreshAll(silent: true);
    }
  }

  Future<void> _clear({required bool later}) async {
    final id = 'mail:${widget.threadId}';
    final hours = later ? await askWhenLater(context) : 0.0;
    if (hours == null || !mounted) return;
    try {
      final undo = later ? await _desk.later(id, hours) : await _desk.done(id);
      if (!mounted) return;
      say(context, later ? 'Put away until later.' : 'Done.', undo: undo);
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) say(context, plainError(e));
    }
  }

  void _original(String messageId) =>
      MailPage.open(context, widget.controller, messageId, subject: _subject, fromConversation: true);

  Future<void> _forward() async {
    final last = _detail?.messages.lastOrNull;
    if (last != null) await showForward(context, widget.controller, last.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _desk,
      builder: (context, _) {
        final draft = _desk.draftOf(widget.threadId);
        final writing = _desk.writing.contains(widget.threadId);
        final d = _detail;
        return Scaffold(
          appBar: AppBar(
            actions: [
              IconButton(
                tooltip: 'Later',
                onPressed: () => _clear(later: true),
                icon: const Icon(Icons.schedule_rounded, size: 22),
              ),
              IconButton(
                tooltip: 'Done with it',
                onPressed: () => _clear(later: false),
                icon: const Icon(Icons.check_rounded, size: 24),
              ),
              PopupMenuButton<VoidCallback>(
                tooltip: 'More',
                onSelected: (run) => run(),
                itemBuilder: (_) => [
                  PopupMenuItem(value: _byHand, child: const Text('Write it yourself')),
                  PopupMenuItem(value: _forward, child: const Text('Forward')),
                  PopupMenuItem(
                    value: () => widget.onAsk('About the mail “$_subject”: '),
                    child: const Text('Ask Jarvis about it'),
                  ),
                  if (d != null && d.messages.isNotEmpty)
                    PopupMenuItem(
                      value: () => _original(d.messages.last.id),
                      child: const Text('Original and more tools'),
                    ),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    controller: _scroll,
                    padding: const EdgeInsets.only(bottom: 20),
                    children: [
                      Measure(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                          child: _contents(d, writing: writing, hasDraft: draft != null),
                        ),
                      ),
                      if (draft != null && !writing)
                        Measure(
                          child: Padding(
                            key: _draftKey,
                            padding: const EdgeInsets.fromLTRB(pageMargin, 12, pageMargin, 0),
                            child: DraftCard(
                              key: ValueKey(draft.id),
                              desk: _desk,
                              draft: draft,
                              onGone: () {
                                _load();
                                widget.controller.refreshAll(silent: true);
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (d != null && !writing && draft?.isDelayedAck != true) Measure(
                  child: ReplyBar(
                    notes: _notes,
                    hint: draft != null ? 'What should change?' : 'What must it say? (optional)',
                    button: draft != null ? 'Change' : 'Write it',
                    needsWords: draft != null,
                    onTell: _tell,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _contents(ConversationDetail? d, {required bool writing, required bool hasDraft}) {
    final theme = Theme.of(context);
    final messages = d?.messages ?? const <ConversationMessage>[];
    final hidden = _early ? 0 : (messages.length - _recent).clamp(0, 999);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            _subject,
            style: theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: 10),
        if (d == null && _problem.isEmpty)
          const Placeholders(rows: 3, height: 120)
        else if (d == null)
          Notice(icon: Icons.cloud_off_rounded, text: _problem, action: 'Try again', onAction: _load)
        else ...[
          Text(standingOf(d.row), style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
          if (d.row.summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                d.row.summary,
                style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
              ),
            ),
          const SizedBox(height: 18),
          if (hidden > 0)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.only(right: 12),
                  minimumSize: const Size(48, 48),
                  foregroundColor: theme.colorScheme.onSurface,
                ),
                onPressed: () => setState(() => _early = true),
                icon: const Icon(Icons.unfold_more_rounded, size: 20),
                label: Text(hidden == 1 ? 'One earlier message' : '$hidden earlier messages'),
              ),
            ),
          for (final m in messages.skip(hidden))
            _Message(
              key: ValueKey(m.id),
              message: m,
              onOriginal: () => _original(m.id),
              onFile: (name) => showFile(
                context,
                api: widget.controller.api,
                messageId: m.id,
                filename: name,
                onAsk: (words) => widget.onAsk('$words(mail “$_subject”) '),
              ),
            ),
          if (writing) const WorkingLine(text: 'Reading the conversation and its files, then writing the reply…'),
          if (!writing && _desk.failed[widget.threadId] != null)
            Notice(
              icon: Icons.error_outline_rounded,
              text: _desk.failed[widget.threadId]!,
              action: 'Try again',
              onAction: () => _desk.write(widget.threadId),
            ),
        ],
      ],
    );
  }
}

class _Message extends StatelessWidget {
  final ConversationMessage message;
  final VoidCallback onOriginal;
  final ValueChanged<String> onFile;

  const _Message({super.key, required this.message, required this.onOriginal, required this.onFile});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = message;
    final mine = m.role == 'me';
    final to = mine
        ? (m.toClients ? 'to the client' : '')
        : m.toMe
            ? 'to you'
            : switch (m.role) { 'team' => m.toClients ? 'to the client' : 'to the team', _ => 'to the group' };
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: mine ? const EdgeInsets.fromLTRB(16, 2, 4, 14) : const EdgeInsets.only(bottom: 4),
      decoration: mine
          ? BoxDecoration(
              // You are blue, here as in the talk with Jarvis
              color: theme.colorScheme.secondary.withValues(alpha: theme.brightness == Brightness.dark ? 0.17 : 0.1),
              borderRadius: BorderRadius.circular(20),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: mine ? 'You' : m.name,
                    style: theme.textTheme.titleMedium,
                    children: [
                      TextSpan(
                        text: '${to.isEmpty ? '' : '  $to'}  ${ago(m.at)}',
                        style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w400),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Open the original',
                onPressed: onOriginal,
                icon: Icon(Icons.open_in_full_rounded, size: 16, color: mutedOf(context)),
              ),
            ],
          ),
          Padding(
            padding: EdgeInsets.only(right: mine ? 12 : 0),
            child: SelectableText(
              m.text.trim().isEmpty ? 'No text, see the original.' : m.text.trim(),
              style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15.5, height: 1.5),
            ),
          ),
          if (m.attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final name in m.attachments)
                    ActionChip(
                      tooltip: 'Read $name',
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      avatar: Icon(fileIcon(name), size: 18, color: theme.colorScheme.onSurface),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 210),
                        child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                      ),
                      onPressed: () => onFile(name),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Your own words, with everybody who gets them in plain sight.
class _WriteByHand extends StatefulWidget {
  final AppController controller;
  final ConversationDetail detail;

  const _WriteByHand({required this.controller, required this.detail});

  @override
  State<_WriteByHand> createState() => _WriteByHandState();
}

class _WriteByHandState extends State<_WriteByHand> {
  late final _to = TextEditingController(text: widget.detail.replyTo);
  late final _cc = TextEditingController(text: widget.detail.replyCc.join(', '));
  final _words = TextEditingController();
  bool _busy = false;
  String _problem = '';

  @override
  void dispose() {
    _to.dispose();
    _cc.dispose();
    _words.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _problem = '';
    });
    try {
      await widget.controller.api.sendOrDraftDirectReply(
        widget.detail.replyMessageId,
        bodyText: _words.text.trim(),
        mode: 'send',
        toOverride: _to.text.trim(),
        cc: [for (final a in _cc.text.split(',')) if (a.trim().isNotEmpty) a.trim()],
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = plainError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _to,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'To'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _cc,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            maxLines: null,
            decoration: const InputDecoration(labelText: 'Copy to'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _words,
            autofocus: true,
            minLines: 5,
            maxLines: 12,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Your reply', alignLabelWithHint: true),
          ),
          if (_problem.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_problem, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: badOf(context))),
            ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_words, _to]),
            builder: (context, _) => OfferButton(
              text: _busy ? 'Sending…' : 'Send',
              onPressed: _busy || _words.text.trim().isEmpty || !_to.text.contains('@') ? null : _send,
            ),
          ),
        ],
      );
}
