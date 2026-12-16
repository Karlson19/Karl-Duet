import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/message_reader_sheet.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';

/// Karl Duet v2.0 War-Room: Live Auto-Stitched Incidents, Shift Handover, NOC/VIP SLA Analytics, and Runbook Memory.
class WarRoomScreen extends StatefulWidget {
  final AppController controller;

  const WarRoomScreen({super.key, required this.controller});

  @override
  State<WarRoomScreen> createState() => _WarRoomScreenState();
}

class _WarRoomScreenState extends State<WarRoomScreen> {
  int _section = 0; // 0: Incidents, 1: Blasts, 2: Monitors, 3: Impact, 4: Runbook
  String _incFilter = 'all'; // all | active | degraded | recovered
  bool _loadingHandover = false;
  bool _checkingMonitors = false;
  final _weeklyCardKey = GlobalKey();

  Future<void> _openHandoverSheet() async {
    setState(() => _loadingHandover = true);
    try {
      final handover = await widget.controller.fetchHandover(hours: 12);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).colorScheme.outline,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Icon(Icons.assignment_turned_in_rounded, color: OpsColors.vip),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Shift Handover Report (12h)',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Read aloud',
                    icon: const Icon(Icons.volume_up_rounded),
                    onPressed: () => widget.controller.speakText(
                      handover.reportText.replaceAll('*', ''),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  SignalBadge(label: '${handover.activeCount} ACTIVE', color: OpsColors.actNow),
                  SignalBadge(label: '${handover.recoveredCount} RECOVERED', color: OpsColors.healthy),
                  SignalBadge(label: '${handover.openFollowups} FOLLOW-UPS', color: OpsColors.vip),
                  SignalBadge(label: '${handover.noiseFiltered} FYI FILTERED', color: OpsColors.fyi),
                ],
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: SingleChildScrollView(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).scaffoldBackgroundColor,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Theme.of(ctx).colorScheme.outline),
                    ),
                    child: SelectableText(
                      handover.reportText,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.45),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: handover.reportText));
                        Navigator.of(ctx).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Shift Handover copied — ready for WhatsApp, Slack, or Email!'),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('Copy for WhatsApp / Email'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Handover error: $e')));
      }
    } finally {
      if (mounted) setState(() => _loadingHandover = false);
    }
  }

  Future<void> _openRunbookEditor({RunbookNote? existing}) async {
    final kwCtrl = TextEditingController(text: existing?.keyword ?? '');
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final stepsCtrl = TextEditingController(text: existing?.steps ?? '');
    final tmplCtrl = TextEditingController(text: existing?.replyTemplate ?? '');

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                existing == null ? 'New NOC Runbook Fix' : 'Edit Runbook Fix',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 4),
              const Text(
                'Karl Duet automatically pops this up whenever a matching server, bank, or client alert arrives.',
                style: TextStyle(fontSize: 12.5, color: OpsColors.fyi),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: kwCtrl,
                decoration: const InputDecoration(
                  labelText: 'Trigger keywords (comma-separated)',
                  hintText: 'e.g. Gekpenya-s13, kannel, FirstBankGH',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(
                  labelText: 'Fix Title',
                  hintText: 'e.g. Kannel bearerbox log stall fix',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: stepsCtrl,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Investigation & Resolution Steps',
                  hintText: 'Check bearerbox queue, verify MTN SMPP bind, restart kannel service if hung.',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: tmplCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Optional 1-Tap Reply Template',
                  hintText: 'e.g. SMPP bind has been restored and queued messages are clearing.',
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () async {
                    if (kwCtrl.text.trim().length < 2 ||
                        titleCtrl.text.trim().length < 2 ||
                        stepsCtrl.text.trim().length < 2) {
                      return;
                    }
                    await widget.controller.saveRunbookNote(
                      id: existing?.id,
                      keyword: kwCtrl.text.trim(),
                      title: titleCtrl.text.trim(),
                      steps: stepsCtrl.text.trim(),
                      replyTemplate: tmplCtrl.text.trim(),
                    );
                    if (ctx.mounted) Navigator.of(ctx).pop(true);
                  },
                  icon: const Icon(Icons.save_rounded, size: 18),
                  label: const Text('Save to Karl Duet Memory'),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    kwCtrl.dispose();
    titleCtrl.dispose();
    stepsCtrl.dispose();
    tmplCtrl.dispose();

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Runbook saved — will auto-surface on matching alerts!')),
      );
    }
  }

  Future<void> _shareWeeklyPng(WeeklyDigestData wk) async {
    if (!NativeBridge.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PNG Share Sheet runs natively on Android!')),
      );
      return;
    }
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          _weeklyCardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      await NativeBridge.shareImageBytes(
        bytes.buffer.asUint8List(),
        filename: 'karl_duet_weekly_impact.png',
        caption: 'Weekly NOC Impact Report — ${wk.weekLabel}',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Share error: $e')));
      }
    }
  }

  Future<void> _openMonitorEditor({MonitoredEndpoint? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.url ?? 'https://');
    final codeCtrl = TextEditingController(text: '${existing?.expectedStatus ?? 200}');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add Live Endpoint Monitor' : 'Edit Monitor'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Service Name',
                hintText: 'e.g. Darko Harmony API or NALO Portal',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: urlCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Health Check URL',
                hintText: 'https://example.com/health',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: codeCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Expected HTTP Status'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (nameCtrl.text.trim().length < 2 || !urlCtrl.text.trim().startsWith('http')) return;
              await widget.controller.saveMonitor(
                id: existing?.id,
                name: nameCtrl.text.trim(),
                url: urlCtrl.text.trim(),
                expectedStatus: int.tryParse(codeCtrl.text.trim()) ?? 200,
              );
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('Save & Probe'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    urlCtrl.dispose();
    codeCtrl.dispose();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Endpoint added to 60s Oracle Health Watchdog!')),
      );
    }
  }

  Future<void> _openRcaSheet(CorrelatedCluster cluster) async {
    try {
      final rca = await widget.controller.api.getRcaReport(cluster.id);
      if (!mounted) return;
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
                    const SignalBadge(label: '1-TAP RCA POST-MORTEM', color: OpsColors.accent),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  rca.title,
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
                    rca.whatsappText,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.45),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: OpsColors.healthy,
                          foregroundColor: const Color(0xFF06160D),
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: rca.whatsappText));
                          Navigator.of(ctx).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Copied WhatsApp RCA Post-Mortem!')),
                          );
                        },
                        icon: const Icon(Icons.chat_outlined, size: 16),
                        label: const Text('Copy WhatsApp'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: rca.emailText));
                          Navigator.of(ctx).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Copied Email RCA Post-Mortem!')),
                          );
                        },
                        icon: const Icon(Icons.email_outlined, size: 16),
                        label: const Text('Copy Email'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('RCA error: $e')));
      }
    }
  }

  Future<void> _openOpsEventDialog() async {
    final titleCtrl = TextEditingController();
    final entityCtrl = TextEditingController(text: 'MTN');
    final hoursCtrl = TextEditingController(text: '2');
    String kind = 'maintenance';
    bool silence = true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Add Maintenance Shield / Deadline'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'maintenance', label: Text('Maintenance')),
                    ButtonSegment(value: 'deadline', label: Text('Deadline')),
                  ],
                  selected: {kind},
                  onSelectionChanged: (s) => setD(() => kind = s.first),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Title',
                    hintText: 'e.g. MTN Core Switch Upgrade',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: entityCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Entity / Route (or All)',
                    hintText: 'MTN, GTBank, Gekpenya-s13, All',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: hoursCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Duration from now (hours)',
                  ),
                ),
                if (kind == 'maintenance')
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Silence wake-up alarms during window',
                        style: TextStyle(fontSize: 13)),
                    value: silence,
                    onChanged: (v) => setD(() => silence = v),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                if (titleCtrl.text.trim().length < 2) return;
                final dur = int.tryParse(hoursCtrl.text.trim()) ?? 2;
                final now = DateTime.now().toUtc();
                await widget.controller.createOpsEvent(
                  kind: kind,
                  title: titleCtrl.text.trim(),
                  entity: entityCtrl.text.trim().isEmpty ? 'General' : entityCtrl.text.trim(),
                  startsAt: now.toIso8601String(),
                  endsAt: now.add(Duration(hours: dur.clamp(1, 72))).toIso8601String(),
                  silenceAlerts: kind == 'maintenance' ? silence : false,
                );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    entityCtrl.dispose();
    hoursCtrl.dispose();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ops schedule / Maintenance Shield active!')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final stalledCount = c.blasts.where((b) => b.isStalled).length;
    final downMons = c.monitors.where((m) => m.lastStatus == 'down').length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: 0,
                  label: Text('Incidents (${c.incidents.where((i) => i.status == 'active').length})'),
                ),
                ButtonSegment(
                  value: 1,
                  label: Text(stalledCount > 0 ? 'Blasts ($stalledCount!)' : 'Blasts (${c.blasts.length})'),
                ),
                ButtonSegment(
                  value: 2,
                  label: Text(downMons > 0 ? 'Monitors ($downMons!)' : 'Monitors (${c.monitors.length})'),
                ),
                const ButtonSegment(
                  value: 3,
                  label: Text('Impact'),
                ),
                ButtonSegment(
                  value: 4,
                  label: Text('Runbook (${c.runbooks.length})'),
                ),
              ],
              selected: {_section},
              onSelectionChanged: (s) {
                HapticFeedback.selectionClick();
                setState(() => _section = s.first);
              },
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => c.refreshAll(),
            child: _section == 0
                ? _buildIncidentsTab(c)
                : _section == 1
                    ? _buildBlastsTab(c)
                    : _section == 2
                        ? _buildMonitorsTab(c)
                        : _section == 3
                            ? _buildAnalyticsTab(c)
                            : _buildRunbookTab(c),
          ),
        ),
      ],
    );
  }

  Widget _buildMonitorsTab(AppController c) {
    final mons = c.monitors;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        GlassCard(
          accentBorder: OpsColors.healthy,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.public_rounded, color: OpsColors.healthy),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Live 60s Endpoint Health Monitor',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Probed every 60s from Oracle — fires Outage Storm Sonar even if email is delayed.',
                style: TextStyle(fontSize: 11.5, color: OpsColors.fyi),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _openMonitorEditor(),
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('Add Endpoint'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _checkingMonitors
                        ? null
                        : () async {
                            setState(() => _checkingMonitors = true);
                            try {
                              final msg = await c.checkMonitorsNow();
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                              }
                            } finally {
                              if (mounted) setState(() => _checkingMonitors = false);
                            }
                          },
                    icon: _checkingMonitors
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Probe Now'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (mons.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32),
            child: EmptyOpsState(
              icon: Icons.monitor_heart_outlined,
              title: 'No HTTP endpoints monitored yet',
              subtitle:
                  'Tap "Add" to watch your own Oracle APIs, portals, or public status URLs every 60 seconds with live uptime tracking.',
            ),
          )
        else
          for (final m in mons)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GlassCard(
                accentBorder: m.lastStatus == 'down'
                    ? OpsColors.actNow
                    : (m.lastStatus == 'up' ? OpsColors.healthy : OpsColors.fyi),
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SignalBadge(
                          label: m.lastStatus.toUpperCase(),
                          color: m.lastStatus == 'down'
                              ? OpsColors.actNow
                              : (m.lastStatus == 'up' ? OpsColors.healthy : OpsColors.fyi),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(m.name,
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                              overflow: TextOverflow.ellipsis),
                        ),
                        Text(
                          '${m.uptimePct.toStringAsFixed(1)}% UP',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: OpsColors.healthy,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      m.url,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: OpsColors.fyi),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            m.lastStatus == 'down'
                                ? (m.lastError.isNotEmpty ? m.lastError : 'HTTP ${m.lastCode}')
                                : 'HTTP ${m.lastCode} · ${m.lastLatencyMs}ms · ${m.totalChecks} checks',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: m.lastStatus == 'down' ? OpsColors.actNow : OpsColors.fyi,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.edit_outlined, size: 17),
                          onPressed: () => _openMonitorEditor(existing: m),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_outline_rounded, size: 17, color: OpsColors.actNow),
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            final msg = await c.deleteMonitor(m.id);
                            if (mounted) messenger.showSnackBar(SnackBar(content: Text(msg)));
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

        // v4.0: Maintenance Shield & Ops Deadline Calendar
        const SizedBox(height: 16),
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.shield_moon_outlined, size: 18, color: OpsColors.accent),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Maintenance Shield (${c.opsEvents.length})',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () async {
                          final added = await c.scanOpsEvents();
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Scanned inbox: found $added ops window(s).')),
                            );
                          }
                        },
                        child: const Text('Scan'),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        ),
                        onPressed: _openOpsEventDialog,
                        icon: const Icon(Icons.add_rounded, size: 14),
                        label: const Text('Shield', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (c.opsEvents.isEmpty)
                const Text(
                  'Scheduled maintenance notices & deadlines auto-extract from emails to silence false wake-up alarms during planned work.',
                  style: TextStyle(fontSize: 11.5, color: OpsColors.fyi),
                )
              else
                for (final ev in c.opsEvents)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        SignalBadge(
                          label: ev.isActiveNow ? 'SHIELDING' : ev.kind.toUpperCase(),
                          color: ev.isActiveNow
                              ? OpsColors.healthy
                              : (ev.kind == 'deadline' ? OpsColors.watch : OpsColors.accent),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${ev.entity} · ${ev.title}',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (ev.startsAt != null && ev.endsAt != null)
                                Text(
                                  '${ev.startsAt!.toLocal().toString().substring(0, 16)} → ${ev.endsAt!.toLocal().toString().substring(11, 16)}',
                                  style: const TextStyle(
                                      fontFamily: 'monospace', fontSize: 10.5, color: OpsColors.fyi),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_outline_rounded, size: 17),
                          onPressed: () => c.deleteOpsEvent(ev.id),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBlastsTab(AppController c) {
    final items = c.blasts;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        const SectionKicker(title: 'Live Blast Velocity & Stall Monitor (24h)'),
        const SizedBox(height: 8),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32),
            child: EmptyOpsState(
              icon: Icons.campaign_outlined,
              title: 'No blast campaigns tracked yet',
              subtitle:
                  'As BLAST UPDATE emails arrive, Karl Duet tracks velocity (msgs/min), ETA, sparklines, and auto-alerts if a blast stalls (<1% progress).',
            ),
          )
        else
          for (final b in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _BlastCampaignCard(
                item: b,
                onInspect: b.latestMessageId.isEmpty
                    ? null
                    : () => showMessageReaderSheet(
                          context,
                          controller: c,
                          messageId: b.latestMessageId,
                          fallbackSubject: 'BLAST UPDATE — ${b.account}',
                          category: b.isStalled || b.status == 'failing' ? 'noc_act_now' : 'noc_watch',
                        ),
                onCopyWhatsApp: b.latestMessageId.isEmpty
                    ? null
                    : () async {
                        HapticFeedback.lightImpact();
                        final wa = await c.api.getMessageWhatsapp(b.latestMessageId);
                        await Clipboard.setData(ClipboardData(text: wa));
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Copied clean WhatsApp Blast report!')),
                          );
                        }
                      },
              ),
            ),
      ],
    );
  }

  Widget _buildIncidentsTab(AppController c) {
    final all = c.incidents;
    final filtered = all.where((inc) {
      if (_incFilter == 'all') return true;
      if (_incFilter == 'recovered') {
        return inc.status == 'recovered' || inc.status == 'resolved';
      }
      return inc.status == _incFilter;
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        GlassCard(
          accentBorder: OpsColors.vip,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const Icon(Icons.assignment_outlined, color: OpsColors.vip),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '1-Tap Shift Handover',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Compiles active incidents, auto-recoveries & open VIP follow-ups.',
                      style: TextStyle(fontSize: 12, color: OpsColors.fyi),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: _loadingHandover ? null : _openHandoverSheet,
                icon: _loadingHandover
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.copy_all_rounded, size: 17),
                label: const Text('Handover'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (k, lbl, col) in const [
                ('all', 'All', OpsColors.human),
                ('active', 'Active Critical', OpsColors.actNow),
                ('degraded', 'Degraded / Watch', OpsColors.watch),
                ('recovered', 'Auto-Recovered', OpsColors.healthy),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilterChip(
                    selected: _incFilter == k,
                    onSelected: (_) => setState(() => _incFilter = k),
                    selectedColor: col.withValues(alpha: 0.2),
                    label: Text(lbl),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // v4.0: Root-Cause Blast-Radius Correlator + 1-Tap RCA Post-Mortem
        if (c.correlations.isNotEmpty) ...[
          SectionKicker(title: 'Root-Cause Blast-Radius Clusters (${c.correlations.length})'),
          const SizedBox(height: 6),
          for (final cl in c.correlations.take(4))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GlassCard(
                accentBorder: cl.status == 'active' ? OpsColors.accent : OpsColors.healthy,
                padding: const EdgeInsets.all(13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SignalBadge(
                          label: 'RCA · ${cl.alertCount} ALERTS · ${cl.durationMinutes}M',
                          color: cl.status == 'active' ? OpsColors.accent : OpsColors.healthy,
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                          onPressed: () => _openRcaSheet(cl),
                          icon: const Icon(Icons.summarize_outlined, size: 14),
                          label: const Text('1-Tap RCA', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(cl.title,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                    const SizedBox(height: 3),
                    Text(
                      cl.probableRootCause,
                      style: const TextStyle(fontSize: 12, color: OpsColors.fyi, height: 1.35),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 6),
        ],
        if (filtered.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32),
            child: EmptyOpsState(
              icon: Icons.verified_rounded,
              title: 'War-Room is calm',
              subtitle:
                  'Related NOC alerts automatically stitch into living incident cards and auto-recover when servers come back online.',
            ),
          )
        else
          for (var i = 0; i < filtered.length; i++)
            StaggeredReveal(
              index: i,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _IncidentCard(
                  item: filtered[i],
                  onInspect: () => showMessageReaderSheet(
                    context,
                    controller: c,
                    messageId: filtered[i].latestMessageId,
                    fallbackSubject: filtered[i].latestSubject,
                    category: filtered[i].severity == 'critical' ? 'noc_act_now' : 'noc_watch',
                  ),
                  onResolve: filtered[i].status == 'resolved'
                      ? null
                      : () async {
                          final msg = await c.resolveIncident(filtered[i].key);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                          }
                        },
                  onCopyWhatsApp: () async {
                    HapticFeedback.lightImpact();
                    try {
                      final wa = await c.api.getMessageWhatsapp(filtered[i].latestMessageId);
                      await Clipboard.setData(ClipboardData(text: wa));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Copied clean WhatsApp report!')),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
                      }
                    }
                  },
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildAnalyticsTab(AppController c) {
    final a = c.analytics;
    if (a == null) {
      return const EmptyOpsState(
        icon: Icons.insights_rounded,
        title: 'Gathering telemetry…',
        subtitle: 'Pull to refresh NOC & VIP SLA analytics.',
      );
    }

    final sla = a.vipSla;
    final avgAckStr = sla.avgAckSeconds == 0
        ? '—'
        : sla.avgAckSeconds >= 60
            ? '${sla.avgAckSeconds ~/ 60}m ${sla.avgAckSeconds % 60}s'
            : '${sla.avgAckSeconds}s';
    final savedStr = a.minutesSaved >= 60
        ? '${(a.minutesSaved / 60).toStringAsFixed(1)}h'
        : '${a.minutesSaved.round()}m';
    final wk = c.weeklyDigest;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        // Feature #7 & #5: Weekly Proof-of-Work Executive Scorecard (PNG Shareable!)
        if (wk != null) ...[
          const SectionKicker(title: 'Weekly Proof-of-Work Scorecard'),
          const SizedBox(height: 8),
          RepaintBoundary(
            key: _weeklyCardKey,
            child: GlassCard(
              accentBorder: OpsColors.accent,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.workspace_premium_outlined, size: 18, color: OpsColors.accent),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              wk.weekLabel.isNotEmpty ? wk.weekLabel : '7-Day Ops Impact',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                            ),
                          ),
                        ],
                      ),
                      const SignalBadge(label: 'KARL DUET · IMPACT', color: OpsColors.healthy),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${wk.totalTriaged} triaged · ${wk.noiseCrushed} noise crushed (~${wk.hoursSaved}h saved) · '
                    '${wk.recoveredCount} recoveries${wk.avgMttrMinutes > 0 ? ' (${wk.avgMttrMinutes}m avg MTTR)' : ''} · '
                    '${wk.vipSlaPct}% VIP SLA',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.45),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                onPressed: () {
                  HapticFeedback.mediumImpact();
                  Clipboard.setData(ClipboardData(text: wk.reportText));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Weekly Proof-of-Work copied — ready for WhatsApp or email!'),
                    ),
                  );
                },
                icon: const Icon(Icons.content_copy_rounded, size: 15),
                label: const Text('Copy Text'),
              ),
              OutlinedButton.icon(
                onPressed: () => _shareWeeklyPng(wk),
                icon: const Icon(Icons.ios_share_rounded, size: 15, color: OpsColors.accent),
                label: const Text('Share PNG'),
              ),
              OutlinedButton.icon(
                onPressed: () => c.speakText(wk.reportText.replaceAll('*', '')),
                icon: const Icon(Icons.volume_up_outlined, size: 15),
                label: const Text('Read'),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],

        // Feature #2: Predictive Early-Warning Trends
        if (c.predictions.isNotEmpty) ...[
          SectionKicker(title: 'Predictive Slow-Bleed & Spike Warnings (${c.predictions.length})'),
          const SizedBox(height: 8),
          for (final w in c.predictions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassCard(
                accentBorder: w.severity == 'high' ? OpsColors.actNow : OpsColors.watch,
                padding: const EdgeInsets.all(13),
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
                          Text(w.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          const SizedBox(height: 2),
                          Text(w.detail, style: const TextStyle(fontSize: 11.5, color: OpsColors.fyi)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 14),
        ],
        const SectionKicker(title: '7-Day Telemetry'),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.42,
          children: [
            _MiniStatGlass(
              label: 'VIP BOSS SLA (<4M)',
              value: '${sla.slaUnder4mPct}%',
              sub: 'Avg ack: $avgAckStr (${sla.respondedCount} threads)',
              color: OpsColors.vip,
              icon: Icons.verified_user_rounded,
            ),
            _MiniStatGlass(
              label: 'NOISE CRUSHED (${a.days}D)',
              value: '${a.noiseCrushed}',
              sub: '~$savedStr saved from manual triage',
              color: OpsColors.healthy,
              icon: Icons.auto_fix_high_rounded,
            ),
            _MiniStatGlass(
              label: 'CRITICAL ALERTS',
              value: '${a.categoryCounts['noc_act_now'] ?? 0}',
              sub: '${a.categoryCounts['noc_watch'] ?? 0} watch · ${a.categoryCounts['vip'] ?? 0} VIP',
              color: OpsColors.actNow,
              icon: Icons.warning_amber_rounded,
            ),
            _MiniStatGlass(
              label: 'TOTAL TRIAGED',
              value: '${a.totalProcessed}',
              sub: 'Zero-token SQLite telemetry',
              color: OpsColors.human,
              icon: Icons.bolt_rounded,
            ),
          ],
        ),
        const SizedBox(height: 14),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.bar_chart_rounded, size: 18, color: OpsColors.human),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '24h Alert Intensity (${a.timezone})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 130,
                child: CustomPaint(
                  size: const Size(double.infinity, 130),
                  painter: _HourlyHeatmapPainter(
                    counts: a.hourlyHeatmap.length == 24
                        ? a.hourlyHeatmap
                        : List<int>.filled(24, 0),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('00h', style: TextStyle(fontSize: 10, color: OpsColors.fyi)),
                  Text('06h', style: TextStyle(fontSize: 10, color: OpsColors.fyi)),
                  Text('12h', style: TextStyle(fontSize: 10, color: OpsColors.fyi)),
                  Text('18h', style: TextStyle(fontSize: 10, color: OpsColors.fyi)),
                  Text('23h', style: TextStyle(fontSize: 10, color: OpsColors.fyi)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.local_fire_department_rounded, size: 18, color: OpsColors.watch),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Top Flapping Servers & Repeat Sources (7d)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (a.topSources.isEmpty)
                const Text(
                  'No repeated alert sources recorded yet.',
                  style: TextStyle(fontSize: 12.5, color: OpsColors.fyi),
                )
              else ...[
                for (final src in a.topSources) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                src.name,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '×${src.count}',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                                color: src.severity == 'critical'
                                    ? OpsColors.actNow
                                    : OpsColors.watch,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: (src.count /
                                    math.max(1, a.topSources.first.count))
                                .clamp(0.05, 1.0),
                            minHeight: 6,
                            backgroundColor: OpsColors.borderDark.withValues(alpha: 0.4),
                            color: src.severity == 'critical'
                                ? OpsColors.actNow
                                : OpsColors.watch,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRunbookTab(AppController c) {
    final notes = c.runbooks;
    final tribal = c.tribalOwners;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        // v5.0: Auto-Mined NALO Tribal Knowledge ('Who Owns What')
        GlassCard(
          accentBorder: OpsColors.accent.withValues(alpha: 0.45),
          padding: const EdgeInsets.all(14),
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
                      const Icon(Icons.hub_rounded, size: 18, color: OpsColors.accent),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'NALO Tribal Brain (${tribal.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                        ),
                      ),
                    ],
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    ),
                    onPressed: () async {
                      final n = await c.mineTribalKnowledge();
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Mined $n topic → owner links from inbox history!')),
                        );
                      }
                    },
                    icon: const Icon(Icons.auto_awesome_rounded, size: 14),
                    label: const Text('Mine History', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (tribal.isEmpty)
                const Text(
                  'Auto-maps which NALO teammates handle each server, bank, or route so you always know who to ask.',
                  style: TextStyle(fontSize: 11.5, color: OpsColors.fyi),
                )
              else
                for (final t in tribal.take(8))
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        SignalBadge(label: t.topicLabel.toUpperCase(), color: OpsColors.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${t.ownerName} (${t.mentionCount}×)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy email',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.copy_rounded, size: 15),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: t.ownerEmail));
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Copied ${t.ownerEmail}')),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        GlassCard(
          accentBorder: OpsColors.human,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const Icon(Icons.psychology_alt_rounded, color: OpsColors.human),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Personal NOC Runbook Memory',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Save fixes once — Karl Duet recalls them inside matching alerts automatically.',
                      style: TextStyle(fontSize: 12, color: OpsColors.fyi),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: () => _openRunbookEditor(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add Fix'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (notes.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32),
            child: EmptyOpsState(
              icon: Icons.menu_book_outlined,
              title: 'No runbook notes yet',
              subtitle:
                  'Tap "Add Fix" to store solutions for servers (e.g. Gekpenya-s13), SMPP binds, or bank alerts.',
            ),
          )
        else
          for (final n in notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SignalBadge(label: n.keyword.toUpperCase(), color: OpsColors.human),
                        const Spacer(),
                        IconButton(
                          tooltip: 'Edit',
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _openRunbookEditor(existing: n),
                        ),
                        IconButton(
                          tooltip: 'Delete',
                          icon: const Icon(Icons.delete_outline_rounded, size: 18, color: OpsColors.actNow),
                          onPressed: () async {
                            final msg = await c.deleteRunbookNote(n.id);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(n.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    const SizedBox(height: 6),
                    Text(n.steps, style: const TextStyle(fontSize: 13, height: 1.4)),
                    if (n.replyTemplate.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: OpsColors.vip.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'Reply template: "${n.replyTemplate}"',
                          style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }
}

class _IncidentCard extends StatelessWidget {
  final IncidentItem item;
  final VoidCallback onInspect;
  final VoidCallback? onResolve;
  final VoidCallback onCopyWhatsApp;

  const _IncidentCard({
    required this.item,
    required this.onInspect,
    required this.onResolve,
    required this.onCopyWhatsApp,
  });

  Color get _statusColor {
    switch (item.status) {
      case 'active':
        return OpsColors.actNow;
      case 'degraded':
        return OpsColors.watch;
      case 'recovered':
      case 'resolved':
        return OpsColors.healthy;
      default:
        return OpsColors.fyi;
    }
  }

  String get _statusLabel {
    if (item.status == 'recovered' && item.recoveryMinutes != null && item.recoveryMinutes! > 0) {
      return 'AUTO-RECOVERED · ${item.recoveryMinutes}m';
    }
    return item.status.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final col = _statusColor;
    return GlassCard(
      accentBorder: item.status == 'active' ? OpsColors.actNow : null,
      padding: const EdgeInsets.all(14),
      onTap: onInspect,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SignalBadge(label: _statusLabel, color: col),
              SignalBadge(label: '×${item.occurrenceCount}', color: OpsColors.human),
              if (item.flapCount > 0)
                SignalBadge(label: 'FLAPPED ${item.flapCount}×', color: OpsColors.watch),
              Text(
                formatRelativeTime(item.lastSeen),
                style: theme.textTheme.labelSmall?.copyWith(color: OpsColors.fyi),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            item.title,
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            item.latestSummary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.78),
              height: 1.35,
            ),
          ),
          if (item.entities.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in item.entities.take(5))
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: e.value));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Copied ${e.type}: ${e.value}')),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: OpsColors.vip.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: OpsColors.vip.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        '${e.type}: ${e.value}',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: onInspect,
                icon: const Icon(Icons.open_in_new_rounded, size: 14),
                label: const Text('Inspect'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: OpsColors.healthy,
                  side: BorderSide(color: OpsColors.healthy.withValues(alpha: 0.4)),
                ),
                onPressed: onCopyWhatsApp,
                icon: const Icon(Icons.content_copy_rounded, size: 14),
                label: const Text('WhatsApp'),
              ),
              if (onResolve != null)
                TextButton(
                  onPressed: onResolve,
                  child: const Text('Resolve'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniStatGlass extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final Color color;
  final IconData icon;

  const _MiniStatGlass({
    required this.label,
    required this.value,
    required this.sub,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      accentBorder: color.withValues(alpha: 0.45),
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          Text(
            value,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.5),
          ),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: OpsColors.fyi),
          ),
        ],
      ),
    );
  }
}

class _HourlyHeatmapPainter extends CustomPainter {
  final List<int> counts;

  _HourlyHeatmapPainter({required this.counts});

  @override
  void paint(Canvas canvas, Size size) {
    final maxVal = counts.fold<int>(1, (a, b) => a > b ? a : b);
    final gap = 3.5;
    final barW = (size.width - gap * 23) / 24;

    final basePaint = Paint()..color = OpsColors.borderDark.withValues(alpha: 0.35);
    for (var i = 0; i < 24; i++) {
      final x = i * (barW + gap);
      final bgRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, 0, barW, size.height),
        const Radius.circular(4),
      );
      canvas.drawRRect(bgRect, basePaint);

      final v = counts[i];
      if (v > 0) {
        final frac = (v / maxVal).clamp(0.08, 1.0);
        final h = size.height * frac;
        final rect = Rect.fromLTWH(x, size.height - h, barW, h);
        final paint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: frac > 0.72
                ? const [OpsColors.accent, OpsColors.actNow]
                : [OpsColors.accent.withValues(alpha: 0.45), OpsColors.accent],
          ).createShader(rect);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(4)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HourlyHeatmapPainter old) => old.counts != counts;
}

class _BlastCampaignCard extends StatelessWidget {
  final BlastCampaignItem item;
  final VoidCallback? onInspect;
  final VoidCallback? onCopyWhatsApp;

  const _BlastCampaignCard({
    required this.item,
    required this.onInspect,
    required this.onCopyWhatsApp,
  });

  Color get _statusColor {
    switch (item.status) {
      case 'stalled':
      case 'failing':
        return OpsColors.actNow;
      case 'completed':
        return OpsColors.healthy;
      default:
        return OpsColors.watch;
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = _statusColor;
    final velText = item.isStalled
        ? 'STALLED · +${item.deltaPct.toStringAsFixed(1)}% movement'
        : item.ratePerMin > 0
            ? '+${item.deltaDelivered} · ${item.ratePerMin.toStringAsFixed(0)}/min${item.etaMinutes != null ? ' · ETA ~${item.etaMinutes}m' : ''}'
            : '${item.snapshotCount} snapshot(s) · Deliv ${item.deliveredPct.toStringAsFixed(1)}% · Ack ${item.ackPct.toStringAsFixed(1)}%';

    return GlassCard(
      accentBorder: col,
      padding: const EdgeInsets.all(14),
      onTap: onInspect,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SignalBadge(label: item.status.toUpperCase(), color: col),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.account,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${item.deliveredPct.toStringAsFixed(1)}%',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: col,
                ),
              ),
            ],
          ),
          if (item.jobId.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              '${item.jobId} · ${item.delivered} / ${item.total}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: OpsColors.fyi),
            ),
          ],
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: (item.deliveredPct / 100.0).clamp(0.02, 1.0),
              minHeight: 5,
              backgroundColor: OpsColors.borderDark,
              color: col,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  velText,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: item.isStalled ? OpsColors.actNow : OpsColors.fyi,
                  ),
                ),
              ),
              if (item.sparkline.length >= 2)
                SizedBox(
                  width: 68,
                  height: 22,
                  child: CustomPaint(
                    painter: _SparklinePainter(points: item.sparkline, color: col),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (onInspect != null)
                OutlinedButton.icon(
                  onPressed: onInspect,
                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: const Text('Stat Cards'),
                ),
              if (onCopyWhatsApp != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: OpsColors.healthy,
                    side: BorderSide(color: OpsColors.healthy.withValues(alpha: 0.4)),
                  ),
                  onPressed: onCopyWhatsApp,
                  icon: const Icon(Icons.content_copy_rounded, size: 14),
                  label: const Text('WhatsApp'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final List<double> points;
  final Color color;

  _SparklinePainter({required this.points, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = (i / (points.length - 1)) * size.width;
      final y = size.height - ((points[i].clamp(0, 100) / 100.0) * (size.height - 4) + 2);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter old) => old.points != points;
}
