import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../widgets/calm.dart';
import 'work_pages.dart' show confirmRemoval;

/// Who comes first, what is filed, and who a problem goes to. A new rule is said in plain words and
/// shown on past mail before it counts.
class RulesPage extends StatefulWidget {
  final AppController controller;

  const RulesPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RulesPage(controller: c)));

  @override
  State<RulesPage> createState() => _RulesPageState();
}

const _levels = {'act_now': 'Urgent', 'watch': 'Worth watching', 'fyi': 'Routine'};
const _vipModes = {
  'auto_ack': 'Answers “on it” by itself, after a pause',
  'ask_first': 'Asks you before every answer',
  'draft_only': 'Only writes a draft',
};
const _ruleActions = {'ask': 'Write a reply and ask me', 'draft': 'Only write a draft', 'skip': 'Only sort it'};

class _RulesPageState extends State<RulesPage> {
  AppController get _c => widget.controller;

  List<Map<String, dynamic>> _list(String key) =>
      [for (final e in (_c.rulesJson?[key] as List?) ?? const []) Map<String, dynamic>.from(e as Map)];

  /// Saves one list of the rules, leaving the others as they are.
  Future<bool> _save(String key, List<Map<String, dynamic>> items, String said) => attempt(context, () async {
        final all = jsonDecode(jsonEncode(_c.rulesJson)) as Map<String, dynamic>;
        all[key] = items;
        await _c.saveRules(all);
        return said;
      });

  Future<void> _newRule() async {
    final text = await askForText(
      context,
      title: 'Tell me a rule',
      intro: 'Say it in your own words. I show what it would have done to your last 100 mails before it counts.',
      label: 'The rule',
      button: 'Show me what it does',
      examples: const ['Treat every alert from First Bank as urgent', 'USSD alerts are routine'],
    );
    if (text == null || !mounted) return;
    await showCalmSheet<void>(
      context,
      title: 'What this rule does',
      builder: (_) => _RulePreview(controller: _c, words: text),
    );
  }

  Future<void> _editVip(List<Map<String, dynamic>> vips, [int? at]) async {
    final saved = await showCalmSheet<Map<String, dynamic>>(
      context,
      title: at == null ? 'Who comes first?' : 'Change ${vips[at]['name']}',
      builder: (_) => _VipForm(old: at == null ? null : vips[at]),
    );
    if (saved == null || !mounted) return;
    await _save(
      'vip_senders',
      at == null ? [...vips, saved] : [for (final (i, v) in vips.indexed) i == at ? saved : v],
      '${saved['name']} comes first.',
    );
  }

  Future<void> _removeVip(List<Map<String, dynamic>> vips, int at) async {
    if (await confirmRemoval(context, '${vips[at]['name']} from your VIPs') && mounted) {
      await _save('vip_senders', [...vips]..removeAt(at), 'Removed.');
    }
  }

  Future<void> _setLevel(List<Map<String, dynamic>> rules, int at) async {
    final now = rules[at]['tier'];
    final picked = await showCalmSheet<String>(
      context,
      title: 'How much does this matter?',
      builder: (context) => Column(
        children: [
          for (final MapEntry(:key, :value) in _levels.entries)
            LinkRow(
              title: value,
              detail: const {
                'act_now': 'Wakes you, day and night.',
                'watch': 'A soft notification.',
                'fyi': 'Filed without a sound.',
              }[key],
              trailing: key == now ? const Icon(Icons.check_rounded, size: 22) : const SizedBox.shrink(),
              onTap: () => Navigator.of(context).pop(key),
            ),
        ],
      ),
    );
    if (picked == null || picked == now || !mounted) return;
    rules[at] = {...rules[at], 'tier': picked, 'notify_telegram': picked != 'fyi'};
    await _save('noc_rules', rules, 'Now ${_levels[picked]!.toLowerCase()}.');
  }

  Future<void> _editTeam([EscalationRoute? old]) => showCalmSheet<void>(
        context,
        title: old == null ? 'Who takes care of it?' : 'Change ${old.teamName}',
        builder: (_) => _TeamForm(controller: _c, old: old),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          if (_c.rulesJson == null) {
            return CalmPage(
              title: 'VIPs and rules',
              onRefresh: _c.loadRest,
              children: const [Placeholders(rows: 5)],
            );
          }
          final vips = _list('vip_senders'), human = _list('human_rules'), alerts = _list('noc_rules');
          Widget add(String text, VoidCallback onPressed) => TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onPressed,
                child: Text(text),
              );
          Widget remove(String what, VoidCallback onPressed) => IconButton(
                tooltip: 'Remove $what',
                onPressed: onPressed,
                icon: Icon(Icons.delete_outline_rounded, size: 20, color: mutedOf(context)),
              );
          return CalmPage(
            title: 'VIPs and rules',
            onRefresh: _c.loadRest,
            children: [
              const SizedBox(height: 8),
              OfferButton(text: 'Tell me a new rule', onPressed: _newRule),
              SectionTitle('VIPs', trailing: add('Add', () => _editVip(vips))),
              if (vips.isEmpty)
                Text(
                  'Nobody yet. Mail from a VIP comes first and is never missed.',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                ),
              for (final (i, v) in vips.indexed)
                LinkRow(
                  title: '${v['name']}',
                  detail: '${((v['emails'] as List?) ?? const []).join(', ')}\n${_vipModes[v['mode']] ?? ''}',
                  onTap: () => _editVip(vips, i),
                  trailing: remove('${v['name']}', () => _removeVip(vips, i)),
                ),
              SectionTitle('For mail from people'),
              for (final (i, r) in human.indexed)
                LinkRow(
                  title: '${r['description'] ?? r['name']}',
                  detail: _ruleActions[r['action']] ?? '',
                  trailing: remove('this rule', () async {
                    if (await confirmRemoval(context, 'this rule') && mounted) {
                      await _save('human_rules', [...human]..removeAt(i), 'Removed.');
                    }
                  }),
                ),
              const SectionTitle('For alerts'),
              Text(
                'Tap one to change how much it matters.',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
              ),
              for (final (i, r) in alerts.indexed)
                LinkRow(
                  title: '${r['name']}'.replaceAll('_', ' '),
                  trailing: Text(
                    _levels[r['tier']] ?? '',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: r['tier'] == 'act_now' ? badOf(context) : mutedOf(context),
                        ),
                  ),
                  onTap: () => _setLevel(alerts, i),
                ),
              SectionTitle('Who to pass problems to', trailing: add('Add', _editTeam)),
              for (final t in _c.escalations)
                LinkRow(
                  title: t.teamName,
                  detail: 'For ${t.keywords}',
                  onTap: () => _editTeam(t),
                  trailing: remove(t.teamName, () async {
                    if (await confirmRemoval(context, t.teamName) && context.mounted) {
                      await attempt(context, () => _c.deleteEscalationRoute(t.id));
                    }
                  }),
                ),
            ],
          );
        },
      );
}

class _RulePreview extends StatefulWidget {
  final AppController controller;
  final String words;

  const _RulePreview({required this.controller, required this.words});

  @override
  State<_RulePreview> createState() => _RulePreviewState();
}

class _RulePreviewState extends State<_RulePreview> {
  late Future<RuleProposalPreview> _look = widget.controller.proposeRuleFromEnglish(widget.words);

  static String _level(String t) => _levels[t.replaceFirst('noc_', '')] ?? t;

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _look,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const WorkingLine(text: 'Trying it on your last 100 mails…');
          }
          if (snap.hasError) {
            return Notice(
              icon: Icons.error_outline_rounded,
              text: 'I could not turn that into a rule.',
              action: 'Try again',
              onAction: () => setState(() => _look = widget.controller.proposeRuleFromEnglish(widget.words)),
            );
          }
          final p = snap.data!;
          final theme = Theme.of(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(p.explanation, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
              const SizedBox(height: 10),
              Text(
                p.matchedCount == 0
                    ? 'None of your last ${p.totalScanned} mails fit it.'
                    : 'Of your last ${p.totalScanned} mails, ${p.matchedCount} fit it and ${p.changedCount} would be '
                        'sorted differently.',
                style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
              ),
              for (final s in p.samples.take(4))
                LinkRow(title: s.subject, detail: '${_level(s.oldTier)}, would be ${_level(s.newTier).toLowerCase()}'),
              const SizedBox(height: 16),
              OfferButton(
                text: 'Use this rule',
                onPressed: () async {
                  final ok = await attempt(context, () async {
                    await widget.controller.applyProposedRule(p.proposal);
                    return 'From now on.';
                  });
                  if (ok && context.mounted) Navigator.of(context).pop();
                },
              ),
            ],
          );
        },
      );
}

class _VipForm extends StatefulWidget {
  final Map<String, dynamic>? old;

  const _VipForm({this.old});

  @override
  State<_VipForm> createState() => _VipFormState();
}

class _VipFormState extends State<_VipForm> {
  late final Map<String, dynamic> _old = widget.old ?? const {};
  late final _name = TextEditingController(text: '${_old['name'] ?? ''}');
  late final _emails = TextEditingController(text: ((_old['emails'] as List?) ?? const []).join(', '));
  late final _hours = TextEditingController(text: '${_old['active_hours'] ?? '06:00-22:00'}');
  late final _how = TextEditingController(text: '${_old['instructions'] ?? ''}');
  late final _style = TextEditingController(text: ((_old['style_examples'] as List?) ?? const []).join('\n'));
  late String _mode = '${_old['mode'] ?? 'ask_first'}';
  late bool _all = _old['reply_all'] == true;
  late bool _direct = _old['require_direct_or_mention'] != false;

  @override
  void dispose() {
    for (final c in [_name, _emails, _hours, _how, _style]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _split(TextEditingController c, String by) =>
      [for (final s in c.text.split(by)) if (s.trim().isNotEmpty) s.trim()];

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _emails,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Mail addresses', helperText: 'With commas between them'),
          ),
          const SizedBox(height: 12),
          RadioGroup<String>(
            groupValue: _mode,
            onChanged: (m) => setState(() => _mode = m ?? _mode),
            child: Column(
              children: [
                for (final MapEntry(:key, :value) in _vipModes.entries)
                  MergeSemantics(
                    child: LinkRow(title: value, trailing: Radio(value: key), onTap: () => setState(() => _mode = key)),
                  ),
              ],
            ),
          ),
          SwitchRow(
            title: 'Only when it is meant for me',
            detail: 'Sent to you or naming you, not just a copy.',
            value: _direct,
            onChanged: (v) => setState(() => _direct = v),
          ),
          SwitchRow(title: 'Answer everyone in the mail', value: _all, onChanged: (v) => setState(() => _all = v)),
          const SizedBox(height: 10),
          TextField(
            controller: _hours,
            decoration: const InputDecoration(labelText: 'Between these hours', helperText: 'Leave empty for day and night'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _how,
            minLines: 2,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'How to answer them', alignLabelWithHint: true),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _style,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Answers you have sent before',
              helperText: 'One on each line. I copy the style.',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_name, _emails]),
            builder: (context, _) => OfferButton(
              text: 'Save',
              onPressed: _name.text.trim().isEmpty || !_emails.text.contains('@')
                  ? null
                  : () => Navigator.of(context).pop({
                        'domains': const [],
                        'max_acks_per_thread': 1,
                        'active_days': const ['mon', 'tue', 'wed', 'thu', 'fri'],
                        ..._old,
                        'name': _name.text.trim(),
                        'emails': _split(_emails, ','),
                        'mode': _mode,
                        'reply_all': _all,
                        'require_direct_or_mention': _direct,
                        'active_hours': _hours.text.trim(),
                        'instructions': _how.text.trim(),
                        'style_examples': _split(_style, '\n'),
                      }),
            ),
          ),
        ],
      );
}

class _TeamForm extends StatefulWidget {
  final AppController controller;
  final EscalationRoute? old;

  const _TeamForm({required this.controller, this.old});

  @override
  State<_TeamForm> createState() => _TeamFormState();
}

class _TeamFormState extends State<_TeamForm> {
  late final _team = TextEditingController(text: widget.old?.teamName ?? '');
  late final _words = TextEditingController(text: widget.old?.keywords ?? '');
  late final _email = TextEditingController(text: widget.old?.email ?? '');
  late final _group = TextEditingController(text: widget.old?.whatsappGroup ?? '');
  late final _note = TextEditingController(text: widget.old?.noteTemplate ?? '');

  @override
  void dispose() {
    for (final c in [_team, _words, _email, _group, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await attempt(context, () async {
      await widget.controller.saveEscalationRoute(
        id: widget.old?.id,
        teamName: _team.text.trim(),
        keywords: _words.text.trim(),
        email: _email.text.trim(),
        whatsappGroup: _group.text.trim(),
        noteTemplate: _note.text.trim(),
      );
      return 'Saved.';
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: _team, decoration: const InputDecoration(labelText: 'Person or team')),
          const SizedBox(height: 10),
          TextField(
            controller: _words,
            decoration: const InputDecoration(labelText: 'For problems with', helperText: 'Words, with commas between them'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Mail address'),
          ),
          const SizedBox(height: 10),
          TextField(controller: _group, decoration: const InputDecoration(labelText: 'WhatsApp group (optional)')),
          const SizedBox(height: 10),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What to tell them (optional)', alignLabelWithHint: true),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_team, _words, _email]),
            builder: (context, _) => OfferButton(
              text: 'Save',
              onPressed: _team.text.trim().length < 2 || _words.text.trim().length < 2 || !_email.text.contains('@')
                  ? null
                  : _save,
            ),
          ),
        ],
      );
}
