import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/message_reader_sheet.dart';
import '../widgets/ops_widgets.dart';

class QueueScreen extends StatefulWidget {
  final AppController controller;

  const QueueScreen({super.key, required this.controller});

  @override
  State<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<QueueScreen> {
  final Set<String> _busyIds = {};

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _exec(String id, Future<String> Function() fn) async {
    setState(() => _busyIds.add(id));
    try {
      final msg = await fn();
      _snack(msg);
    } catch (e) {
      _snack('Error: $e');
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _openReviseSheet(PendingActionItem item) async {
    final ctrl = TextEditingController();
    var directMode = false;
    final quickPrompts = const [
      'Make it shorter',
      'Mention I will check right after standup',
      'Keep it very formal (Well noted Sir)',
      'Confirm I am checking the Kannel logs now',
    ];

    final instruction = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.auto_fix_high_rounded, color: OpsColors.vip),
                    const SizedBox(width: 8),
                    Text(
                      'Revise Reply Draft',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('AI Instruction'), icon: Icon(Icons.auto_awesome, size: 16)),
                    ButtonSegment(value: true, label: Text('Direct Exact Text'), icon: Icon(Icons.edit_note_rounded, size: 16)),
                  ],
                  selected: {directMode},
                  onSelectionChanged: (sel) {
                    setSheetState(() {
                      directMode = sel.first;
                      if (directMode && ctrl.text.isEmpty) {
                        ctrl.text = item.draftBody;
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                if (!directMode) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final q in quickPrompts)
                        ActionChip(
                          label: Text(q, style: const TextStyle(fontSize: 12)),
                          onPressed: () => setSheetState(() => ctrl.text = q),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: ctrl,
                  maxLines: 3,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: directMode
                        ? 'Write the exact reply to save into Gmail Drafts…'
                        : 'Tell the AI how to tweak the draft…',
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      final txt = ctrl.text.trim();
                      if (txt.isEmpty) return;
                      Navigator.of(ctx).pop(directMode ? 'raw: $txt' : txt);
                    },
                    icon: const Icon(Icons.check_rounded),
                    label: Text(directMode ? 'Save Exact Draft' : 'Regenerate Draft with AI'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    ctrl.dispose();

    if (instruction != null && instruction.isNotEmpty) {
      await _exec(item.id, () => widget.controller.reviseAction(item.id, instruction));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = widget.controller.pending;
    final followups = widget.controller.followups;

    return RefreshIndicator(
      onRefresh: () => widget.controller.refreshAll(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Approvals & Countdowns (${pending.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => _exec(
                  'sim',
                  () => widget.controller.createDemoVipCard(delayed: true),
                ),
                icon: const Icon(Icons.science_outlined, size: 17),
                label: const Text('Test Card'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (pending.isEmpty)
            Card(
              child: EmptyOpsState(
                icon: Icons.verified_rounded,
                title: 'Approval queue is clear',
                subtitle:
                    'Queued VIP auto-acks and drafted replies for boss/client escalations appear here with live countdowns and 1-tap AI revision.',
                action: OutlinedButton.icon(
                  onPressed: () => _exec(
                    'sim',
                    () => widget.controller.createDemoVipCard(delayed: true),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Simulate VIP Countdown Card'),
                ),
              ),
            )
          else
            for (final item in pending) ...[
              _PendingCard(
                item: item,
                busy: _busyIds.contains(item.id),
                onReadEmail: () => showMessageReaderSheet(
                  context,
                  api: widget.controller.api,
                  messageId: item.messageId,
                  fallbackSubject: item.subject,
                  category: item.isDelayedAck ? 'vip' : 'human',
                ),
                onSend: () => _exec(item.id, () => widget.controller.sendAction(item.id)),
                onCancel: () => _exec(item.id, () => widget.controller.cancelAction(item.id)),
                onRevise: () => _openReviseSheet(item),
                onDiscard: () => _exec(item.id, () => widget.controller.discardAction(item.id)),
              ),
              const SizedBox(height: 12),
            ],

          const SizedBox(height: 22),
          Row(
            children: [
              const Icon(Icons.alarm_rounded, size: 19, color: OpsColors.watch),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Awaiting Your Real Follow-Up (${followups.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (followups.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'No open follow-ups. Whenever Karl Duet auto-acks a VIP email, it tracks the thread here until you send your actual investigation update.',
                ),
              ),
            )
          else
            for (final fu in followups) ...[
              _FollowUpCard(
                item: fu,
                busy: _busyIds.contains(fu.id),
                onDone: () => _exec(fu.id, () => widget.controller.markFollowupDone(fu.id)),
                onSnooze: () =>
                    _exec(fu.id, () => widget.controller.snoozeFollowup(fu.id, minutes: 60)),
              ),
              const SizedBox(height: 10),
            ],

          // Feature #3: Owed Replies & Commitment Radar (Auto-clears when you reply in Gmail)
          const SizedBox(height: 22),
          SectionKicker(
            title: 'Owed Replies & Mentions (${widget.controller.commitments.length})',
            trailing: TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => _exec('scan_cmt', widget.controller.scanCommitments),
              icon: const Icon(Icons.radar_rounded, size: 15),
              label: const Text('Scan Inbox'),
            ),
          ),
          const SizedBox(height: 8),
          if (widget.controller.commitments.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'No unanswered @mentions or promised updates. Tap "Scan Inbox" or wait for new human/VIP threads — Karl Duet automatically clears items the second you reply in Gmail.',
                  style: TextStyle(fontSize: 12.5, color: OpsColors.fyi),
                ),
              ),
            )
          else
            for (final cmt in widget.controller.commitments) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          SignalBadge(
                            label: cmt.kind.toUpperCase(),
                            color: cmt.kind == 'mention' ? OpsColors.actNow : OpsColors.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              cmt.dueHint,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 10.5,
                                color: OpsColors.fyi,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            formatRelativeTime(cmt.createdAt),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              color: OpsColors.fyi,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(cmt.subject, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                      const SizedBox(height: 3),
                      Text(
                        '"${cmt.excerpt}"',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: OpsColors.fyi),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => showMessageReaderSheet(
                              context,
                              controller: widget.controller,
                              messageId: cmt.messageId,
                              fallbackSubject: cmt.subject,
                              category: 'vip',
                            ),
                            icon: const Icon(Icons.reply_rounded, size: 15),
                            label: const Text('Reply'),
                          ),
                          TextButton(
                            onPressed: () =>
                                _exec(cmt.id, () => widget.controller.markCommitmentDone(cmt.id)),
                            child: const Text('Mark Done'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class _PendingCard extends StatelessWidget {
  final PendingActionItem item;
  final bool busy;
  final VoidCallback onReadEmail;
  final VoidCallback onSend;
  final VoidCallback onCancel;
  final VoidCallback onRevise;
  final VoidCallback onDiscard;

  const _PendingCard({
    required this.item,
    required this.busy,
    required this.onReadEmail,
    required this.onSend,
    required this.onCancel,
    required this.onRevise,
    required this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = item.isDelayedAck ? OpsColors.actNow : OpsColors.vip;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accent.withValues(alpha: 0.5), width: 1.2),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SignalBadge(
                  label: item.isDelayedAck ? 'VIP DELAYED ACK' : 'DRAFT APPROVAL',
                  color: accent,
                  icon: item.isDelayedAck ? Icons.timer_outlined : Icons.drafts_outlined,
                ),
                if (item.isSimulated)
                  const SignalBadge(label: 'SIMULATED', color: OpsColors.watch),
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: onReadEmail,
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('Read Email'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              item.subject,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 2),
            Text(
              'To: ${item.recipient} · ${item.ruleName}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              ),
            ),
            if (item.originalSummary.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                item.originalSummary,
                style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.scaffoldBackgroundColor,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.colorScheme.outline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'PROPOSED REPLY',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: accent,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    item.draftBody,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                  ),
                ],
              ),
            ),
            if (item.isDelayedAck) ...[
              const SizedBox(height: 12),
              CountdownProgressBar(sendAfter: item.sendAfter!, createdAt: item.createdAt),
            ],
            const SizedBox(height: 14),
            if (busy)
              const LinearProgressIndicator()
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: onSend,
                    icon: const Icon(Icons.send_rounded, size: 17),
                    label: Text(item.isDelayedAck ? 'Send Now' : 'Send Reply'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: onRevise,
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 17),
                    label: const Text('AI Revise'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onCancel,
                    icon: Icon(
                      item.isDelayedAck ? Icons.cancel_outlined : Icons.bookmark_border_rounded,
                      size: 17,
                    ),
                    label: Text(item.isDelayedAck ? 'Cancel Auto-Ack' : 'Keep Draft'),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: OpsColors.actNow),
                    onPressed: onDiscard,
                    icon: const Icon(Icons.delete_outline_rounded, size: 17),
                    label: const Text('Discard'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _FollowUpCard extends StatelessWidget {
  final FollowUpEntry item;
  final bool busy;
  final VoidCallback onDone;
  final VoidCallback onSnooze;

  const _FollowUpCard({
    required this.item,
    required this.busy,
    required this.onDone,
    required this.onSnooze,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SignalBadge(
                  label: item.status == 'reminded' ? 'NUDGED' : 'AWAITING UPDATE',
                  color: item.status == 'reminded' ? OpsColors.actNow : OpsColors.watch,
                ),
                Text(
                  'Acked ${formatRelativeTime(item.ackedAt)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(item.subject,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            Text(item.recipient,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                )),
            if (item.summary.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(item.summary, style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 10),
            if (busy)
              const LinearProgressIndicator()
            else
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: onDone,
                    icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
                    label: const Text('Mark Done'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onSnooze,
                    icon: const Icon(Icons.snooze_rounded, size: 17),
                    label: const Text('Snooze 1h'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
