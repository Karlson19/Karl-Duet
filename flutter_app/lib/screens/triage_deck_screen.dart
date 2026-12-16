import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/message_reader_sheet.dart';
import '../widgets/ops_widgets.dart';

Future<void> openSpeedTriageDeck(BuildContext context, AppController controller) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => SpeedTriageDeckScreen(controller: controller),
    ),
  );
}

/// One-Thumb "Speed Triage" Swipe Deck — clear 20 urgent/watch emails in 20 seconds.
/// Swipe Right = Quick Reply/Approve · Swipe Left = Mark Read & Archive · Swipe Up = What Next? / Snooze.
class SpeedTriageDeckScreen extends StatefulWidget {
  final AppController controller;

  const SpeedTriageDeckScreen({super.key, required this.controller});

  @override
  State<SpeedTriageDeckScreen> createState() => _SpeedTriageDeckScreenState();
}

class _SpeedTriageDeckScreenState extends State<SpeedTriageDeckScreen> {
  List<TriageDeckCard> _cards = const [];
  int _index = 0;
  bool _loading = true;
  bool _busy = false;
  Offset _dragOffset = Offset.zero;
  int _clearedCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final items = await widget.controller.api.getTriageDeck(limit: 25);
      if (mounted) {
        setState(() {
          _cards = items;
          _index = 0;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Deck load error: $e')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  TriageDeckCard? get _current => _index < _cards.length ? _cards[_index] : null;

  void _advance() {
    setState(() {
      _index++;
      _clearedCount++;
      _dragOffset = Offset.zero;
    });
  }

  Future<void> _archiveCurrent() async {
    final card = _current;
    if (card == null || _busy) return;
    HapticFeedback.lightImpact();
    final archivedIdx = _index;
    _advance();
    try {
      await widget.controller.api.quickMarkRead(card.messageId, archive: true);
      if (card.commitmentId.isNotEmpty) {
        await widget.controller.markCommitmentDone(card.commitmentId);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Archived "${card.subject.length > 40 ? '${card.subject.substring(0, 40)}…' : card.subject}"'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              if (mounted) {
                setState(() {
                  _index = archivedIdx;
                  if (_clearedCount > 0) _clearedCount--;
                });
              }
            },
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Archive error: $e')));
      }
    }
  }

  Future<void> _snoozeCurrent() async {
    final card = _current;
    if (card == null || _busy) return;
    HapticFeedback.selectionClick();
    _advance();
    try {
      await widget.controller.api.quickSnooze(
        card.messageId,
        minutes: 30,
        subject: card.subject,
        sender: card.sender,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Snoozed for 30m.')),
        );
      }
    } catch (_) {}
  }

  Future<void> _openPlaybookOrReader() async {
    final card = _current;
    if (card == null) return;
    HapticFeedback.mediumImpact();
    await showMessageReaderSheet(
      context,
      controller: widget.controller,
      messageId: card.messageId,
      fallbackSubject: card.subject,
      category: card.category,
    );
  }

  Future<void> _quickReplyCurrent() async {
    final card = _current;
    if (card == null || _busy) return;
    HapticFeedback.mediumImpact();
    setState(() => _busy = true);
    String replyText = card.suggestedReply;
    try {
      if (replyText.isEmpty) {
        final opts = await widget.controller.api.getGhostDrafts(card.messageId);
        if (opts.isNotEmpty) replyText = opts.first.body;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);

    final ctrl = TextEditingController(
      text: replyText.isNotEmpty
          ? replyText
          : 'Noted — checking ${card.subject} now and will update shortly.',
    );
    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('1-Tap Speed Reply'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                card.subject,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(labelText: 'Reply (Your Writing DNA)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          OutlinedButton(
            onPressed: () async {
              await widget.controller.api.sendOrDraftDirectReply(
                card.messageId,
                bodyText: ctrl.text.trim(),
                mode: 'draft',
              );
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('Save Draft'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await widget.controller.api.sendOrDraftDirectReply(
                card.messageId,
                bodyText: ctrl.text.trim(),
                mode: 'send',
              );
              if (card.commitmentId.isNotEmpty) {
                await widget.controller.markCommitmentDone(card.commitmentId);
              }
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            icon: const Icon(Icons.send_rounded, size: 15),
            label: const Text('Send'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (sent == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reply sent / saved — moving to next card!')),
      );
      _advance();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final surfCol = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;
    final card = _current;

    final dx = _dragOffset.dx;
    final dy = _dragOffset.dy;
    Color? swipeHintColor;
    String swipeHintText = '';
    if (dx > 40) {
      swipeHintColor = OpsColors.healthy;
      swipeHintText = 'QUICK REPLY →';
    } else if (dx < -40) {
      swipeHintColor = OpsColors.fyi;
      swipeHintText = '← MARK READ & ARCHIVE';
    } else if (dy < -40) {
      swipeHintColor = OpsColors.accent;
      swipeHintText = '↑ WHAT NEXT? PLAYBOOK';
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Icon(Icons.bolt_rounded, size: 18, color: OpsColors.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                card != null
                    ? 'Speed Triage (${_index + 1}/${_cards.length})'
                    : 'Speed Triage',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Reload Deck',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _load,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : card == null
                  ? Center(
                      child: EmptyOpsState(
                        icon: Icons.verified_rounded,
                        title: _clearedCount > 0
                            ? 'Cleared $_clearedCount cards!'
                            : 'Deck is completely clear',
                        subtitle:
                            'Zero actionable VIP, Act Now, Watch, or Owed Reply cards left in your queue.',
                        action: FilledButton.icon(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.check_rounded, size: 16),
                          label: const Text('Back to Radar'),
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        // Gesture Hint Strip
                        const Text(
                          '← Archive   ·   ↑ What Next?   ·   Quick Reply →',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
                            color: OpsColors.fyi,
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Main Draggable Card
                        Expanded(
                          child: GestureDetector(
                            onPanUpdate: (d) => setState(() => _dragOffset += d.delta),
                            onPanEnd: (_) {
                              if (_dragOffset.dx > 95) {
                                setState(() => _dragOffset = Offset.zero);
                                _quickReplyCurrent();
                              } else if (_dragOffset.dx < -95) {
                                _archiveCurrent();
                              } else if (_dragOffset.dy < -95) {
                                setState(() => _dragOffset = Offset.zero);
                                _openPlaybookOrReader();
                              } else {
                                setState(() => _dragOffset = Offset.zero);
                              }
                            },
                            child: AnimatedContainer(
                              duration: _dragOffset == Offset.zero
                                  ? const Duration(milliseconds: 220)
                                  : Duration.zero,
                              transform: Matrix4.identity()
                                ..translateByDouble(_dragOffset.dx, _dragOffset.dy * 0.45, 0, 1)
                                ..rotateZ((_dragOffset.dx / 380).clamp(-0.18, 0.18)),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(18),
                                decoration: BoxDecoration(
                                  color: surfCol,
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: swipeHintColor ??
                                        OpsColors.forCategory(card.category).withValues(alpha: 0.55),
                                    width: swipeHintColor != null ? 2 : 1.2,
                                  ),
                                ),
                                child: SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      if (swipeHintText.isNotEmpty) ...[
                                        Align(
                                          alignment: Alignment.center,
                                          child: SignalBadge(
                                            label: swipeHintText,
                                            color: swipeHintColor!,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                      ],
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        alignment: WrapAlignment.spaceBetween,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          SignalBadge(
                                            label: card.badge,
                                            color: OpsColors.forCategory(card.category),
                                          ),
                                          Text(
                                            formatRelativeTime(card.processedAt),
                                            style: const TextStyle(
                                              fontFamily: 'monospace',
                                              fontSize: 11,
                                              color: OpsColors.fyi,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 14),
                                      Text(
                                        card.subject,
                                        style: theme.textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 18,
                                          height: 1.25,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        card.sender,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11.5,
                                          color: OpsColors.fyi,
                                        ),
                                      ),
                                      if (card.ownerHint.isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        SignalBadge(
                                          label: 'USUALLY: ${card.ownerHint.toUpperCase()}',
                                          color: OpsColors.accent,
                                        ),
                                      ],
                                      const SizedBox(height: 14),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(13),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? OpsColors.surfaceElevatedDark
                                              : OpsColors.surfaceElevatedLight,
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(color: borderCol),
                                        ),
                                        child: Text(
                                          card.summary.isNotEmpty
                                              ? card.summary
                                              : 'Tap "What Next?" to inspect full email, attachments & investigation steps.',
                                          style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                                        ),
                                      ),
                                      if (card.suggestedReply.isNotEmpty) ...[
                                        const SizedBox(height: 14),
                                        const Text(
                                          'PRE-WARMED GHOST REPLY (SWIPE RIGHT)',
                                          style: TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: OpsColors.healthy,
                                          ),
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          '"${card.suggestedReply}"',
                                          style: theme.textTheme.bodySmall?.copyWith(
                                            fontStyle: FontStyle.italic,
                                            height: 1.4,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 14),

                        // Crisp One-Thumb Bottom Action Buttons
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _archiveCurrent,
                              icon: const Icon(Icons.archive_outlined, size: 16),
                              label: const Text('Archive'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _snoozeCurrent,
                              icon: const Icon(Icons.snooze_rounded, size: 16),
                              label: const Text('30m'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _openPlaybookOrReader,
                              icon: const Icon(Icons.explore_rounded, size: 16, color: OpsColors.accent),
                              label: const Text('What Next?'),
                            ),
                            FilledButton.icon(
                              onPressed: _busy ? null : _quickReplyCurrent,
                              icon: _busy
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 1.8),
                                    )
                                  : const Icon(Icons.send_rounded, size: 15),
                              label: const Text('Reply'),
                            ),
                          ],
                        ),
                      ],
                    ),
        ),
      ),
    );
  }
}
