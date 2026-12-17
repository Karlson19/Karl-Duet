import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/mail_models.dart';
import '../models/models.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import '../widgets/calm.dart';
import 'conversation_screen.dart';
import 'review_screen.dart';

/// Mail by who has to do something, not by folder.
class MailScreen extends StatefulWidget {
  final AppController controller;
  final ValueChanged<String> onAsk;
  final VoidCallback onMachineMail;

  const MailScreen({super.key, required this.controller, required this.onAsk, required this.onMachineMail});

  @override
  State<MailScreen> createState() => _MailScreenState();
}

class _MailScreenState extends State<MailScreen> {
  String _view = 'yours';
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _typing;

  MailDesk get _desk => widget.controller.desk;
  bool get _searching => _search.text.trim().isNotEmpty;

  @override
  void dispose() {
    _typing?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _pick(String view) {
    setState(() => _view = view);
    _desk.loadList(view);
  }

  void _typed(String text) {
    setState(() {});
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 450), () => _desk.find(text));
  }

  void _stopSearch() {
    _typing?.cancel();
    _search.clear();
    _searchFocus.unfocus();
    setState(() {});
    _desk.find('');
  }

  void _open(String threadId, String subject) =>
      ConversationScreen.open(context, widget.controller, threadId: threadId, subject: subject, onAsk: widget.onAsk);

  /// Returns whether the row may leave; it comes back with Undo.
  Future<bool> _clear(ConversationRow row, {required bool later}) async {
    final id = 'mail:${row.threadId}';
    final hours = later ? await askWhenLater(context) : 0.0;
    if (hours == null) return false;
    HapticFeedback.mediumImpact();
    try {
      final undo = later ? await _desk.later(id, hours) : await _desk.done(id);
      if (mounted) say(context, later ? 'Put away until later.' : 'Done.', undo: undo);
    } catch (e) {
      if (mounted) say(context, plainError(e));
    }
    return false; // the list itself takes it out
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _desk,
      builder: (context, _) {
        final n = _desk.counts;
        return Column(
          children: [
            Measure(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageMargin, 12, pageMargin, 8),
                child: TextField(
                  controller: _search,
                  focusNode: _searchFocus,
                  onChanged: _typed,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (t) {
                    _typing?.cancel();
                    _desk.find(t);
                  },
                  style: Theme.of(context).textTheme.bodyLarge,
                  decoration: searchField('Search all your mail', onClear: _searching ? _stopSearch : null),
                ),
              ),
            ),
            if (!_searching)
              Measure(
                child: ViewChips<String>(
                  choices: [
                    ('yours', 'Needs you', n.yours),
                    ('clients', 'Clients waiting', n.clients),
                    ('waiting', 'Waiting on them', n.waiting),
                    ('all', 'Everything', 0),
                  ],
                  selected: _view,
                  onSelected: _pick,
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _desk.loadList(_searching ? 'all' : _view),
                child: ListView(
                  key: PageStorageKey(_searching ? 'search' : _view),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.only(top: 4, bottom: 24),
                  children: [Measure(child: _searching ? _found(context) : _list(context))],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _padded(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: pageMargin), child: child);

  Widget _list(BuildContext context) {
    final rows = _desk.rows(_view);
    final problem = _desk.listErrors[_view];
    if (!_desk.lists.containsKey(_view)) {
      return _padded(
        problem == null
            ? const Placeholders(rows: 6)
            : Nothing(
                title: 'Your mail is out of reach',
                detail: problem,
                action: OfferButton(text: 'Try again', onPressed: () => _desk.loadList(_view)),
              ),
      );
    }
    final batch = _desk.batch;
    final todo = _view == 'yours' ? _desk.unwritten.length : 0;
    final ready = _view == 'yours' ? _desk.drafts.length : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (batch != null && _view == 'yours')
          _padded(WorkingLine(
            text: 'Writing your replies: ${batch.done} of ${batch.total} ready',
            action: _desk.stopping ? null : 'Stop',
            onAction: _desk.stopWriting,
          ))
        else if (todo > 1 || ready > 0)
          _padded(Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (todo > 1)
                  OfferButton(icon: Icons.edit_rounded, text: 'Write all $todo replies', onPressed: _desk.writeAll),
                if (ready > 0)
                  OutlinedButton(
                    style: quietButton(context),
                    onPressed: () => ReviewScreen.open(context, widget.controller, onAsk: widget.onAsk),
                    child: Text(ready == 1 ? 'See the ready reply' : 'Go through the $ready ready'),
                  ),
              ],
            ),
          )),
        if (rows.isEmpty)
          _padded(Nothing(
            title: switch (_view) {
              'yours' => 'Nobody is waiting for you',
              'clients' => 'Every client has an answer',
              'waiting' => 'Nobody owes you an answer',
              _ => 'No mail yet',
            },
            detail: switch (_view) {
              'yours' => 'Mail your colleagues handle is under Everything.',
              'clients' => 'A client nobody has answered shows up here, with how long they have waited.',
              'waiting' => 'When you ask something and no answer comes, it shows up here.',
              _ => null,
            },
          )),
        for (final (i, r) in rows.indexed) ...[
          if (i > 0) _padded(const Divider(height: 1)),
          _row(r),
        ],
        if (_view == 'all')
          _padded(Column(
            children: [
              if (rows.isNotEmpty) const Divider(height: 1),
              LinkRow(
                icon: Icons.notifications_none_rounded,
                title: 'Alerts and reports by mail',
                detail: 'What servers and systems wrote, already sorted.',
                onTap: widget.onMachineMail,
              ),
            ],
          )),
      ],
    );
  }

  Widget _row(ConversationRow r) {
    final theme = Theme.of(context);
    Widget behind(IconData icon, String text, Alignment at) => Container(
          color: theme.colorScheme.surfaceContainerHighest,
          alignment: at,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [Icon(icon, size: 20), const SizedBox(width: 10), Text(text, style: theme.textTheme.titleSmall)],
          ),
        );
    final row = _ConversationTile(
      row: r,
      hasDraft: _desk.draftOf(r.threadId) != null,
      writing: _desk.writing.contains(r.threadId),
      onTap: () => _open(r.threadId, r.subject),
    );
    if (r.section == 'done') return row;
    return Dismissible(
      key: ValueKey(r.threadId),
      background: behind(Icons.check_rounded, 'Done', Alignment.centerLeft),
      secondaryBackground: behind(Icons.schedule_rounded, 'Later', Alignment.centerRight),
      confirmDismiss: (to) => _clear(r, later: to == DismissDirection.endToStart),
      child: row,
    );
  }

  Widget _found(BuildContext context) {
    final rows = _desk.rows('all');
    final gmail = _desk.gmail;
    final settled = !_desk.searching && _desk.search == _search.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_desk.search.isNotEmpty)
          for (final (i, r) in rows.indexed) ...[
            if (i > 0) _padded(const Divider(height: 1)),
            _ConversationTile(row: r, hasDraft: _desk.draftOf(r.threadId) != null, writing: false, onTap: () => _open(r.threadId, r.subject)),
          ],
        if (!settled) _padded(const WorkingLine(text: 'Looking through all of your Gmail…')),
        if (settled && gmail != null && gmail.isNotEmpty) ...[
          _padded(const SectionTitle('Older mail')),
          for (final g in gmail) _gmailRow(context, g),
        ],
        if (settled && rows.isEmpty && (gmail?.isEmpty ?? true))
          _padded(Nothing(
            title: 'Nothing found for “${_desk.search}”',
            detail: 'Try a name, a company, or a word from the mail.',
          )),
      ],
    );
  }

  Widget _gmailRow(BuildContext context, GmailSearchItem g) => _Tile(
        name: g.sender.split('<').first.replaceAll('"', '').trim(),
        at: ago(g.receivedAt),
        title: g.subject,
        text: g.snippet,
        onTap: () => ConversationScreen.open(
          context,
          widget.controller,
          threadId: g.threadId,
          subject: g.subject,
          onAsk: widget.onAsk,
        ),
      );
}

class _ConversationTile extends StatelessWidget {
  final ConversationRow row;
  final bool hasDraft;
  final bool writing;
  final VoidCallback onTap;

  const _ConversationTile({required this.row, required this.hasDraft, required this.writing, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final r = row;
    final waiting = r.section != 'done';
    return _Tile(
      name: r.client.isNotEmpty ? r.client : r.lastName,
      at: ago(waiting ? r.waitingSince ?? r.lastAt : r.lastAt),
      title: r.title.isNotEmpty && waiting ? r.title : r.subject,
      text: r.summary.isNotEmpty ? r.summary : r.lastText,
      urgent: r.actNow && waiting,
      note: writing
          ? 'Writing the reply…'
          : hasDraft
              ? 'Reply ready for your yes'
              : r.owner.isNotEmpty && (r.state == 'handled' || r.state == 'client_waiting')
                  ? (r.state == 'handled' ? '${r.owner} is on it' : '${r.owner} answered before')
                  : '',
      offer: hasDraft || writing,
      onTap: onTap,
    );
  }
}

class _Tile extends StatelessWidget {
  final String name;
  final String at;
  final String title;
  final String text;
  final String note;
  final bool offer;
  final bool urgent;
  final VoidCallback onTap;

  const _Tile({
    required this.name,
    required this.at,
    required this.title,
    required this.text,
    this.note = '',
    this.offer = false,
    this.urgent = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageMargin, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                ),
                const SizedBox(width: 12),
                Text(at, style: theme.textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ),
            const SizedBox(height: 2),
            Text.rich(
              TextSpan(children: [
                if (urgent) TextSpan(text: 'Urgent  ', style: TextStyle(color: badOf(context))),
                TextSpan(text: title),
              ]),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(fontSize: 16, height: 1.3),
            ),
            if (text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  text.replaceAll(RegExp(r'\s+'), ' '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.4),
                ),
              ),
            if (note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  note,
                  style: theme.textTheme.titleSmall?.copyWith(color: offer ? theme.colorScheme.primary : null),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
