import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';

class RulesStudioScreen extends StatefulWidget {
  final AppController controller;

  const RulesStudioScreen({super.key, required this.controller});

  @override
  State<RulesStudioScreen> createState() => _RulesStudioScreenState();
}

class _RulesStudioScreenState extends State<RulesStudioScreen> {
  bool _saving = false;
  final _nlCtrl = TextEditingController();
  bool _proposing = false;
  bool _recordingRule = false;
  RuleProposalPreview? _preview;

  @override
  void dispose() {
    _nlCtrl.dispose();
    super.dispose();
  }

  Future<void> _dictateRule() async {
    if (!NativeBridge.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Voice dictation runs natively on Android.')),
      );
      return;
    }
    if (_recordingRule) {
      setState(() => _recordingRule = false);
      final text = await widget.controller.stopVoiceAndTranscribe();
      if (text != null && text.isNotEmpty && mounted) {
        setState(() => _nlCtrl.text = text);
      }
    } else {
      final ok = await widget.controller.startVoiceCapture();
      if (ok && mounted) setState(() => _recordingRule = true);
    }
  }

  Future<void> _compileAndSimulate() async {
    final text = _nlCtrl.text.trim();
    if (text.length < 4) return;
    HapticFeedback.lightImpact();
    setState(() {
      _proposing = true;
      _preview = null;
    });
    try {
      final res = await widget.controller.proposeRuleFromEnglish(text);
      if (mounted) setState(() => _preview = res);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Compile error: $e')));
      }
    } finally {
      if (mounted) setState(() => _proposing = false);
    }
  }

  Future<void> _applyPreview() async {
    final p = _preview;
    if (p == null) return;
    setState(() => _saving = true);
    try {
      final msg = await widget.controller.applyProposedRule(p.proposal);
      if (mounted) {
        setState(() {
          _preview = null;
          _nlCtrl.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Apply error: $e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editEscalationDialog({EscalationRoute? existing}) async {
    final teamCtrl = TextEditingController(text: existing?.teamName ?? '');
    final kwCtrl = TextEditingController(text: existing?.keywords ?? '');
    final emailCtrl = TextEditingController(text: existing?.email ?? 'noc@nalosolutions.com');
    final wgCtrl = TextEditingController(text: existing?.whatsappGroup ?? '');
    final noteCtrl = TextEditingController(text: existing?.noteTemplate ?? '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add Escalation Route' : 'Edit Escalation Route'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: teamCtrl, decoration: const InputDecoration(labelText: 'Team / Owner Name')),
              const SizedBox(height: 8),
              TextField(
                controller: kwCtrl,
                decoration: const InputDecoration(
                  labelText: 'Trigger Keywords (comma-separated)',
                  hintText: 'nalopay, case opened, review',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Escalation Email'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: wgCtrl,
                decoration: const InputDecoration(labelText: 'WhatsApp Group Label'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: noteCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Default Escalation Note'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (teamCtrl.text.trim().length < 2 || kwCtrl.text.trim().length < 2) return;
              await widget.controller.saveEscalationRoute(
                id: existing?.id,
                teamName: teamCtrl.text.trim(),
                keywords: kwCtrl.text.trim(),
                email: emailCtrl.text.trim(),
                whatsappGroup: wgCtrl.text.trim(),
                noteTemplate: noteCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    teamCtrl.dispose();
    kwCtrl.dispose();
    emailCtrl.dispose();
    wgCtrl.dispose();
    noteCtrl.dispose();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Escalation route saved!')),
      );
    }
  }

  Map<String, dynamic> _cloneRules() {
    final src = widget.controller.rulesJson ?? <String, dynamic>{};
    return jsonDecode(jsonEncode(src)) as Map<String, dynamic>;
  }

  Future<void> _commitRules(Map<String, dynamic> updated) async {
    setState(() => _saving = true);
    try {
      final msg = await widget.controller.saveRules(updated);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Save failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editVipDialog({Map<String, dynamic>? existing, int? index}) async {
    final nameCtrl = TextEditingController(text: (existing?['name'] ?? '').toString());
    final emailsCtrl = TextEditingController(
      text: ((existing?['emails'] as List?) ?? const []).join(', '),
    );
    final hoursCtrl = TextEditingController(text: (existing?['active_hours'] ?? '06:00-22:00').toString());
    final instrCtrl = TextEditingController(
      text: (existing?['instructions'] ??
              'Acknowledge task requests in 1-2 short natural sentences without inventing ETAs.')
          .toString(),
    );
    final styleCtrl = TextEditingController(
      text: ((existing?['style_examples'] as List?) ??
              const ['Well noted Sir, checking this now and will update you shortly.'])
          .join('\n'),
    );
    var mode = (existing?['mode'] ?? 'auto_ack').toString();
    var replyAll = existing?['reply_all'] == true;
    var requireDirect = existing?['require_direct_or_mention'] != false;

    final saved = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(existing == null ? 'Add VIP Sender' : 'Edit VIP Sender'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'VIP Name (e.g. Boss / Lead)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: emailsCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Email(s) (comma-separated)',
                      hintText: 'boss@company.com',
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: mode,
                    decoration: const InputDecoration(labelText: 'VIP Mode'),
                    items: const [
                      DropdownMenuItem(value: 'auto_ack', child: Text('auto_ack (delayed auto-ack)')),
                      DropdownMenuItem(value: 'ask_first', child: Text('ask_first (always ask first)')),
                      DropdownMenuItem(value: 'draft_only', child: Text('draft_only (save Gmail draft)')),
                    ],
                    onChanged: (v) => setDlg(() => mode = v ?? 'auto_ack'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: hoursCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Active Hours (local TZ)',
                      hintText: '06:00-22:00 (blank = 24/7)',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Require To: or @mention'),
                    value: requireDirect,
                    onChanged: (v) => setDlg(() => requireDirect = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Reply-All'),
                    value: replyAll,
                    onChanged: (v) => setDlg(() => replyAll = v),
                  ),
                  TextField(
                    controller: instrCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Plain-English Instructions'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: styleCtrl,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Your Real Style Examples (1 per line)',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (index != null)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: OpsColors.actNow),
                onPressed: () => Navigator.of(ctx).pop({'__delete': true}),
                child: const Text('Delete'),
              ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final emails = emailsCtrl.text
                    .split(',')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toList();
                if (nameCtrl.text.trim().isEmpty || emails.isEmpty) return;
                final styles = styleCtrl.text
                    .split('\n')
                    .map((s) => s.trim())
                    .where((s) => s.isNotEmpty)
                    .toList();
                Navigator.of(ctx).pop({
                  'name': nameCtrl.text.trim(),
                  'emails': emails,
                  'domains': (existing?['domains'] as List?) ?? const [],
                  'mode': mode,
                  'reply_all': replyAll,
                  'require_direct_or_mention': requireDirect,
                  'max_acks_per_thread': (existing?['max_acks_per_thread'] ?? 1),
                  'active_days': (existing?['active_days'] as List?) ??
                      const ['mon', 'tue', 'wed', 'thu', 'fri'],
                  'active_hours': hoursCtrl.text.trim(),
                  'instructions': instrCtrl.text.trim(),
                  'style_examples': styles,
                });
              },
              child: const Text('Save & Hot-Reload'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    emailsCtrl.dispose();
    hoursCtrl.dispose();
    instrCtrl.dispose();
    styleCtrl.dispose();

    if (saved == null) return;
    final cloned = _cloneRules();
    final vips = List<Map<String, dynamic>>.from(
      ((cloned['vip_senders'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)),
    );
    if (saved['__delete'] == true && index != null) {
      vips.removeAt(index);
    } else if (index != null) {
      vips[index] = saved;
    } else {
      vips.add(saved);
    }
    cloned['vip_senders'] = vips;
    await _commitRules(cloned);
  }

  Future<void> _addHumanRuleDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final instrCtrl = TextEditingController();
    var action = 'ask';

    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Add Plain-English Rule'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Rule Name',
                      hintText: 'bank_outage_escalation',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'When should this trigger? (plain English)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: action,
                    decoration: const InputDecoration(labelText: 'Action (never auto-sends)'),
                    items: const [
                      DropdownMenuItem(value: 'ask', child: Text('ask (Draft + Approval Card)')),
                      DropdownMenuItem(value: 'draft', child: Text('draft (Save Gmail Draft only)')),
                      DropdownMenuItem(value: 'skip', child: Text('skip (Label only)')),
                    ],
                    onChanged: (v) => setDlg(() => action = v ?? 'ask'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: instrCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Drafting Instructions'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty || descCtrl.text.trim().isEmpty) return;
                Navigator.of(ctx).pop({
                  'name': nameCtrl.text.trim(),
                  'description': descCtrl.text.trim(),
                  'label': '1 NOC Act now',
                  'action': action,
                  'tone': 'concise, polite, professional',
                  'instructions': instrCtrl.text.trim(),
                });
              },
              child: const Text('Add & Hot-Reload'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    descCtrl.dispose();
    instrCtrl.dispose();

    if (created == null) return;
    final cloned = _cloneRules();
    final list = List<Map<String, dynamic>>.from(
      ((cloned['human_rules'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)),
    );
    list.add(created);
    cloned['human_rules'] = list;
    await _commitRules(cloned);
  }

  Future<void> _updateNocRuleTier(int idx, String newTier) async {
    final cloned = _cloneRules();
    final list = List<Map<String, dynamic>>.from(
      ((cloned['noc_rules'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)),
    );
    list[idx]['tier'] = newTier;
    list[idx]['notify_telegram'] = newTier != 'fyi';
    cloned['noc_rules'] = list;
    await _commitRules(cloned);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rules = widget.controller.rulesJson;
    if (rules == null) {
      final c = widget.controller;
      if (c.isLoading) {
        return Center(
          child: Semantics(
            label: 'Loading rules',
            child: const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.4)),
          ),
        );
      }
      final failed = c.errorMessage != null && c.errorMessage!.trim().isNotEmpty;
      return EmptyOpsState(
        icon: failed ? Icons.cloud_off_rounded : Icons.rule_folder_outlined,
        title: failed ? 'Can’t load your rules' : 'Rules not loaded yet',
        subtitle: failed
            ? 'Your Karl Duet server didn’t answer. Check it’s running, then try again.'
            : 'Load rules.yaml from your Karl Duet server to view and hot-reload it here.',
        action: FilledButton.icon(
          onPressed: () => c.refreshAll(),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(failed ? 'Try again' : 'Load rules'),
        ),
      );
    }

    final vips = ((rules['vip_senders'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final humanRules = ((rules['human_rules'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final nocRules = ((rules['noc_rules'] as List?) ?? const []).cast<Map<String, dynamic>>();

    return RefreshIndicator(
      onRefresh: () => widget.controller.refreshAll(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          if (_saving) const Padding(padding: EdgeInsets.only(bottom: 12), child: LinearProgressIndicator()),

          // Feature #3: Plain-English Rule Builder + Live 100-Email Dry-Run Simulator
          const SectionKicker(title: 'Plain-English Rule Builder + Dry-Run'),
          const SizedBox(height: 8),
          GlassCard(
            accentBorder: OpsColors.accent,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _nlCtrl,
                  minLines: 2,
                  maxLines: 3,
                  decoration: InputDecoration(
                    hintText: 'e.g. "Promote any FirstBankGH alert to Act Now" or "Mute USSD alerts to FYI"',
                    suffixIcon: IconButton(
                      tooltip: _recordingRule ? 'Stop voice' : 'Speak rule',
                      icon: Icon(
                        _recordingRule ? Icons.stop_circle_rounded : Icons.mic_none_rounded,
                        color: _recordingRule ? OpsColors.actNow : OpsColors.accent,
                      ),
                      onPressed: _dictateRule,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _proposing ? null : _compileAndSimulate,
                    icon: _proposing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Icon(Icons.science_outlined, size: 16),
                    label: const Text(
                      'Compile & Dry-Run (100 emails)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (_preview != null) ...[
                  const SizedBox(height: 14),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  Text(_preview!.explanation, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      SignalBadge(
                        label: '${_preview!.matchedCount}/${_preview!.totalScanned} MATCHED',
                        color: OpsColors.human,
                      ),
                      SignalBadge(
                        label: '${_preview!.changedCount} WOULD RE-TIER',
                        color: OpsColors.accent,
                      ),
                      for (final e in _preview!.transitions.entries)
                        SignalBadge(label: '${e.key}: ${e.value}', color: OpsColors.watch),
                    ],
                  ),
                  if (_preview!.samples.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final s in _preview!.samples.take(4))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '· ${s.subject} (${s.oldTier} → ${s.newTier})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: OpsColors.fyi),
                        ),
                      ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _saving ? null : _applyPreview,
                        icon: const Icon(Icons.check_rounded, size: 16),
                        label: const Text('Apply & Hot-Reload'),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _preview = null),
                        child: const Text('Discard'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),

          // VIP Senders
          Row(
            children: [
              const Icon(Icons.star_rounded, color: OpsColors.vip, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text('VIP / Boss Senders (${vips.length})',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => _editVipDialog(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add VIP'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < vips.length; i++) ...[
            Card(
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                title: Row(
                  children: [
                    Flexible(
                      child: Text((vips[i]['name'] ?? 'VIP').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(width: 8),
                    SignalBadge(
                      label: (vips[i]['mode'] ?? 'auto_ack').toString().toUpperCase(),
                      color: OpsColors.vip,
                    ),
                  ],
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(((vips[i]['emails'] as List?) ?? const []).join(', ')),
                      const SizedBox(height: 2),
                      Text(
                        'Hours: ${(vips[i]['active_hours'] ?? '24/7')} · '
                        '${((vips[i]['style_examples'] as List?) ?? const []).length} style sample(s)',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
                trailing: const Icon(Icons.edit_outlined, semanticLabel: 'Edit VIP'),
                onTap: () => _editVipDialog(existing: vips[i], index: i),
              ),
            ),
            const SizedBox(height: 8),
          ],

          const SizedBox(height: 18),
          // Plain-English Human Rules
          Row(
            children: [
              const Icon(Icons.psychology_outlined, color: OpsColors.human, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Plain-English Human Rules (${humanRules.length})',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _addHumanRuleDialog,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add Rule'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final hr in humanRules) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text((hr['name'] ?? '').toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        const SizedBox(width: 8),
                        SignalBadge(
                          label: (hr['action'] ?? 'ask').toString().toUpperCase(),
                          color: OpsColors.human,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text((hr['description'] ?? '').toString(), style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],

          const SizedBox(height: 18),
          // Zero-token NOC Rules
          Row(
            children: [
              const Icon(Icons.shield_outlined, color: OpsColors.healthy, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Zero-Token NOC Rules (${nocRules.length})',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Tap any rule tier pill to re-tier instantly (hot-reloads config/rules.yaml).',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < nocRules.length; i++) ...[
            Card(
              child: ListTile(
                dense: true,
                title: Text((nocRules[i]['name'] ?? '').toString(),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  ((nocRules[i]['subject_patterns'] as List?) ?? const []).join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: 'Change tier',
                  initialValue: (nocRules[i]['tier'] ?? 'fyi').toString(),
                  onSelected: (tier) => _updateNocRuleTier(i, tier),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'act_now', child: Text('1 NOC Act now')),
                    PopupMenuItem(value: 'watch', child: Text('2 NOC Watch')),
                    PopupMenuItem(value: 'fyi', child: Text('3 NOC FYI')),
                  ],
                  child: SignalBadge(
                    label: OpsColors.labelForCategory((nocRules[i]['tier'] ?? 'fyi').toString()),
                    color: OpsColors.forCategory((nocRules[i]['tier'] ?? 'fyi').toString()),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 20),

          // Feature #5: Smart Escalation Directory
          SectionKicker(
            title: 'Smart Escalation Directory (${widget.controller.escalations.length})',
            trailing: TextButton.icon(
              onPressed: () => _editEscalationDialog(),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Add Team'),
            ),
          ),
          const SizedBox(height: 6),
          for (final route in widget.controller.escalations) ...[
            Card(
              child: ListTile(
                dense: true,
                title: Text(route.teamName, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  '${route.email} · ${route.keywords}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit team',
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      onPressed: () => _editEscalationDialog(existing: route),
                    ),
                    IconButton(
                      tooltip: 'Delete team',
                      icon: const Icon(Icons.delete_outline_rounded, size: 18, color: OpsColors.actNow),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final msg = await widget.controller.deleteEscalationRoute(route.id);
                        if (mounted) {
                          messenger.showSnackBar(SnackBar(content: Text(msg)));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }
}
