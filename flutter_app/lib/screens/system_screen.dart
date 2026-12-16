import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/connections_card.dart';
import '../widgets/ops_widgets.dart';
import '../widgets/phone_setup.dart';

class SystemScreen extends StatefulWidget {
  final AppController controller;

  const SystemScreen({super.key, required this.controller});

  @override
  State<SystemScreen> createState() => _SystemScreenState();
}

class _SystemScreenState extends State<SystemScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _tokenCtrl;
  bool _obscureToken = true;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.controller.api.baseUrl);
    _tokenCtrl = TextEditingController(text: widget.controller.api.authToken);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveConnection() async {
    setState(() => _testing = true);
    final ok = await widget.controller.saveConnection(_urlCtrl.text, _tokenCtrl.text);
    if (!mounted) return;
    setState(() => _testing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Connected to Karl Duet backend!'
              : 'Connection failed: ${widget.controller.errorMessage ?? 'Check URL & token'}',
        ),
      ),
    );
  }

  Future<void> _openAddMemoryDialog() async {
    final ctrl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add to Jarvis Memory Vault'),
        content: TextField(
          controller: ctrl,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'Fact / Person / Boss Preference',
            hintText: 'e.g. Bash owns the testbed server, or Eric prefers root cause first',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () async {
              if (ctrl.text.trim().length < 3) return;
              await widget.controller.addMemory(ctrl.text.trim());
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            icon: const Icon(Icons.psychology_rounded, size: 16),
            label: const Text('Remember'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saved permanently to Jarvis Memory Vault!')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final llm = widget.controller.llmHealth;
    final audit = widget.controller.audit;

    return RefreshIndicator(
      onRefresh: () => widget.controller.refreshAll(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          // Backend Connection Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.dns_outlined, color: OpsColors.vip, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Backend Server Connection',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(width: 8),
                      LivePulseDot(connected: widget.controller.wsConnected),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Server URL',
                      hintText: 'http://127.0.0.1:8080 (or LAN/Tailscale URL)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _tokenCtrl,
                    obscureText: _obscureToken,
                    decoration: InputDecoration(
                      labelText: 'API_AUTH_TOKEN (from .env)',
                      suffixIcon: IconButton(
                        icon: Icon(_obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscureToken = !_obscureToken),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _testing ? null : _saveConnection,
                        icon: _testing
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.link_rounded, size: 18),
                        label: const Text('Connect & Save'),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.controller.toggleTheme,
                        icon: Icon(
                          widget.controller.isDarkMode
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          size: 18,
                        ),
                        label: Text(widget.controller.isDarkMode ? 'Light Theme' : 'Dark Theme'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          ConnectionsCard(api: widget.controller.api),
          const SizedBox(height: 16),

          if (widget.controller.phoneAbilities.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Phone control', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text('What Jarvis can do on this phone.', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 18),
                    PhoneSetup(controller: widget.controller),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],

          // Push Notifications & Live Testing Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.notifications_active_outlined,
                          color: OpsColors.actNow, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Push Notifications & Alerts',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Native OS Push Alerts',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                      'Fires Android / Linux push notifications with Lock-Screen [Cancel] / [Send Now] / [Mark Read] actions.',
                    ),
                    value: widget.controller.pushNotificationsEnabled,
                    onChanged: widget.controller.setPushEnabled,
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('24/7 Lock-Screen Watchdog (Android)',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                      'Runs a lightweight foreground guard so VIP Boss alarms wake your phone even while the screen is locked.',
                    ),
                    value: widget.controller.watchdogEnabled,
                    onChanged: (v) async {
                      await widget.controller.toggleWatchdog(v);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              v
                                  ? '24/7 Watchdog Guard active in Android status bar!'
                                  : '24/7 Watchdog Guard stopped.',
                            ),
                          ),
                        );
                      }
                    },
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-Speak Karl Duet Replies',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                      'Reads Karl Duet AI responses aloud via Android TTS for hands-free mornings.',
                    ),
                    value: widget.controller.ttsAutoSpeak,
                    onChanged: widget.controller.toggleTtsAutoSpeak,
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: OpsColors.vip.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: OpsColors.vip.withValues(alpha: 0.3)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.widgets_rounded, size: 18, color: OpsColors.vip),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Home Screen Widget ready: Long-press your Galaxy A36 wallpaper → Widgets → Karl Duet Ops Radar.',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // v4.0: Karl's Writing DNA Clone Card
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.brightness == Brightness.dark
                          ? OpsColors.surfaceElevatedDark
                          : OpsColors.surfaceElevatedLight,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: OpsColors.accent.withValues(alpha: 0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.fingerprint_rounded, size: 18, color: OpsColors.accent),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                "Karl's Writing DNA Clone",
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                              ),
                            ),
                            if (widget.controller.writingDna != null &&
                                widget.controller.writingDna!.sampleCount > 0)
                              Switch(
                                value: widget.controller.writingDna!.enabled,
                                onChanged: (v) => widget.controller.toggleWritingDna(v),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.controller.writingDna?.overallStyle.isNotEmpty == true
                              ? widget.controller.writingDna!.overallStyle
                              : 'Analyzes your recent Gmail Sent emails so every Auto-Ack, Ghost Draft, and Findings Update sounds 100% like you.',
                          style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                        ),
                        if (widget.controller.writingDna != null &&
                            widget.controller.writingDna!.sampleCount > 0) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Learned from ${widget.controller.writingDna!.sampleCount} Sent replies '
                            '(Boss: ${widget.controller.writingDna!.bossSamples} · '
                            'Team: ${widget.controller.writingDna!.teamSamples} · '
                            'Client: ${widget.controller.writingDna!.clientSamples})',
                            style: const TextStyle(
                                fontFamily: 'monospace', fontSize: 11, color: OpsColors.healthy),
                          ),
                        ],
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: widget.controller.isLearningDna
                              ? null
                              : () async {
                                  final prof = await widget.controller.learnWritingDna();
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Writing DNA learned from ${prof.sampleCount} Sent emails!',
                                        ),
                                      ),
                                    );
                                  }
                                },
                          icon: widget.controller.isLearningDna
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 1.8),
                                )
                              : const Icon(Icons.auto_awesome_rounded, size: 15),
                          label: Text(
                            widget.controller.writingDna != null &&
                                    widget.controller.writingDna!.sampleCount > 0
                                ? 'Re-Learn From Sent Mail'
                                : 'Learn My Voice From Sent Mail',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // v5.0: Jarvis Long-Term Memory Vault & 2-Way Telegram Remote
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.brightness == Brightness.dark
                          ? OpsColors.surfaceElevatedDark
                          : OpsColors.surfaceElevatedLight,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: OpsColors.healthy.withValues(alpha: 0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.psychology_rounded, size: 18, color: OpsColors.healthy),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Jarvis Memory Vault (${widget.controller.memories.length})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                              ),
                            ),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              ),
                              onPressed: _openAddMemoryDialog,
                              icon: const Icon(Icons.add_rounded, size: 15),
                              label: const Text('Remember', style: TextStyle(fontSize: 11.5)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        if (widget.controller.memories.isEmpty)
                          Text(
                            'Teach Jarvis facts ("Remember Alex owns testbed") here, in Duet chat, or via your Telegram bot voice notes.',
                            style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi),
                          )
                        else
                          for (final m in widget.controller.memories.take(8))
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SignalBadge(
                                    label: m.category.toUpperCase(),
                                    color: m.category == 'preference' ? OpsColors.accent : OpsColors.healthy,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      m.content,
                                      style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                                    onPressed: () => widget.controller.deleteMemory(m.id),
                                  ),
                                ],
                              ),
                            ),
                        const SizedBox(height: 8),
                        const Text(
                          '2-Way Pocket Jarvis LIVE on Telegram: send Voice Notes or plain text to your bot anytime (/remember, /remind, /sla, /who, /eod).',
                          style: TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: OpsColors.fyi),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const SectionKicker(title: 'Tactile & Audio Alert Signatures (Tap to Feel)'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => widget.controller.testAlertSignature('vip_boss'),
                        icon: const Icon(Icons.vibration_rounded, size: 16, color: OpsColors.accent),
                        label: const Text('VIP Double-Knock'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => widget.controller.testAlertSignature('outage_storm'),
                        icon: const Icon(Icons.waves_rounded, size: 16, color: OpsColors.actNow),
                        label: const Text('Storm Sonar'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => widget.controller.testAlertSignature('blast_stalled'),
                        icon: const Icon(Icons.pause_circle_outline_rounded, size: 16, color: OpsColors.watch),
                        label: const Text('Blast Stall Tap'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => widget.controller.testAlertSignature('noc_watch'),
                        icon: const Icon(Icons.notifications_none_rounded, size: 16, color: OpsColors.fyi),
                        label: const Text('Watch Soft'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final msg = await widget.controller.createDemoVipCard(delayed: true);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                          }
                        },
                        icon: const Icon(Icons.bolt_rounded, size: 16),
                        label: const Text('Simulate VIP Card'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Tip for background phone lock-screen DND bypass: also set NTFY_URL in .env + subscribe in the free ntfy Android/iOS app (works even when Android Doze sleeps background sockets).',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Free LLM Failover Pipeline Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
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
                          const Icon(Icons.hub_outlined, color: OpsColors.healthy, size: 20),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text('Free LLM Failover Chain',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                          ),
                        ],
                      ),
                      if (llm != null)
                        SignalBadge(
                          label: 'PRIVACY: ${llm.privacyMode.toUpperCase()}',
                          color: OpsColors.healthy,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (llm == null)
                    const Text('Connect to inspect active LLM targets and cooldowns.')
                  else ...[
                    for (final p in llm.providerOrder)
                      if (llm.targets.any((t) => t.provider == p))
                        Builder(builder: (_) {
                          final ts = llm.targets.where((t) => t.provider == p).toList();
                          final cooling = llm.activeCooldowns.map((c) => c.providerModel).toSet();
                          final ready = ts.where((t) => !cooling.contains(t.targetKey)).length;
                          final keys = ts.map((t) => t.account).toSet().length;
                          final models = ts.map((t) => t.model).toSet().length;
                          final calls = llm.todayProviderCalls[p] ?? 0;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(p, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                                      Text(
                                        '$keys key${keys == 1 ? '' : 's'} · $models model${models == 1 ? '' : 's'} · $calls call${calls == 1 ? '' : 's'} today',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                SignalBadge(
                                  label: ready == ts.length ? 'READY' : '$ready/${ts.length} READY',
                                  color: ready == 0
                                      ? OpsColors.actNow
                                      : ready == ts.length
                                          ? OpsColors.healthy
                                          : OpsColors.watch,
                                ),
                              ],
                            ),
                          );
                        }),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Live Audit Trail
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.receipt_long_outlined, color: OpsColors.human, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Recent Audit Log (${audit.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (audit.isEmpty)
                    const Text('No audit events recorded yet.')
                  else
                    for (final entry in audit.take(25))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.createdAt.length >= 19
                                  ? entry.createdAt.substring(11, 19)
                                  : entry.createdAt,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontFeatures: const [FontFeature.tabularFigures()],
                                color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(entry.eventType,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700, fontSize: 12)),
                                  Text(
                                    entry.detailsJson,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
