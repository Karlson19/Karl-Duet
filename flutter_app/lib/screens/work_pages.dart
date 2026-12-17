import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../widgets/calm.dart';
import 'alerts_screen.dart' show ServiceRow;

/// The pages behind Alerts and More: handovers, reports, what Jarvis watches, remembers and plans around.

Future<void> _push(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

Widget _addButton(String text, VoidCallback onPressed) =>
    Padding(padding: const EdgeInsets.only(bottom: 8), child: OfferButton(text: text, onPressed: onPressed));

Widget _removeButton(BuildContext context, String what, VoidCallback onPressed) => IconButton(
      tooltip: 'Remove $what',
      onPressed: onPressed,
      icon: Icon(Icons.delete_outline_rounded, size: 20, color: mutedOf(context)),
    );

/// Asks before something that can't be undone.
Future<bool> confirmRemoval(BuildContext context, String what) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove $what?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Remove')),
        ],
      ),
    ) ??
    false;

// --- Texts to pass on -----------------------------------------------------------------------------

Future<void> showHandover(BuildContext context, AppController c) => showReport(
      context,
      title: 'Shift handover',
      load: () async => (await c.fetchHandover(hours: 12)).reportText,
      onSpeak: c.speakText,
    );

Future<void> showWrapUp(BuildContext context, AppController c) => showReport(
      context,
      title: 'End of the day',
      load: () async => (await c.api.getEodWrapup()).whatsappText,
      onSpeak: c.speakText,
    );

Future<void> showCatchUp(BuildContext context, AppController c) => showReport(
      context,
      title: 'While you were away',
      load: () async {
        final got = await c.fetchCatchup(hours: 8);
        final lines = [
          'In the last 8 hours ${amount(got.totalProcessed)} mails came in. ${amount(got.fyiFiltered)} were routine and are filed.',
          if (got.vipHighlights.isNotEmpty) ...[
            '',
            'From your VIPs:',
            for (final v in got.vipHighlights) '- ${v['subject']} (${v['sender']})',
          ],
          '',
          if (got.activeIncidents.isEmpty)
            'Nothing is broken right now.'
          else ...[
            'Still open:',
            for (final i in got.activeIncidents) '- ${i.title} (${i.occurrenceCount} alerts)',
          ],
          if (got.recoveredIncidents.isNotEmpty) ...[
            '',
            'Came back by itself:',
            for (final i in got.recoveredIncidents) '- ${i.title}',
          ],
        ];
        return lines.join('\n');
      },
      onSpeak: c.speakText,
    );

Future<void> showMorningUpdate(BuildContext context, AppController c) => showReport(
      context,
      title: 'Update for your boss',
      load: () async {
        final b = await c.api.getPreShiftBrief();
        return b.proactiveWhatsapp.isNotEmpty ? b.proactiveWhatsapp : b.proactiveBossUpdate;
      },
      onSpeak: c.speakText,
    );

// --- Sites and services ---------------------------------------------------------------------------

class MonitorsPage extends StatefulWidget {
  final AppController controller;

  const MonitorsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, MonitorsPage(controller: c));

  @override
  State<MonitorsPage> createState() => _MonitorsPageState();
}

class _MonitorsPageState extends State<MonitorsPage> {
  bool _checking = false;

  AppController get _c => widget.controller;

  Future<void> _check() async {
    setState(() => _checking = true);
    await attempt(context, _c.checkMonitorsNow);
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _edit([MonitoredEndpoint? old]) => showCalmSheet<void>(
        context,
        title: old == null ? 'Watch a site or service' : 'Change ${old.name}',
        builder: (_) => _MonitorForm(controller: _c, old: old),
      );

  Future<void> _remove(MonitoredEndpoint m) async {
    if (await confirmRemoval(context, m.name) && mounted) {
      await attempt(context, () => _c.deleteMonitor(m.id));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _c,
        builder: (context, _) => CalmPage(
          title: 'Sites and services',
          intro: 'Your server checks these every minute and wakes you when one goes down.',
          onRefresh: _c.refreshAll,
          actions: [
            if (_c.monitors.isNotEmpty)
              TextButton(onPressed: _checking ? null : _check, child: Text(_checking ? 'Checking…' : 'Check now')),
          ],
          children: [
            _addButton('Add a site or service', _edit),
            for (final m in _c.monitors)
              ServiceRow(item: m, onTap: () => _edit(m), trailing: _removeButton(context, m.name, () => _remove(m))),
          ],
        ),
      );
}

class _MonitorForm extends StatefulWidget {
  final AppController controller;
  final MonitoredEndpoint? old;

  const _MonitorForm({required this.controller, this.old});

  @override
  State<_MonitorForm> createState() => _MonitorFormState();
}

class _MonitorFormState extends State<_MonitorForm> {
  late final _name = TextEditingController(text: widget.old?.name ?? '');
  late final _url = TextEditingController(text: widget.old?.url ?? 'https://');
  late final _code = TextEditingController(text: '${widget.old?.expectedStatus ?? 200}');

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await attempt(context, () async {
      await widget.controller.saveMonitor(
        id: widget.old?.id,
        name: _name.text.trim(),
        url: _url.text.trim(),
        expectedStatus: int.tryParse(_code.text.trim()) ?? 200,
      );
      return 'Watching ${_name.text.trim()}.';
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 10),
          TextField(
            controller: _url,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Web address to check'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _code,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Answer it should give', helperText: '200 means all is well'),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_name, _url]),
            builder: (context, _) => OfferButton(
              text: 'Save and check it',
              onPressed: _name.text.trim().length > 1 && RegExp(r'^https?://\S{3,}').hasMatch(_url.text.trim())
                  ? _save
                  : null,
            ),
          ),
        ],
      );
}

// --- Watches --------------------------------------------------------------------------------------

class MissionsPage extends StatelessWidget {
  final AppController controller;

  const MissionsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, MissionsPage(controller: c));

  Future<void> _add(BuildContext context) async {
    final text = await askForText(
      context,
      title: 'What should I watch?',
      intro: 'Say it the way you would tell a colleague. I look at every mail and every check until it happens.',
      label: 'Watch for',
      button: 'Start watching',
      examples: const [
        'Tell me if delivery for a bank drops below 80% twice in 6 hours',
        'Tell me if the same server fails again in the next 12 hours',
        'Tell me if a campaign stops moving tonight',
      ],
    );
    if (text == null || !context.mounted) return;
    await attempt(context, () async {
      await controller.createWatchMission(instruction: text);
      return 'Watching. I tell you when it happens.';
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => CalmPage(
          title: 'Watching for you',
          onRefresh: controller.loadRest,
          children: [
            _addButton('Watch something new', () => _add(context)),
            if (controller.missions.isEmpty)
              const Nothing(title: 'Nothing to watch yet', detail: 'Say what to look out for, and sleep while I do it.'),
            for (final m in controller.missions)
              LinkRow(
                title: m.naturalInstruction.isNotEmpty ? m.naturalInstruction : m.title,
                detail: switch (m.status) {
                  'triggered' => 'It happened ${agoInWords(m.triggeredAt)}. ${m.lastMatchSummary}',
                  'active' => [
                      m.expiresAt == null
                          ? 'Watching'
                          : 'Watching until ${untilWhen(m.expiresAt!)}',
                      if (m.hitCount > 0) 'seen ${m.hitCount} of ${m.minHits} times',
                    ].join(', '),
                  'expired' => 'Time is up, it did not happen.',
                  _ => 'Stopped.',
                },
                trailing: m.status == 'active'
                    ? TextButton(
                        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                        onPressed: () => attempt(context, () async {
                          await controller.cancelWatchMission(m.id);
                          return 'Stopped watching.';
                        }),
                        child: const Text('Stop'),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      );
}

// --- Planned work ---------------------------------------------------------------------------------

class PlannedWorkPage extends StatelessWidget {
  final AppController controller;

  const PlannedWorkPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, PlannedWorkPage(controller: c));

  String _when(OpsEventItem e) {
    if (e.startsAt == null) return '';
    final from = e.startsAt!.toLocal(), to = e.endsAt?.toLocal();
    final day = DateFormat('EEEE d MMMM, HH:mm').format(from);
    if (to == null) return day;
    final sameDay = from.year == to.year && from.month == to.month && from.day == to.day;
    return '$day to ${DateFormat(sameDay ? 'HH:mm' : 'EEEE HH:mm').format(to)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => CalmPage(
          title: 'Planned work',
          intro: 'I find these in your mail, and you can add your own. While work is planned I do not wake you for it.',
          onRefresh: controller.loadRest,
          actions: [
            TextButton(
              onPressed: () => attempt(context, () async {
                final n = await controller.scanOpsEvents();
                return n == 0 ? 'Nothing new in your mail.' : 'Found $n in your mail.';
              }),
              child: const Text('Look in my mail'),
            ),
          ],
          children: [
            _addButton(
              'Plan something',
              () => showCalmSheet<void>(context, title: 'Plan something', builder: (_) => _EventForm(controller: controller)),
            ),
            if (controller.opsEvents.isEmpty)
              const Nothing(title: 'Nothing planned', detail: 'Maintenance notices and deadlines from your mail show up here.'),
            for (final e in controller.opsEvents)
              LinkRow(
                icon: e.kind == 'deadline' ? Icons.flag_outlined : Icons.construction_outlined,
                title: e.title,
                detail: [
                  if (e.isActiveNow) 'Going on now',
                  if (e.entity.isNotEmpty && e.entity != 'General') e.entity,
                  _when(e),
                  if (e.silenceAlerts) 'alarms are quiet',
                ].where((t) => t.isNotEmpty).join(', '),
                trailing: _removeButton(context, e.title, () async {
                  if (await confirmRemoval(context, e.title) && context.mounted) {
                    await attempt(context, () async {
                      await controller.deleteOpsEvent(e.id);
                      return 'Removed.';
                    });
                  }
                }),
              ),
          ],
        ),
      );
}

class _EventForm extends StatefulWidget {
  final AppController controller;

  const _EventForm({required this.controller});

  @override
  State<_EventForm> createState() => _EventFormState();
}

class _EventFormState extends State<_EventForm> {
  final _title = TextEditingController(), _about = TextEditingController();
  DateTime _from = DateTime.now();
  int _hours = 2;
  bool _deadline = false;
  bool _quiet = true;

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final day = await showDatePicker(
      context: context,
      initialDate: _from,
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_from));
    if (time == null || !mounted) return;
    setState(() => _from = DateTime(day.year, day.month, day.day, time.hour, time.minute));
  }

  Future<void> _save() async {
    final ok = await attempt(context, () async {
      await widget.controller.createOpsEvent(
        kind: _deadline ? 'deadline' : 'maintenance',
        title: _title.text.trim(),
        entity: _about.text.trim().isEmpty ? 'General' : _about.text.trim(),
        startsAt: _from.toUtc().toIso8601String(),
        endsAt: _from.add(Duration(hours: _hours)).toUtc().toIso8601String(),
        silenceAlerts: !_deadline && _quiet,
      );
      return 'Planned.';
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Maintenance')),
              ButtonSegment(value: true, label: Text('Deadline')),
            ],
            selected: {_deadline},
            onSelectionChanged: (s) => setState(() => _deadline = s.first),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What is planned'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _about,
            decoration: const InputDecoration(labelText: 'Which server, client or network (optional)'),
          ),
          LinkRow(title: _deadline ? 'When it is due' : 'Starts', detail: DateFormat('EEEE d MMMM, HH:mm').format(_from), onTap: _pickStart),
          if (!_deadline) ...[
            LinkRow(
              title: 'Takes',
              detail: _hours == 1 ? 'One hour' : '$_hours hours',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Shorter',
                    onPressed: _hours > 1 ? () => setState(() => _hours--) : null,
                    icon: const Icon(Icons.remove_rounded),
                  ),
                  IconButton(
                    tooltip: 'Longer',
                    onPressed: _hours < 72 ? () => setState(() => _hours++) : null,
                    icon: const Icon(Icons.add_rounded),
                  ),
                ],
              ),
            ),
            SwitchRow(title: 'Keep alarms quiet meanwhile', value: _quiet, onChanged: (v) => setState(() => _quiet = v)),
          ],
          const SizedBox(height: 14),
          ValueListenableBuilder(
            valueListenable: _title,
            builder: (context, v, _) =>
                OfferButton(text: 'Save', onPressed: v.text.trim().length < 2 ? null : _save),
          ),
        ],
      );
}

// --- Reminders ------------------------------------------------------------------------------------

class RemindersPage extends StatelessWidget {
  final AppController controller;

  const RemindersPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, RemindersPage(controller: c));

  Future<void> _add(BuildContext context) async {
    final text = await askForText(
      context,
      title: 'What should I remind you of?',
      label: 'Remind me',
      button: 'Remember it',
      examples: const ['Call the bank tomorrow at 9', 'Check the logs in 30 minutes', 'Pay the internet bill on Friday'],
    );
    if (text == null || !context.mounted) return;
    await attempt(context, () async {
      final t = await controller.addPersonalTask(text);
      return t.remindAt == null ? 'On your list.' : 'I remind you ${_dueText(t.remindAt!)}.';
    });
  }

  static String _dueText(DateTime at) {
    final t = at.toLocal(), n = DateTime.now();
    final days = DateTime(t.year, t.month, t.day).difference(DateTime(n.year, n.month, n.day)).inDays;
    return switch (days) {
      0 => 'today at ${DateFormat('HH:mm').format(t)}',
      1 => 'tomorrow at ${DateFormat('HH:mm').format(t)}',
      _ => 'on ${DateFormat('EEEE d MMMM, HH:mm').format(t)}',
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => CalmPage(
          title: 'Reminders',
          onRefresh: controller.loadRest,
          children: [
            _addButton('Add a reminder', () => _add(context)),
            if (controller.personalTasks.isEmpty)
              const Nothing(title: 'Nothing to remember', detail: 'You can also just say “remind me to call Ama at five”.'),
            for (final t in controller.personalTasks)
              LinkRow(
                title: t.title,
                detail: t.remindAt == null
                    ? t.notes
                    : '${t.remindAt!.isBefore(DateTime.now()) ? 'Was due' : 'Due'} ${_dueText(t.remindAt!)}',
                trailing: IconButton(
                  tooltip: 'Done',
                  onPressed: () async {
                    HapticFeedback.mediumImpact();
                    try {
                      await controller.completePersonalTask(t.id);
                      if (context.mounted) {
                        say(context, 'Done.', undo: () => controller.completePersonalTask(t.id, done: false));
                      }
                    } catch (_) {
                      if (context.mounted) say(context, "That didn't work. Try again.");
                    }
                  },
                  icon: const Icon(Icons.radio_button_unchecked_rounded, size: 24),
                ),
              ),
          ],
        ),
      );
}

// --- Fixes and people -----------------------------------------------------------------------------

class KnowHowPage extends StatelessWidget {
  final AppController controller;

  const KnowHowPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, KnowHowPage(controller: c));

  Future<void> _edit(BuildContext context, [RunbookNote? old]) => showCalmSheet<void>(
        context,
        title: old == null ? 'How to fix something' : 'Change this fix',
        builder: (_) => _FixForm(controller: controller, old: old),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => CalmPage(
          title: 'Fixes and people',
          intro: 'Write a fix down once. When the same alert comes again, I show it and use it in the reply.',
          onRefresh: controller.loadRest,
          children: [
            _addButton('Add a fix', () => _edit(context)),
            for (final n in controller.runbooks)
              LinkRow(
                title: n.title,
                detail: 'For ${n.keyword}. ${n.steps}',
                onTap: () => _edit(context, n),
                trailing: _removeButton(context, n.title, () async {
                  if (await confirmRemoval(context, n.title) && context.mounted) {
                    await attempt(context, () => controller.deleteRunbookNote(n.id));
                  }
                }),
              ),
            SectionTitle(
              'Who knows what',
              trailing: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: () => attempt(context, () async {
                  final n = await controller.mineTribalKnowledge();
                  return n == 0 ? 'Nothing new in your mail.' : 'Learned $n from your mail.';
                }),
                child: const Text('Learn from mail'),
              ),
            ),
            if (controller.tribalOwners.isEmpty)
              Text(
                'From your mail I learn which colleague looks after which server, bank or network.',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
              ),
            for (final t in controller.tribalOwners.take(30))
              LinkRow(
                title: t.ownerName,
                detail: '${t.topicLabel}, ${t.mentionCount} mails',
                trailing: IconButton(
                  tooltip: 'Copy the address of ${t.ownerName}',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: t.ownerEmail));
                    say(context, 'Copied the address.');
                  },
                  icon: Icon(Icons.copy_rounded, size: 18, color: mutedOf(context)),
                ),
              ),
          ],
        ),
      );
}

/// Writes a fix down straight from the mail it belongs to.
Future<void> showFixForm(BuildContext context, AppController c, {String keywords = '', String title = ''}) =>
    showCalmSheet<void>(
      context,
      title: 'How it was fixed',
      builder: (_) => _FixForm(controller: c, keywords: keywords, title: title),
    );

class _FixForm extends StatefulWidget {
  final AppController controller;
  final RunbookNote? old;
  final String keywords;
  final String title;

  const _FixForm({required this.controller, this.old, this.keywords = '', this.title = ''});

  @override
  State<_FixForm> createState() => _FixFormState();
}

class _FixFormState extends State<_FixForm> {
  late final _words = TextEditingController(text: widget.old?.keyword ?? widget.keywords);
  late final _title = TextEditingController(text: widget.old?.title ?? widget.title);
  late final _steps = TextEditingController(text: widget.old?.steps ?? '');
  late final _reply = TextEditingController(text: widget.old?.replyTemplate ?? '');

  @override
  void dispose() {
    for (final c in [_words, _title, _steps, _reply]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await attempt(context, () async {
      await widget.controller.saveRunbookNote(
        id: widget.old?.id,
        keyword: _words.text.trim(),
        title: _title.text.trim(),
        steps: _steps.text.trim(),
        replyTemplate: _reply.text.trim(),
      );
      return 'Saved. I bring it up when it fits.';
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What goes wrong'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _words,
            decoration: const InputDecoration(
              labelText: 'Words in the alert',
              helperText: 'Server, bank or network names, with commas between them',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _steps,
            minLines: 3,
            maxLines: 8,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'How to fix it', alignLabelWithHint: true),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _reply,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What to write back (optional)', alignLabelWithHint: true),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_words, _title, _steps]),
            builder: (context, _) => OfferButton(
              text: 'Save',
              onPressed: [_words, _title, _steps].every((c) => c.text.trim().length > 1) ? _save : null,
            ),
          ),
        ],
      );
}

// --- Numbers --------------------------------------------------------------------------------------

class ReportsPage extends StatelessWidget {
  final AppController controller;

  const ReportsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, ReportsPage(controller: c));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final theme = Theme.of(context);
          final a = controller.analytics, wk = controller.weeklyDigest;
          if (a == null && wk == null) {
            return CalmPage(title: 'This week', onRefresh: controller.loadRest, children: const [Placeholders(rows: 5)]);
          }
          final saved = a == null ? '' : _hours(a.minutesSaved);
          final ack = a?.vipSla.avgAckSeconds ?? 0;
          return CalmPage(
            title: 'This week',
            onRefresh: controller.loadRest,
            children: [
              if (a != null) ...[
                Text(
                  '${amount(a.totalProcessed)} mails came in. ${amount(a.noiseCrushed)} of them needed nothing from you, '
                  'which saved about $saved.',
                  style: theme.textTheme.bodyLarge?.copyWith(fontSize: 17, height: 1.45),
                ),
                const SizedBox(height: 12),
                _Fact('Urgent alerts', '${a.categoryCounts['noc_act_now'] ?? 0}'),
                _Fact('Alerts worth watching', '${a.categoryCounts['noc_watch'] ?? 0}'),
                _Fact('Mails from VIPs', '${a.categoryCounts['vip'] ?? 0}'),
                if (ack > 0)
                  _Fact('First answer to a VIP, on average', ack >= 60 ? '${ack ~/ 60} min ${ack % 60} s' : '$ack s'),
                if (a.vipSla.respondedCount > 0) _Fact('Answered within 4 minutes', '${a.vipSla.slaUnder4mPct}%'),
              ],
              if (wk != null) ...[
                if (wk.recoveredCount > 0)
                  _Fact(
                    'Problems that were solved',
                    wk.avgMttrMinutes > 0 ? '${wk.recoveredCount}, about ${wk.avgMttrMinutes} min each' : '${wk.recoveredCount}',
                  ),
                const SizedBox(height: 16),
                OutlinedButton(
                  style: quietButton(context),
                  onPressed: () => showReport(
                    context,
                    title: 'Your week',
                    load: () async => wk.reportText,
                    onSpeak: controller.speakText,
                  ),
                  child: const Text('Write it up to share'),
                ),
              ],
              if (a != null && a.hourlyHeatmap.any((n) => n > 0)) ...[
                const SectionTitle('When alerts come'),
                _ByHour(counts: a.hourlyHeatmap),
              ],
              if (a != null && a.topSources.isNotEmpty) ...[
                const SectionTitle('Who sends the most'),
                for (final s in a.topSources) _Fact(s.name, '${s.count}', bar: s.count / math.max(1, a.topSources.first.count)),
              ],
            ],
          );
        },
      );

  static String _hours(double minutes) =>
      minutes >= 90 ? '${(minutes / 60).toStringAsFixed(1)} hours' : '${minutes.round()} minutes';
}

class _Fact extends StatelessWidget {
  final String name;
  final String value;
  final double? bar;

  const _Fact(this.name, this.value, {this.bar});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: Text(name, style: theme.textTheme.bodyLarge)),
                const SizedBox(width: 16),
                Text(value, style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ),
            if (bar != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: ExcludeSemantics(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: bar!.clamp(0.02, 1),
                      minHeight: 6,
                      backgroundColor: theme.colorScheme.surfaceContainerHighest,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Alerts by the hour of the day. The busiest hour is named, so the shape never has to be guessed at.
class _ByHour extends StatelessWidget {
  final List<int> counts;

  const _ByHour({required this.counts});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final most = counts.reduce(math.max);
    final peak = counts.indexOf(most);
    String hour(int h) => '${h.toString().padLeft(2, '0')}:00';
    return Semantics(
      label: 'Most alerts come between ${hour(peak)} and ${hour((peak + 1) % 24)}: $most',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Most come between ${hour(peak)} and ${hour((peak + 1) % 24)}: $most this week.',
            style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context)),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 110,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, n) in counts.indexed)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      child: FractionallySizedBox(
                        heightFactor: math.max(0.02, n / math.max(1, most)),
                        alignment: Alignment.bottomCenter,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: i == peak
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.onSurface.withValues(alpha: 0.24),
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final h in const [0, 6, 12, 18])
                Expanded(child: Text(hour(h), style: theme.textTheme.bodySmall)),
            ],
          ),
        ],
      ),
    );
  }
}
