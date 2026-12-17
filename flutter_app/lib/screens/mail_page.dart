import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import '../widgets/calm.dart';
import '../widgets/draft_card.dart';
import '../widgets/file_sheet.dart';
import 'conversation_screen.dart';
import 'work_pages.dart';

/// One mail as it came in: what an alert or report says, how to solve it, and who should know.
class MailPage extends StatefulWidget {
  final AppController controller;
  final String messageId;

  /// Shown until the mail is here.
  final String subject;
  final bool urgent;

  /// Opened from the conversation it belongs to, so there is no need to offer that again.
  final bool fromConversation;

  const MailPage({
    super.key,
    required this.controller,
    required this.messageId,
    this.subject = '',
    this.urgent = false,
    this.fromConversation = false,
  });

  static Future<void> open(
    BuildContext context,
    AppController controller,
    String messageId, {
    String subject = '',
    bool urgent = false,
    bool fromConversation = false,
  }) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MailPage(
          controller: controller,
          messageId: messageId,
          subject: subject,
          urgent: urgent,
          fromConversation: fromConversation,
        ),
      ));

  @override
  State<MailPage> createState() => _MailPageState();
}

class _MailPageState extends State<MailPage> {
  final _scroll = ScrollController();
  final _notes = TextEditingController();
  final _picture = GlobalKey();
  final _draftKey = GlobalKey();

  MessageDetail? _mail;
  String _problem = '';
  ThreadTimelineData? _thread;
  DejaVuInfo? _before;
  ActionPlaybook? _plan;
  bool _planning = false;
  bool _wholeText = false;

  MailDesk get _desk => widget.controller.desk;
  String get _threadId => _thread?.threadId ?? '';
  String get _subject => (_mail?.subject ?? '').isNotEmpty ? _mail!.subject : widget.subject;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = widget.controller.api;
    // The thread and what happened before are extras: the mail does not wait for them
    api.getMessageThread(widget.messageId).then((t) {
      if (mounted) setState(() => _thread = t);
    }, onError: (_) {});
    api.getMessageDejaVu(widget.messageId).then((b) {
      if (mounted) setState(() => _before = b);
    }, onError: (_) {});
    try {
      final mail = await api.getMessageDetail(widget.messageId);
      if (mounted) {
        setState(() {
          _mail = mail;
          _problem = '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _problem = plainError(e));
    }
  }

  // --- Doing something with it ---

  Future<void> _solve({bool again = false}) async {
    if (_planning) return;
    setState(() => _planning = true);
    await attempt(context, () async {
      final plan = await widget.controller.api.getPlaybook(widget.messageId, refresh: again);
      if (mounted) setState(() => _plan = plan);
      return null;
    });
    if (mounted) setState(() => _planning = false);
  }

  Future<void> _tick(PlaybookStep step, bool done) => attempt(context, () async {
        HapticFeedback.selectionClick();
        final plan = await widget.controller.api.togglePlaybookStep(widget.messageId, step.id, done);
        if (mounted) setState(() => _plan = plan);
        return null;
      });

  Future<void> _tell(String words) async {
    FocusScope.of(context).unfocus();
    if (_threadId.isEmpty) {
      say(context, 'One moment, the mail is still loading.');
      return;
    }
    _notes.clear();
    final draft = _desk.draftOf(_threadId);
    if (draft != null && words.isNotEmpty) {
      await attempt(context, () async {
        await _desk.rewrite(draft, words);
        return 'Changed the reply.';
      });
    } else {
      await _desk.write(_threadId, notes: words);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _draftKey.currentContext;
      if (at != null && at.mounted) {
        Scrollable.ensureVisible(at, duration: const Duration(milliseconds: 220), curve: easeOut, alignment: 0.2);
      }
    });
  }

  Future<void> _copy(String text, String said) => attempt(context, () async {
        await Clipboard.setData(ClipboardData(text: text));
        HapticFeedback.lightImpact();
        return said;
      });

  Future<void> _markRead({bool archive = false}) => attempt(context, () async {
        await widget.controller.api.quickMarkRead(widget.messageId, archive: archive);
        if (mounted) Navigator.of(context).pop();
        return archive ? 'Archived.' : 'Marked as read.';
      });

  Future<void> _later() async {
    final hours = await askWhenLater(context);
    if (hours == null || !mounted) return;
    await attempt(context, () async {
      await widget.controller.api.quickSnooze(
        widget.messageId,
        minutes: (hours * 60).round(),
        subject: _subject,
        sender: _mail?.fromEmail ?? '',
      );
      widget.controller.refreshAll(silent: true);
      return 'I will bring it back.';
    });
  }

  Future<void> _watch() => attempt(context, () async {
        await widget.controller.api.createMission(
          instruction: 'Wake me the second anyone replies to this thread',
          threadId: _threadId,
          senderHint: _mail?.fromEmail ?? '',
          subjectHint: _subject,
        );
        widget.controller.loadRest();
        return 'I tell you as soon as someone answers.';
      });

  Future<void> _escalate(SuggestedEscalation team) async {
    final sure = await showCalmSheet<bool>(
      context,
      title: 'Send this mail to ${team.teamName}?',
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('To ${team.email}', style: Theme.of(context).textTheme.bodyLarge),
          if (team.emailNote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              team.emailNote,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.5),
            ),
          ],
          const SizedBox(height: 20),
          OfferButton(text: 'Send it', onPressed: () => Navigator.of(context).pop(true)),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await attempt(context, () async {
      await widget.controller.api.forwardMessage(widget.messageId, toEmail: team.email, note: team.emailNote);
      return 'Sent to ${team.teamName}.';
    });
  }

  /// The report as a picture, for people who will not open a mail.
  Future<void> _share() => attempt(context, () async {
        final ratio = MediaQuery.devicePixelRatioOf(context).clamp(2.0, 3.0);
        final box = _picture.currentContext?.findRenderObject() as RenderRepaintBoundary?;
        if (box == null) return 'There is no report in this mail.';
        final image = await box.toImage(pixelRatio: ratio);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        final ok = await NativeBridge.shareImageBytes(
          png!.buffer.asUint8List(),
          filename: 'report_${widget.messageId}.png',
          caption: _subject,
        );
        return ok ? null : 'This phone could not share the picture.';
      });

  // --- Showing it ---

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _desk,
        builder: (context, _) {
          final mail = _mail;
          final draft = _desk.draftOf(_threadId);
          final writing = _desk.writing.contains(_threadId);
          return Scaffold(
            appBar: AppBar(
              actions: [
                IconButton(
                  tooltip: 'Later',
                  onPressed: mail == null ? null : _later,
                  icon: const Icon(Icons.schedule_rounded, size: 22),
                ),
                IconButton(
                  tooltip: 'Mark as read',
                  onPressed: mail == null ? null : _markRead,
                  icon: const Icon(Icons.check_rounded, size: 24),
                ),
                PopupMenuButton<VoidCallback>(
                  tooltip: 'More',
                  enabled: mail != null,
                  onSelected: (run) => run(),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: () => _copy(
                        mail!.whatsappText.isNotEmpty ? mail.whatsappText : mail.cleanBody,
                        'Copied. Paste it into WhatsApp.',
                      ),
                      child: const Text('Copy for WhatsApp'),
                    ),
                    if (mail!.statCards.isNotEmpty || mail.tables.isNotEmpty)
                      PopupMenuItem(value: _share, child: const Text('Share the report as a picture')),
                    PopupMenuItem(
                      value: () => showForward(context, widget.controller, widget.messageId),
                      child: const Text('Forward'),
                    ),
                    if (_threadId.isNotEmpty) ...[
                      PopupMenuItem(value: _watch, child: const Text('Tell me when someone answers')),
                      if (!widget.fromConversation)
                        PopupMenuItem(
                          value: () => ConversationScreen.open(
                            context,
                            widget.controller,
                            threadId: _threadId,
                            subject: _subject,
                            onAsk: (_) {},
                          ),
                          child: const Text('Open the conversation'),
                        ),
                    ],
                    PopupMenuItem(
                      value: () => showFixForm(
                        context,
                        widget.controller,
                        keywords: mail.entities.take(2).map((e) => e.value).join(', '),
                        title: mail.subject,
                      ),
                      child: const Text('Write down how it was fixed'),
                    ),
                    PopupMenuItem(value: () => _markRead(archive: true), child: const Text('Archive')),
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
                      padding: const EdgeInsets.only(bottom: 24),
                      children: [
                        Measure(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                            child: _contents(mail),
                          ),
                        ),
                        if (writing)
                          const Measure(
                            child: Padding(
                              padding: EdgeInsets.symmetric(horizontal: pageMargin),
                              child: WorkingLine(text: 'Reading the mail and its files, then writing…'),
                            ),
                          )
                        else if (draft != null)
                          Measure(
                            child: Padding(
                              key: _draftKey,
                              padding: const EdgeInsets.fromLTRB(pageMargin, 16, pageMargin, 0),
                              child: DraftCard(key: ValueKey(draft.id), desk: _desk, draft: draft, onGone: () {}),
                            ),
                          )
                        else if (_desk.failed[_threadId] != null)
                          Measure(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                              child: Notice(
                                icon: Icons.error_outline_rounded,
                                text: _desk.failed[_threadId]!,
                                action: 'Try again',
                                onAction: () => _desk.write(_threadId),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (mail != null && !writing)
                  Measure(
                    child: ReplyBar(
                      notes: _notes,
                      hint: draft != null
                          ? 'What should change?'
                          : _plan != null
                              ? 'What did you find?'
                              : 'Answer it: what must it say?',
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

  Widget _contents(MessageDetail? mail) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text.rich(
            TextSpan(children: [
              if (widget.urgent) TextSpan(text: 'Urgent  ', style: TextStyle(color: badOf(context))),
              TextSpan(text: _subject.isEmpty ? 'No subject' : _subject),
            ]),
            style: theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: 8),
        if (mail == null && _problem.isEmpty)
          const Placeholders(rows: 3, height: 110)
        else if (mail == null)
          Notice(icon: Icons.cloud_off_rounded, text: _problem, action: 'Try again', onAction: _load)
        else
          ..._parts(theme, mail),
      ],
    );
  }

  List<Widget> _parts(ThemeData theme, MessageDetail mail) {
    final quiet = theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.45);
    final answered = _thread?.teammateReplied;
    final before = _before;
    final owner = before?.likelyOwners.firstOrNull;
    final report = mail.statCards.isNotEmpty || mail.tables.isNotEmpty;
    final at = DateTime.tryParse(mail.receivedAt);
    final team = mail.suggestedEscalation;
    return [
      Text(
        [mail.from, if (at != null) agoInWords(at)].join(', '),
        style: quiet,
      ),
      if (answered != null && answered.replied) ...[
        const SizedBox(height: 16),
        Notice(
          icon: Icons.mark_email_read_outlined,
          text: '${answered.isSelf ? 'You' : answered.by} answered this ${agoInWords(answered.at)}.',
        ),
      ],
      if (before != null && before.hasDejaVu && before.headline.isNotEmpty) ...[
        const SizedBox(height: 12),
        Notice(
          icon: Icons.history_rounded,
          text: before.headline,
          action: owner == null || owner.ownerEmail.isEmpty ? null : 'Copy address',
          onAction: owner == null ? null : () => _copy(owner.ownerEmail, 'Copied the address of ${owner.ownerName}.'),
        ),
      ],
      const SizedBox(height: 20),
      if (report) ...[
        RepaintBoundary(
          key: _picture,
          child: ColoredBox(
            color: theme.scaffoldBackgroundColor,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, s) in mail.statCards.indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  _Figure(s),
                ],
                for (final t in mail.tables) _Figures(t),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.only(right: 12),
              minimumSize: const Size(48, 48),
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: () => setState(() => _wholeText = !_wholeText),
            icon: Icon(_wholeText ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, size: 20),
            label: Text(_wholeText ? 'Hide the mail itself' : 'Read the mail itself'),
          ),
        ),
      ],
      if (!report || _wholeText)
        SelectableText(
          mail.cleanBody.trim().isEmpty ? 'This mail has no text.' : mail.cleanBody.trim(),
          style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
        ),
      if (mail.attachments.isNotEmpty) ...[
        const SectionTitle('Files'),
        for (final f in mail.attachments)
          LinkRow(
            icon: fileIcon(f.filename),
            title: f.filename,
            detail: f.analysis?.summary,
            onTap: () =>
                showFile(context, api: widget.controller.api, messageId: widget.messageId, filename: f.filename),
          ),
      ],
      if (mail.entities.isNotEmpty) ...[
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            for (final e in mail.entities)
              ActionChip(
                tooltip: 'Copy',
                materialTapTargetSize: MaterialTapTargetSize.padded,
                label: Text(e.value),
                onPressed: () => _copy(e.value, 'Copied ${e.value}.'),
              ),
          ],
        ),
      ],
      if (mail.runbooks.isNotEmpty) ...[
        const SectionTitle('How you fixed it before'),
        for (final fix in mail.runbooks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(fix.title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                SelectableText(fix.steps, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
                if (fix.replyTemplate.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _notes.text = fix.replyTemplate),
                      child: const Text('Use it in the answer'),
                    ),
                  ),
              ],
            ),
          ),
      ],
      const SectionTitle('What to do'),
      if (_plan == null && !_planning)
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            OutlinedButton(style: quietButton(context), onPressed: _solve, child: const Text('Help me solve it')),
            if (team != null && team.email.isNotEmpty)
              OutlinedButton(
                style: quietButton(context),
                onPressed: () => _escalate(team),
                child: Text('Pass it to ${team.teamName}'),
              ),
            if (team != null && team.whatsappMessage.isNotEmpty)
              OutlinedButton(
                style: quietButton(context),
                onPressed: () => _copy(
                  team.whatsappMessage,
                  team.whatsappGroup.isEmpty ? 'Copied. Paste it into WhatsApp.' : 'Copied for ${team.whatsappGroup}.',
                ),
                child: const Text('Copy for their WhatsApp'),
              ),
          ],
        )
      else if (_plan == null)
        const WorkingLine(text: 'Looking at the mail, your notes and what helped before…')
      else
        _Plan(plan: _plan!, working: _planning, onTick: _tick, onCopy: _copy, onAgain: () => _solve(again: true)),
      if (mail.similarHistory.isNotEmpty) ...[
        const SectionTitle('Like this one'),
        for (final m in mail.similarHistory.take(5))
          LinkRow(
            title: m.subject,
            detail: [agoInWords(m.processedAt), if (m.summary.isNotEmpty) m.summary].join(': '),
            onTap: () => MailPage.open(context, widget.controller, m.messageId, subject: m.subject),
          ),
      ],
    ];
  }
}

/// One figure of a report.
class _Figure extends StatelessWidget {
  final StatCardItem item;

  const _Figure(this.item);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = switch (item.tone) {
      'bad' => badOf(context),
      'good' => goodOf(context),
      _ => theme.colorScheme.onSurface,
    };
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(sentenceCase(item.label), style: theme.textTheme.bodyLarge),
                  if (item.sub.isNotEmpty) Text(item.sub, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              flex: 2,
              child: Text(
                item.value,
                textAlign: TextAlign.end,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A table of a report. It scrolls sideways when it is wider than the screen.
class _Figures extends StatelessWidget {
  final ReportTableData table;

  const _Figures(this.table);

  static final _number = RegExp(r'^[-+]?[\d.,]+\s*%?$');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final columns = [table.headers.length, for (final r in table.rows) r.length].reduce((a, b) => a > b ? a : b);
    if (columns == 0) return const SizedBox.shrink();
    bool numeric(int c) {
      final cells = [for (final r in table.rows) if (c < r.length && r[c].trim().isNotEmpty) r[c].trim()];
      return cells.isNotEmpty && cells.every(_number.hasMatch);
    }

    final right = [for (var c = 0; c < columns; c++) numeric(c)];
    TableRow row(List<String> cells, TextStyle? style, {bool line = true}) => TableRow(
          decoration: line ? BoxDecoration(border: Border(top: BorderSide(color: theme.dividerColor))) : null,
          children: [
            for (var c = 0; c < columns; c++)
              Padding(
                padding: EdgeInsets.fromLTRB(c == 0 ? 0 : 14, 9, 0, 9),
                child: Text(
                  c < cells.length ? cells[c] : '',
                  textAlign: right[c] ? TextAlign.end : TextAlign.start,
                  style: style,
                ),
              ),
          ],
        );
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (table.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(sentenceCase(table.title), style: theme.textTheme.titleMedium),
            ),
          LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth),
                child: Table(
                  defaultColumnWidth: const IntrinsicColumnWidth(flex: 1),
                  children: [
                    if (table.headers.isNotEmpty)
                      row([for (final h in table.headers) sentenceCase(h)], theme.textTheme.bodySmall, line: false),
                    for (final r in table.rows)
                      row(
                        r,
                        theme.textTheme.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the mail asks for, why it may have happened and the steps to take.
class _Plan extends StatelessWidget {
  final ActionPlaybook plan;
  final bool working;
  final void Function(PlaybookStep step, bool done) onTick;
  final void Function(String text, String said) onCopy;
  final VoidCallback onAgain;

  const _Plan({
    required this.plan,
    required this.working,
    required this.onTick,
    required this.onCopy,
    required this.onAgain,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quiet = theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.45);
    Widget heading(String t) => Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 6),
          child: Semantics(header: true, child: Text(t, style: theme.textTheme.titleMedium)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(plan.plainEnglishGoal, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
        if (plan.urgencyReason.isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 4), child: Text(plan.urgencyReason, style: quiet)),
        if (plan.steps.isNotEmpty) ...[
          heading('Steps'),
          for (final s in plan.steps)
            MergeSemantics(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => onTick(s, !s.done),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Checkbox(value: s.done, onChanged: (v) => onTick(s, v ?? false)),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                s.title,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: s.done ? mutedOf(context) : null,
                                  decoration: s.done ? TextDecoration.lineThrough : null,
                                ),
                              ),
                              if (!s.done && s.detail.isNotEmpty) Text(s.detail, style: quiet),
                              if (!s.done && s.whatToLookFor.isNotEmpty)
                                Text('Look for: ${s.whatToLookFor}', style: quiet),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        if (plan.likelyCauses.isNotEmpty) ...[
          heading('What may have caused it'),
          for (final c in plan.likelyCauses)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.likelihood == 'high' ? '${c.cause} (most likely)' : c.cause,
                    style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (c.why.isNotEmpty) Text(c.why, style: quiet),
                ],
              ),
            ),
        ],
        if (plan.safeCommands.isNotEmpty) ...[
          heading('Commands that only look'),
          for (final c in plan.safeCommands)
            LinkRow(
              title: c.label,
              detail: [c.command, if (c.meaning.isNotEmpty) c.meaning].join('\n'),
              onTap: () => onCopy(c.command, 'Copied the command.'),
              trailing: Icon(Icons.copy_rounded, size: 18, color: mutedOf(context)),
            ),
        ],
        if (plan.questionsForTeam.isNotEmpty) ...[
          heading('Ask the team'),
          for (final q in plan.questionsForTeam)
            LinkRow(
              title: q,
              onTap: () => onCopy(q, 'Copied the question.'),
              trailing: Icon(Icons.copy_rounded, size: 18, color: mutedOf(context)),
            ),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: working ? null : onAgain,
            child: Text(working ? 'Thinking again…' : 'Think again'),
          ),
        ),
      ],
    );
  }
}
