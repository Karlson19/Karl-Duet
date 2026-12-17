import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import 'calm.dart';

String _addressName(String address) {
  final named = RegExp(r'^\s*"?([^"<]+?)"?\s*<').firstMatch(address)?.group(1);
  return named ?? address.trim();
}

/// The exact reply, who gets it, and what Jarvis could not know. It leaves only when you press Send.
class DraftCard extends StatefulWidget {
  final MailDesk desk;
  final PendingActionItem draft;

  /// Name of the mail it answers, where the page doesn't already say it.
  final bool showSubject;

  /// After it was sent or thrown away.
  final VoidCallback? onGone;

  const DraftCard({super.key, required this.desk, required this.draft, this.showSubject = false, this.onGone});

  @override
  State<DraftCard> createState() => _DraftCardState();
}

class _DraftCardState extends State<DraftCard> {
  bool _whole = false;

  static const _long = 900;

  PendingActionItem get _d => widget.draft;

  Future<void> _send() async {
    final to = _addressName(_d.recipient);
    final ok = await attempt(context, () async {
      await widget.desk.send(_d);
      return 'Sent to $to.';
    });
    if (ok) widget.onGone?.call();
  }

  Future<void> _discard() async {
    final ok = await attempt(context, () async {
      await widget.desk.discard(_d);
      return _d.isDelayedAck ? 'Stopped. Nothing was sent.' : 'Thrown away. Nothing was sent.';
    });
    if (ok) widget.onGone?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = mutedOf(context);
    final gap = widget.desk.missing[_d.id] ?? '';
    final cc = _d.cc.split(',').map(_addressName).where((a) => a.isNotEmpty).toList();
    final sending = widget.desk.isSending(_d.id);
    final text = _d.draftBody.trim();
    final cut = !_whole && text.length > _long;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.colorScheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Reply to ${_addressName(_d.recipient)}', style: theme.textTheme.titleMedium),
          if (cc.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('Copy to ${cc.join(', ')}', style: theme.textTheme.bodySmall),
            ),
          if (widget.showSubject && _d.subject.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(_d.subject, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
            ),
          const SizedBox(height: 12),
          SelectableText(
            cut ? '${text.substring(0, _long).trimRight()}…' : text,
            style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15.5, height: 1.5),
          ),
          if (cut)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(48, 48)),
                onPressed: () => setState(() => _whole = true),
                child: const Text('Show all of it'),
              ),
            ),
          const SizedBox(height: 14),
          if (gap.isNotEmpty) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.edit_note_rounded, size: 20, color: theme.colorScheme.primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Only you know: $gap', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          if (_d.isDelayedAck) ...[_Countdown(until: _d.sendAfter!), const SizedBox(height: 10)],
          Row(
            children: [
              Expanded(
                child: gap.isEmpty
                    ? OfferButton(
                        text: sending ? 'Sending…' : (_d.isDelayedAck ? 'Send now' : 'Send'),
                        onPressed: sending ? null : _send,
                      )
                    : OfferButton(text: 'Fill it in', onPressed: sending ? null : _change),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  style: quietButton(context),
                  onPressed: sending
                      ? null
                      : _d.isDelayedAck
                          ? _discard
                          : gap.isEmpty
                              ? _change
                              : _send,
                  child: Text(
                    _d.isDelayedAck
                        ? 'Stop it'
                        : gap.isEmpty
                            ? 'Change'
                            : sending
                                ? 'Sending…'
                                : 'Send as it is',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (!_d.isDelayedAck)
                IconButton(
                  tooltip: 'Throw this reply away',
                  onPressed: sending ? null : _discard,
                  icon: Icon(Icons.delete_outline_rounded, size: 21, color: muted),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _change() => showCalmSheet<void>(
        context,
        title: 'Change the reply',
        builder: (context) => ChangeReply(desk: widget.desk, draftId: _d.id),
      );
}

class _Countdown extends StatefulWidget {
  final DateTime until;

  const _Countdown({required this.until});

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  late final Stream<void> _tick = Stream<void>.periodic(const Duration(seconds: 1));

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
        stream: _tick,
        builder: (context, _) {
          final left = widget.until.difference(DateTime.now()).inSeconds;
          final text = left <= 0
              ? 'Going out now'
              : 'Goes out by itself in ${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')} unless you stop it';
          return Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          );
        },
      );
}

/// Change a reply by hand, or say what should be different and let Jarvis do it.
class ChangeReply extends StatefulWidget {
  final MailDesk desk;
  final String draftId;

  const ChangeReply({super.key, required this.desk, required this.draftId});

  @override
  State<ChangeReply> createState() => _ChangeReplyState();
}

class _ChangeReplyState extends State<ChangeReply> {
  late final _words = TextEditingController(text: _draft?.draftBody ?? '');
  final _how = TextEditingController();
  bool _busy = false;
  String _problem = '';

  PendingActionItem? get _draft => widget.desk.drafts.where((d) => d.id == widget.draftId).firstOrNull;

  static const _ways = [
    ('Shorter', 'Make it much shorter.'),
    ('Warmer', 'Make it warmer and friendlier.'),
    ('More formal', 'Make it more formal.'),
    ('Simpler', 'Use simpler words and shorter sentences.'),
  ];

  @override
  void dispose() {
    _words.dispose();
    _how.dispose();
    super.dispose();
  }

  /// Your own edits are kept before Jarvis changes anything, so nothing typed is lost.
  Future<bool> _run(Future<void> Function(PendingActionItem draft) change) async {
    final draft = _draft;
    if (draft == null || _busy) return false;
    setState(() {
      _busy = true;
      _problem = '';
    });
    try {
      if (_words.text.trim() != draft.draftBody.trim() && _words.text.trim().isNotEmpty) {
        await widget.desk.setWords(draft, _words.text.trim());
      }
      await change(_draft ?? draft);
      if (mounted) _words.text = _draft?.draftBody ?? _words.text;
      return true;
    } catch (e) {
      _problem = plainError(e);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _tell(String how) async {
    if (how.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    if (await _run((d) => widget.desk.rewrite(d, how.trim()))) _how.clear();
  }

  Future<void> _keep() async {
    if (await _run((_) async {}) && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final gap = widget.desk.missing[widget.draftId] ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (gap.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('Only you know: $gap', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
          ),
        TextField(
          controller: _words,
          enabled: !_busy,
          minLines: 5,
          maxLines: 12,
          textCapitalization: TextCapitalization.sentences,
          style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15.5, height: 1.5),
          decoration: const InputDecoration(labelText: 'The reply', alignLabelWithHint: true),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final (name, how) in _ways)
              ActionChip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                shape: const StadiumBorder(),
                label: Text(name, style: const TextStyle(fontSize: 14)),
                onPressed: _busy ? null : () => _tell(how),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _how,
          enabled: !_busy,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.send,
          onSubmitted: _tell,
          decoration: InputDecoration(
            labelText: gap.isEmpty ? 'Or say what should change' : 'Tell Jarvis what you know',
            suffixIcon: IconButton(
              tooltip: 'Change it',
              onPressed: _busy ? null : () => _tell(_how.text),
              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (_busy)
          const WorkingLine(text: 'Changing the reply…')
        else if (_problem.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(_problem, style: theme.textTheme.bodyMedium?.copyWith(color: badOf(context))),
          )
        else
          const SizedBox(height: 8),
        OfferButton(text: 'Keep this reply', onPressed: _busy ? null : _keep),
      ],
    );
  }
}

/// The box under a mail: say what the answer must contain, and Jarvis writes it.
class ReplyBar extends StatelessWidget {
  final TextEditingController notes;
  final String hint;
  final String button;

  /// Nothing to do without words, as when changing a reply that is already there.
  final bool needsWords;
  final ValueChanged<String> onTell;

  const ReplyBar({
    super.key,
    required this.notes,
    required this.hint,
    required this.button,
    required this.needsWords,
    required this.onTell,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shape = OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: ValueListenableBuilder(
        valueListenable: notes,
        builder: (context, value, _) {
          final words = value.text.trim();
          final ready = words.isNotEmpty || !needsWords;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: notes,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => ready ? onTell(words) : null,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.35),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.35, color: mutedOf(context)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                    border: shape,
                    enabledBorder: shape,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OfferButton(text: button, onPressed: ready ? () => onTell(words) : null),
            ],
          );
        },
      ),
    );
  }
}

/// Sends a mail on to someone else, after the address is typed in.
Future<void> showForward(BuildContext context, AppController controller, String messageId) async {
  final sent = await showCalmSheet<(String, String)>(
    context,
    title: 'Forward this mail',
    builder: (_) => const _ForwardForm(),
  );
  if (sent == null || !context.mounted) return;
  final (address, words) = sent;
  await attempt(context, () async {
    await controller.api.forwardMessage(messageId, toEmail: address, note: words);
    return 'Forwarded to $address.';
  });
}

class _ForwardForm extends StatefulWidget {
  const _ForwardForm();

  @override
  State<_ForwardForm> createState() => _ForwardFormState();
}

class _ForwardFormState extends State<_ForwardForm> {
  final _to = TextEditingController(), _note = TextEditingController();

  @override
  void dispose() {
    _to.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _to,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            autofillHints: const [AutofillHints.email],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'To'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Your note (optional)', alignLabelWithHint: true),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: _to,
            builder: (context, _) => OfferButton(
              text: 'Forward',
              onPressed: _to.text.contains('@')
                  ? () => Navigator.of(context).pop((_to.text.trim(), _note.text.trim()))
                  : null,
            ),
          ),
        ],
      );
}
