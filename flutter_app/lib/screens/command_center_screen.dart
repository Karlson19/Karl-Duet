import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';
import 'triage_deck_screen.dart';

class CommandCenterScreen extends StatelessWidget {
  final AppController controller;
  final void Function(int tabIndex, {String? feedFilter}) onNavigate;

  const CommandCenterScreen({
    super.key,
    required this.controller,
    required this.onNavigate,
  });

  void _snack(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(BuildContext context, Future<String> Function() fn) async {
    HapticFeedback.lightImpact();
    try {
      final msg = await fn();
      if (context.mounted) _snack(context, msg);
    } catch (e) {
      if (context.mounted) _snack(context, 'Error: $e');
    }
  }

  Future<void> _openJarvisSheet(BuildContext context) async {
    controller.startJarvisMorningMode();
    await showModalBottomSheet<void>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => ListenableBuilder(
        listenable: controller,
        builder: (_, _) {
          final mood = controller.jarvisPhase == 'listening'
              ? AgentMood.urgent
              : controller.jarvisPhase == 'thinking'
                  ? AgentMood.thinking
                  : AgentMood.calm;
          return Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SignalBadge(label: 'JARVIS HANDS-FREE MODE', color: OpsColors.accent),
                const SizedBox(height: 20),
                AgentOrb(mood: mood, size: 84),
                const SizedBox(height: 16),
                Text(
                  controller.jarvisPhase.toUpperCase(),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.4,
                    color: OpsColors.accent,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  controller.jarvisSubtitle.isEmpty
                      ? 'Speaking live overnight briefing…'
                      : controller.jarvisSubtitle,
                  textAlign: TextAlign.center,
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Always-Active "Hey Jarvis" Wake Word',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  subtitle: Text(
                    controller.wakeWordEnabled
                        ? controller.wakeWordStatus
                        : 'Say "Hey Jarvis, is it gonna rain?" or "Jarvis, Ghana news" anytime.',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: controller.wakeWordEnabled,
                  onChanged: (v) async {
                    if (v) await controller.stopJarvisMode();
                    await controller.toggleWakeWord(v);
                  },
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: OpsColors.actNow,
                      side: const BorderSide(color: OpsColors.actNow),
                    ),
                    onPressed: () async {
                      await controller.stopJarvisMode();
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    icon: const Icon(Icons.stop_rounded),
                    label: const Text('Exit Hands-Free Mode'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    await controller.stopJarvisMode();
  }

  Future<void> _openCatchupSheet(BuildContext context) async {
    try {
      final cu = await controller.fetchCatchup(hours: 8);
      if (!context.mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.bolt_rounded, color: OpsColors.vip),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Catch Me Up in 30 Seconds',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Listen aloud',
                    icon: const Icon(Icons.volume_up_rounded),
                    onPressed: () => controller.speakMorningBriefing(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  SignalBadge(label: '${cu.vipCount} VIP', color: OpsColors.vip),
                  SignalBadge(label: '${cu.actNowCount} ACT NOW', color: OpsColors.actNow),
                  SignalBadge(label: '${cu.recoveredIncidents.length} RECOVERED', color: OpsColors.healthy),
                  SignalBadge(label: '${cu.fyiFiltered} NOISE FILTERED', color: OpsColors.fyi),
                ],
              ),
              const SizedBox(height: 14),
              if (cu.vipHighlights.isNotEmpty) ...[
                const Text('VIP / Boss Highlights',
                    style: TextStyle(fontWeight: FontWeight.w800, color: OpsColors.vip)),
                const SizedBox(height: 6),
                for (final v in cu.vipHighlights)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('• ${v['subject']} (${v['sender']})',
                        style: const TextStyle(fontSize: 13)),
                  ),
                const SizedBox(height: 10),
              ],
              if (cu.activeIncidents.isNotEmpty) ...[
                const Text('Still Active / Watch',
                    style: TextStyle(fontWeight: FontWeight.w800, color: OpsColors.actNow)),
                const SizedBox(height: 6),
                for (final inc in cu.activeIncidents)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('• ${inc.title} (×${inc.occurrenceCount})',
                        style: const TextStyle(fontSize: 13)),
                  ),
              ] else
                const Text('All quiet — no active incidents while you were away.',
                    style: TextStyle(color: OpsColors.healthy, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    onNavigate(1);
                  },
                  child: const Text('Open Live War-Room →'),
                ),
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) _snack(context, 'Catch-up error: $e');
    }
  }

  Future<void> _openMarkReadSheet(BuildContext context) async {
    final scope = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.done_all_rounded, color: OpsColors.healthy),
                const SizedBox(width: 8),
                Text(
                  'Clear Gmail Unread Count',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Uses fast Gmail batchModify so your inbox looks clean immediately.',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
            ),
            const SizedBox(height: 14),
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              leading: const Icon(Icons.mark_email_read_rounded, color: OpsColors.healthy),
              title: const Text('Mark All Inbox as Read',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Clears the Inbox unread badge down to 0 (keeps all emails)'),
              onTap: () => Navigator.of(ctx).pop('all_inbox'),
            ),
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              leading: const Icon(Icons.filter_alt_outlined, color: OpsColors.watch),
              title: const Text('Mark Only 3 NOC FYI & 2 NOC Watch Read',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Keeps 1 NOC Act now & human/boss emails unread'),
              onTap: () => Navigator.of(ctx).pop('fyi_and_watch'),
            ),
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              leading: const Icon(Icons.cleaning_services_outlined, color: OpsColors.human),
              title: const Text('Mark Every Unread Across All Labels',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Clears unread badges on every label & folder in Gmail'),
              onTap: () => Navigator.of(ctx).pop('all_unread'),
            ),
          ],
        ),
      ),
    );
    if (scope != null && context.mounted) {
      await _run(context, () => controller.markInboxRead(scope: scope));
    }
  }

  Future<void> _openCreateMissionDialog(BuildContext context) async {
    final ctrl = TextEditingController();
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Autonomous Watch Mission'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Give Karl Duet a standing goal in plain English — evaluated 24/7 on every email & 60s tick.',
              style: TextStyle(fontSize: 12.5, color: OpsColors.fyi),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Standing Mission',
                hintText: 'e.g. Watch GTBank for 4 hours; if delivery drops below 80% twice, fire Outage Storm',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final ex in const [
                  'Watch GTBank below 80% twice for 6 hours',
                  'Alert me if Gekpenya-s13 triggers again in 12 hours',
                  'Watch Blast job stalls for 8 hours',
                ])
                  ActionChip(
                    label: Text(ex, style: const TextStyle(fontSize: 10.5)),
                    onPressed: () => ctrl.text = ex,
                  ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () async {
              if (ctrl.text.trim().length < 4) return;
              await controller.createWatchMission(instruction: ctrl.text.trim());
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            icon: const Icon(Icons.radar_rounded, size: 16),
            label: const Text('Activate Watch'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (created == true && context.mounted) {
      _snack(context, 'Watch Mission active — monitoring 24/7!');
    }
  }

  Future<void> _openAddTaskDialog(BuildContext context) async {
    final ctrl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quick Brain Dump / Reminder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Type naturally — Karl Duet parses times like "in 30 minutes", "at 6 PM", "tomorrow 9 AM", or "tonight".',
              style: TextStyle(fontSize: 12, color: OpsColors.fyi),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Task or Reminder',
                hintText: 'e.g. Remind me at 6 PM to check Exness bot logs',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () async {
              if (ctrl.text.trim().length < 2) return;
              await controller.addPersonalTask(ctrl.text.trim());
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            icon: const Icon(Icons.alarm_add_rounded, size: 16),
            label: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == true && context.mounted) {
      _snack(context, 'Saved to Personal Tasks & Reminders!');
    }
  }

  Future<void> _openEodWrapupSheet(BuildContext context) async {
    try {
      final wrap = await controller.api.getEodWrapup();
      if (!context.mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SignalBadge(label: 'END-OF-DAY WRAP-UP', color: OpsColors.accent),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  wrap.dateLabel,
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).brightness == Brightness.dark
                        ? OpsColors.surfaceDark
                        : OpsColors.surfaceLight,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SelectableText(
                    wrap.whatsappText,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.45),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: wrap.whatsappText));
                      Navigator.of(ctx).pop();
                      _snack(context, 'Copied End-of-Day Wrap-Up!');
                    },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy Wrap-Up'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) _snack(context, 'Wrap-up error: $e');
    }
  }

  Future<void> _sendInterimSlaUpdate(BuildContext context, SlaRadarItem item) async {
    try {
      final res = await controller.api.draftSlaInterim(item.id);
      final draft = (res['reply_text'] ?? '').toString();
      if (!context.mounted) return;
      final ctrl = TextEditingController(text: draft);
      final sent = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Send Interim Update'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'To: ${item.person} (${item.minutesWaiting}m waiting)',
                  style: const TextStyle(fontSize: 12, color: OpsColors.fyi),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: ctrl,
                  minLines: 3,
                  maxLines: 5,
                  decoration: const InputDecoration(labelText: 'Interim Update (Your Voice)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: () async {
                if (item.messageId.isNotEmpty) {
                  await controller.api.sendOrDraftDirectReply(
                    item.messageId,
                    bodyText: ctrl.text.trim(),
                    mode: 'send',
                  );
                } else {
                  await Clipboard.setData(ClipboardData(text: ctrl.text.trim()));
                }
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              icon: const Icon(Icons.send_rounded, size: 15),
              label: Text(item.messageId.isNotEmpty ? 'Send Now' : 'Copy'),
            ),
          ],
        ),
      );
      ctrl.dispose();
      if (sent == true && context.mounted) {
        _snack(context, 'Interim update sent — SLA protected!');
        controller.refreshAll(silent: true);
      }
    } catch (e) {
      if (context.mounted) _snack(context, 'Interim draft error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = controller.status;
    final brief = controller.brief;
    final delayedAcks = controller.pending.where((p) => p.isDelayedAck).toList();

    return RefreshIndicator(
      onRefresh: () => controller.refreshAll(),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 780;
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
            children: [
              if (controller.errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Card(
                    color: OpsColors.actNow.withValues(alpha: 0.12),
                    child: ListTile(
                      leading: const Icon(Icons.wifi_off_rounded, color: OpsColors.actNow),
                      title: const Text('Backend connection issue',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(controller.errorMessage!),
                      trailing: TextButton(
                        onPressed: () => onNavigate(6),
                        child: const Text('Settings'),
                      ),
                    ),
                  ),
                ),

              // Live Hero Header
              _HeroStatusCard(
                controller: controller,
                status: st,
                onSync: () => _run(context, controller.triggerManualPoll),
                onMarkRead: () => _openMarkReadSheet(context),
              ),
              const SizedBox(height: 12),

              // Shift-Aware Autopilot Strip + 30s Catch-Up + Audio Brief
              const SectionKicker(title: 'Shift Autopilot'),
              const SizedBox(height: 8),
              GlassCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 4,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () async {
                            final ok = await controller.toggleWakeWord(!controller.wakeWordEnabled);
                            if (context.mounted) {
                              _snack(
                                context,
                                controller.wakeWordEnabled
                                    ? 'Always-Active "Hey Jarvis" ON — say "Hey Jarvis, Ghana news" or "is it gonna rain?"'
                                    : (ok
                                        ? 'Wake-Word paused.'
                                        : 'Wake-Word runs natively on your Galaxy A36 with Mic permission.'),
                              );
                            }
                          },
                          icon: Icon(
                            controller.wakeWordEnabled
                                ? Icons.hearing_rounded
                                : Icons.hearing_disabled_outlined,
                            size: 15,
                            color: controller.wakeWordEnabled ? OpsColors.healthy : OpsColors.accent,
                          ),
                          label: Text(
                            controller.wakeWordEnabled ? 'Hey Jarvis ON' : 'Hey Jarvis',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: controller.wakeWordEnabled ? FontWeight.w700 : null,
                              color: controller.wakeWordEnabled ? OpsColors.healthy : null,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _openJarvisSheet(context),
                          icon: const Icon(Icons.mic_rounded, size: 15, color: OpsColors.accent),
                          label: const Text('Jarvis', style: TextStyle(fontSize: 12.5)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _openCatchupSheet(context),
                          icon: const Icon(Icons.bolt_rounded, size: 15, color: OpsColors.fyi),
                          label: const Text('Catch-Up', style: TextStyle(fontSize: 12.5)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => openSpeedTriageDeck(context, controller),
                          icon: const Icon(Icons.style_rounded, size: 15, color: OpsColors.healthy),
                          label: const Text('Swipe Deck', style: TextStyle(fontSize: 12.5)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _openEodWrapupSheet(context),
                          icon: const Icon(Icons.nights_stay_outlined, size: 15, color: OpsColors.fyi),
                          label: const Text('EOD', style: TextStyle(fontSize: 12.5)),
                        ),
                        SignalBadge(
                          label: (st?.shiftMode ?? 'on_shift').replaceAll('_', ' ').toUpperCase(),
                          color: (st?.shiftMode ?? 'on_shift') == 'on_shift'
                              ? OpsColors.healthy
                              : OpsColors.watch,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final (mode, lbl, col) in const [
                            ('on_shift', 'On-Shift', OpsColors.healthy),
                            ('night_watch', 'Night Watch', OpsColors.accent),
                            ('off_shift', 'Off-Shift', OpsColors.watch),
                            ('pto', 'PTO', OpsColors.actNow),
                          ])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                showCheckmark: false,
                                selected: (st?.shiftMode ?? 'on_shift') == mode,
                                selectedColor: col.withValues(alpha: 0.16),
                                onSelected: (_) =>
                                    _run(context, () => controller.setShiftMode(mode)),
                                label: Text(
                                  lbl,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                    fontWeight: (st?.shiftMode ?? 'on_shift') == mode
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: (st?.shiftMode ?? 'on_shift') == mode ? col : null,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Feature #2: Predictive Early-Warning Strip (Slow-Bleed & Acceleration Spikes)
              if (controller.predictions.isNotEmpty) ...[
                SectionKicker(
                  title: 'Predictive Early Warnings (${controller.predictions.length})',
                  trailing: TextButton(
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: () => onNavigate(1),
                    child: const Text('War-Room →'),
                  ),
                ),
                const SizedBox(height: 6),
                for (final w in controller.predictions.take(2))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: GlassCard(
                      accentBorder: w.severity == 'high' ? OpsColors.actNow : OpsColors.watch,
                      padding: const EdgeInsets.all(12),
                      onTap: () => onNavigate(1),
                      child: Row(
                        children: [
                          SignalBadge(
                            label: w.metric.isNotEmpty ? w.metric : w.kind.toUpperCase(),
                            color: w.severity == 'high' ? OpsColors.actNow : OpsColors.watch,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(w.title,
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                    overflow: TextOverflow.ellipsis),
                                Text(w.detail,
                                    style: const TextStyle(fontSize: 11.5, color: OpsColors.fyi),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
              ],

              const SectionKicker(title: 'Live Telemetry'),
              const SizedBox(height: 8),

              // Active VIP Countdown Alert Banner (if any delayed ack is ticking)
              for (final act in delayedAcks) ...[
                _UrgentCountdownBanner(
                  action: act,
                  onCancel: () => _run(context, () => controller.cancelAction(act.id)),
                  onSendNow: () => _run(context, () => controller.sendAction(act.id)),
                  onOpenQueue: () => onNavigate(4),
                ),
                const SizedBox(height: 14),
              ],

              // KPI Bento Grid
              GridView(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: isWide ? 4 : 2,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 144,
                ),
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  StaggeredReveal(
                    index: 0,
                    child: KpiBentoCard(
                      title: '1 NOC ACT NOW',
                      numericValue: st?.metric('noc_act_now') ?? 0,
                      subtitle: '${st?.activeIncidentCount ?? 0} active in War-Room',
                      icon: Icons.warning_amber_rounded,
                      accent: OpsColors.actNow,
                      onTap: () => onNavigate(1),
                    ),
                  ),
                  StaggeredReveal(
                    index: 1,
                    child: KpiBentoCard(
                      title: '2 NOC WATCH',
                      numericValue: st?.metric('noc_watch') ?? 0,
                      subtitle: 'Deduped anomalies',
                      icon: Icons.visibility_rounded,
                      accent: OpsColors.watch,
                      onTap: () => onNavigate(3, feedFilter: 'noc_watch'),
                    ),
                  ),
                  StaggeredReveal(
                    index: 2,
                    child: KpiBentoCard(
                      title: 'QUEUE & FOLLOW-UPS',
                      numericValue: controller.pending.length + controller.followups.length,
                      subtitle:
                          '${controller.pending.length} drafts · ${controller.followups.length} follow-ups',
                      icon: Icons.bolt_rounded,
                      accent: OpsColors.vip,
                      onTap: () => onNavigate(4),
                    ),
                  ),
                  StaggeredReveal(
                    index: 3,
                    child: KpiBentoCard(
                      title: 'ZERO-TOKEN FYI',
                      numericValue: st?.metric('noc_fyi') ?? 0,
                      subtitle: '${st?.metric('llm_calls') ?? 0} LLM calls today',
                      icon: Icons.shield_outlined,
                      accent: OpsColors.healthy,
                      onTap: () => onNavigate(3, feedFilter: 'noc_fyi'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Controls + Morning Brief (side-by-side on desktop, stacked on mobile)
              if (isWide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 5,
                      child: _LiveControlsCard(
                        status: st,
                        onToggleVip: (v) =>
                            _run(context, () => controller.updateToggles(vipAutoAckEnabled: v)),
                        onToggleArchive: (v) =>
                            _run(context, () => controller.updateToggles(autoArchiveFyi: v)),
                        onToggleMarkFyiRead: (v) =>
                            _run(context, () => controller.updateToggles(autoMarkFyiRead: v)),
                        onTogglePause: (v) => _run(context, () => controller.togglePaused(v)),
                        onToggleQuiet: (v) => _run(context, () => controller.toggleWatchQuiet(v)),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 7,
                      child: _MorningBriefCard(brief: brief, onOpenFeed: () => onNavigate(3)),
                    ),
                  ],
                )
              else ...[
                _LiveControlsCard(
                  status: st,
                  onToggleVip: (v) =>
                      _run(context, () => controller.updateToggles(vipAutoAckEnabled: v)),
                  onToggleArchive: (v) =>
                      _run(context, () => controller.updateToggles(autoArchiveFyi: v)),
                  onToggleMarkFyiRead: (v) =>
                      _run(context, () => controller.updateToggles(autoMarkFyiRead: v)),
                  onTogglePause: (v) => _run(context, () => controller.togglePaused(v)),
                  onToggleQuiet: (v) => _run(context, () => controller.toggleWatchQuiet(v)),
                ),
                const SizedBox(height: 14),
                _MorningBriefCard(brief: brief, onOpenFeed: () => onNavigate(3)),
              ],

              const SizedBox(height: 16),

              // v4.0: 06:45 AM 'Beat the Boss' Pre-Shift Card
              if (controller.preShiftBrief != null &&
                  controller.preShiftBrief!.proactiveBossUpdate.isNotEmpty) ...[
                _PreShiftBriefCard(
                  brief: controller.preShiftBrief!,
                  onCopyBoss: () {
                    HapticFeedback.mediumImpact();
                    Clipboard.setData(
                      ClipboardData(text: controller.preShiftBrief!.proactiveBossUpdate),
                    );
                    _snack(context, 'Copied 07:00 Proactive Boss Update — ready to send!');
                  },
                  onCopyWhatsApp: () {
                    HapticFeedback.lightImpact();
                    Clipboard.setData(
                      ClipboardData(text: controller.preShiftBrief!.proactiveWhatsapp),
                    );
                    _snack(context, 'Copied Pre-Shift WhatsApp Summary!');
                  },
                ),
                const SizedBox(height: 14),
              ],

              // v4.0: Autonomous Watch Missions ('Watch X while I sleep')
              _WatchMissionsCard(
                missions: controller.missions,
                onCreate: () => _openCreateMissionDialog(context),
                onCancel: (id) async {
                  await controller.cancelWatchMission(id);
                  if (context.mounted) _snack(context, 'Watch Mission cancelled.');
                },
              ),

              const SizedBox(height: 14),

              // v5.0: 'Don't Get Called Out' Boss SLA & Silence Radar
              if (controller.slaRadar != null) ...[
                _SlaRadarCard(
                  radar: controller.slaRadar!,
                  onInterim: (item) => _sendInterimSlaUpdate(context, item),
                ),
                const SizedBox(height: 14),
              ],

              // v5.0: Personal Brain Dump & Timed Reminders ('Life + Work Jarvis')
              _PersonalTasksCard(
                tasks: controller.personalTasks,
                onAdd: () => _openAddTaskDialog(context),
                onComplete: (id) async {
                  await controller.completePersonalTask(id);
                  if (context.mounted) _snack(context, 'Task completed!');
                },
                onDelete: (id) => controller.deletePersonalTask(id),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SlaRadarCard extends StatelessWidget {
  final SlaRadarData radar;
  final ValueChanged<SlaRadarItem> onInterim;

  const _SlaRadarCard({required this.radar, required this.onInterim});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = radar.overallStatus == 'red'
        ? OpsColors.actNow
        : (radar.overallStatus == 'amber' ? OpsColors.watch : OpsColors.healthy);
    final statusLabel = radar.overallStatus == 'red'
        ? '${radar.criticalCount} AT RISK'
        : (radar.overallStatus == 'amber' ? '${radar.elevatedCount} WATCH' : 'ALL CLEAR');

    return GlassCard(
      accentBorder: radar.items.isNotEmpty ? statusColor.withValues(alpha: 0.5) : null,
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.shield_outlined, size: 18, color: statusColor),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Boss SLA & Silence Radar',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              SignalBadge(label: statusLabel, color: statusColor),
            ],
          ),
          const SizedBox(height: 6),
          if (radar.items.isEmpty)
            Text(
              'Zero unanswered boss follow-ups or @mentions at risk right now.',
              style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
            )
          else
            for (final it in radar.items.take(4))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SignalBadge(
                      label: '${it.minutesWaiting}M',
                      color: it.risk == 'critical'
                          ? OpsColors.actNow
                          : (it.risk == 'elevated' ? OpsColors.watch : OpsColors.healthy),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            it.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                          ),
                          Text(
                            '${it.person} · ${it.stageLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      onPressed: () => onInterim(it),
                      child: const Text('Update', style: TextStyle(fontSize: 11.5)),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _PersonalTasksCard extends StatelessWidget {
  final List<PersonalTaskItem> tasks;
  final VoidCallback onAdd;
  final ValueChanged<String> onComplete;
  final ValueChanged<String> onDelete;

  const _PersonalTasksCard({
    required this.tasks,
    required this.onAdd,
    required this.onComplete,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.task_alt_rounded, size: 18, color: OpsColors.healthy),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Personal Brain Dump & Reminders (${tasks.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: onAdd,
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('Remind', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (tasks.isEmpty)
            Text(
              'Tap Remind or tell Jarvis / Telegram "Remind me at 6 PM to check Exness logs" — pings you right on time.',
              style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
            )
          else
            for (final t in tasks.take(6))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.radio_button_unchecked_rounded,
                          size: 18, color: OpsColors.healthy),
                      onPressed: () => onComplete(t.id),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                          if (t.remindAt != null)
                            Text(
                              '⏰ ${t.remindAt!.toLocal().toString().substring(0, 16)} · ${t.category}',
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 10.5, color: OpsColors.fyi),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded, size: 16),
                      onPressed: () => onDelete(t.id),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _PreShiftBriefCard extends StatelessWidget {
  final PreShiftBrief brief;
  final VoidCallback onCopyBoss;
  final VoidCallback onCopyWhatsApp;

  const _PreShiftBriefCard({
    required this.brief,
    required this.onCopyBoss,
    required this.onCopyWhatsApp,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassCard(
      accentBorder: OpsColors.accent.withValues(alpha: 0.45),
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const SignalBadge(label: '06:45 BEAT THE BOSS', color: OpsColors.accent),
              Text(
                'Pre-Shift · ${brief.localLabel}',
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Overnight (10h): ${brief.overnightTotal} mails · ${brief.openIncidentsCount} open incidents · ${brief.openCommitmentsCount} owed replies',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: OpsColors.fyi),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.brightness == Brightness.dark
                  ? OpsColors.surfaceElevatedDark
                  : OpsColors.surfaceElevatedLight,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              brief.proactiveBossUpdate,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                onPressed: onCopyBoss,
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('Copy Boss Check-In'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: OpsColors.healthy,
                  side: BorderSide(color: OpsColors.healthy.withValues(alpha: 0.45)),
                ),
                onPressed: onCopyWhatsApp,
                icon: const Icon(Icons.chat_outlined, size: 15),
                label: const Text('Copy WhatsApp'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WatchMissionsCard extends StatelessWidget {
  final List<WatchMission> missions;
  final VoidCallback onCreate;
  final ValueChanged<String> onCancel;

  const _WatchMissionsCard({
    required this.missions,
    required this.onCreate,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = missions.where((m) => m.status == 'active' || m.status == 'triggered').toList();

    return GlassCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.radar_rounded, size: 18, color: OpsColors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Autonomous Watch Missions (${active.length})',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: onCreate,
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('Watch', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (active.isEmpty)
            Text(
              'Give Karl Duet standing goals like "Watch GTBank below 80% twice" or tap the Radar icon on any email thread.',
              style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
            )
          else
            for (final m in active.take(6))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SignalBadge(
                      label: m.status == 'triggered' ? 'TRIGGERED' : '${m.hitCount}/${m.minHits} ACTIVE',
                      color: m.status == 'triggered' ? OpsColors.actNow : OpsColors.healthy,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          if (m.lastMatchSummary.isNotEmpty)
                            Text(
                              m.lastMatchSummary,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
                            ),
                        ],
                      ),
                    ),
                    if (m.status == 'active')
                      IconButton(
                        tooltip: 'Cancel mission',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () => onCancel(m.id),
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _HeroStatusCard extends StatelessWidget {
  final AppController controller;
  final BotStatus? status;
  final VoidCallback onSync;
  final VoidCallback onMarkRead;

  const _HeroStatusCard({
    required this.controller,
    required this.status,
    required this.onSync,
    required this.onMarkRead,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasUrgent = controller.pending.any((p) => p.isDelayedAck);
    final mood = controller.isPolling
        ? AgentMood.thinking
        : hasUrgent
            ? AgentMood.urgent
            : (status?.paused == true ? AgentMood.paused : AgentMood.calm);

    return GlassCard(
      borderRadius: 22,
      accentBorder: hasUrgent ? OpsColors.actNow : OpsColors.vip,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              AgentOrb(mood: mood, size: 50),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        LivePulseDot(connected: controller.wsConnected),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            status?.userEmail.isNotEmpty == true
                                ? status!.userEmail
                                : 'Connecting to Karl Duet…',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      controller.wsConnected
                          ? 'Karl Duet online · polling every ${status?.pollIntervalSeconds ?? 45}s · Push active'
                          : 'REST mode · reconnecting live stream…',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.68),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (status?.paused == true)
                const SignalBadge(
                  label: 'PAUSED / PTO',
                  color: OpsColors.watch,
                  icon: Icons.pause_circle_outline_rounded,
                ),
              if (status?.vipAutoAckEnabled == true)
                const SignalBadge(
                  label: 'VIP AUTO-ACK ON',
                  color: OpsColors.healthy,
                  icon: Icons.bolt_rounded,
                )
              else
                const SignalBadge(
                  label: 'DRAFT APPROVAL MODE',
                  color: OpsColors.vip,
                  icon: Icons.verified_user_outlined,
                ),
              OutlinedButton.icon(
                onPressed: controller.isMarkingRead ? null : onMarkRead,
                icon: controller.isMarkingRead
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.done_all_rounded, size: 17),
                label: const Text('Mark Read'),
              ),
              FilledButton.tonalIcon(
                onPressed: controller.isPolling ? null : onSync,
                icon: controller.isPolling
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_rounded, size: 17),
                label: const Text('Sync Now'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UrgentCountdownBanner extends StatelessWidget {
  final PendingActionItem action;
  final VoidCallback onCancel;
  final VoidCallback onSendNow;
  final VoidCallback onOpenQueue;

  const _UrgentCountdownBanner({
    required this.action,
    required this.onCancel,
    required this.onSendNow,
    required this.onOpenQueue,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: OpsColors.actNow.withValues(alpha: 0.1),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: OpsColors.actNow.withValues(alpha: 0.6), width: 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpenQueue,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SignalBadge(
                    label: 'VIP AUTO-ACK QUEUED',
                    color: OpsColors.actNow,
                    icon: Icons.timer_outlined,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      action.recipient,
                      style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(action.subject,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(
                '"${action.draftBody}"',
                style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
              ),
              const SizedBox(height: 12),
              CountdownProgressBar(sendAfter: action.sendAfter!, createdAt: action.createdAt),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: OpsColors.actNow,
                      side: const BorderSide(color: OpsColors.actNow),
                    ),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: const Text('Cancel Auto-Ack'),
                  ),
                  FilledButton.icon(
                    onPressed: onSendNow,
                    icon: const Icon(Icons.send_rounded, size: 16),
                    label: const Text('Send Now'),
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

class _LiveControlsCard extends StatelessWidget {
  final BotStatus? status;
  final ValueChanged<bool> onToggleVip;
  final ValueChanged<bool> onToggleArchive;
  final ValueChanged<bool> onToggleMarkFyiRead;
  final ValueChanged<bool> onTogglePause;
  final ValueChanged<bool> onToggleQuiet;

  const _LiveControlsCard({
    required this.status,
    required this.onToggleVip,
    required this.onToggleArchive,
    required this.onToggleMarkFyiRead,
    required this.onTogglePause,
    required this.onToggleQuiet,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.tune_rounded, size: 18, color: OpsColors.vip),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Live Safeguard Controls',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('VIP Auto-Ack', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Send delayed ack after 90–240s if you don\'t cancel or reply'),
              value: status?.vipAutoAckEnabled ?? false,
              onChanged: status == null ? null : onToggleVip,
            ),
            const Divider(height: 1),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-Mark 3 NOC FYI Read',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Auto-clears unread badge on routine reports so Inbox stays tidy'),
              value: status?.autoMarkFyiRead ?? false,
              onChanged: status == null ? null : onToggleMarkFyiRead,
            ),
            const Divider(height: 1),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-Archive 3 NOC FYI',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Keep Inbox clean while preserving the 3 NOC FYI label'),
              value: status?.autoArchiveFyi ?? false,
              onChanged: status == null ? null : onToggleArchive,
            ),
            const Divider(height: 1),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Pause / PTO Mode', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Halts auto-sends on vacation/weekends; alerts keep running'),
              value: status?.paused ?? false,
              onChanged: status == null ? null : onTogglePause,
            ),
            const Divider(height: 1),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Mute 2 NOC Watch Pings',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Never mutes 1 NOC Act now or VIP boss alerts'),
              value: status?.watchQuiet ?? false,
              onChanged: status == null ? null : onToggleQuiet,
            ),
          ],
        ),
      ),
    );
  }
}

class _MorningBriefCard extends StatelessWidget {
  final MorningBrief? brief;
  final VoidCallback onOpenFeed;

  const _MorningBriefCard({required this.brief, required this.onOpenFeed});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.wb_sunny_outlined, size: 18, color: OpsColors.watch),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'NOC Brief (Last ${brief?.lookbackHours ?? 16}h)',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(onPressed: onOpenFeed, child: const Text('Full Feed →')),
              ],
            ),
            if (brief == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text('Loading overnight digest…'),
              )
            else ...[
              Text(
                '${brief!.totalProcessed} total processed · ${brief!.fyiCount} routine FYI filtered silently',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 14),
              _BriefSection(
                title: '1 NOC Act Now',
                color: OpsColors.actNow,
                groups: brief!.actNowGroups,
                emptyLabel: 'No critical incidents in window',
              ),
              const SizedBox(height: 12),
              _BriefSection(
                title: '2 NOC Watch',
                color: OpsColors.watch,
                groups: brief!.watchGroups,
                emptyLabel: 'No watch anomalies in window',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BriefSection extends StatelessWidget {
  final String title;
  final Color color;
  final List<BriefGroup> groups;
  final String emptyLabel;

  const _BriefSection({
    required this.title,
    required this.color,
    required this.groups,
    required this.emptyLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        if (groups.isEmpty)
          Text(
            emptyLabel,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            ),
          )
        else
          ...groups.take(5).map(
                (g) => Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          g.subject,
                          style: theme.textTheme.bodySmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SignalBadge(label: '×${g.count}', color: color),
                    ],
                  ),
                ),
              ),
      ],
    );
  }
}
