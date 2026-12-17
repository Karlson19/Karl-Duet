import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../widgets/calm.dart';
import 'work_pages.dart';
import 'mail_page.dart';

String _many(int n, String one, String many) => n == 1 ? 'One $one' : '$n $many';

/// What broke, what is getting worse, and what runs: worst first, quiet when there is nothing.
class AlertsScreen extends StatefulWidget {
  final AppController controller;
  final VoidCallback onMachineMail;

  const AlertsScreen({super.key, required this.controller, required this.onMachineMail});

  @override
  State<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends State<AlertsScreen> {
  bool _showSolved = false;

  AppController get _c => widget.controller;

  static bool _isOpen(IncidentItem i) => i.status == 'active' || i.status == 'degraded';

  String _standing(List<IncidentItem> open, List<MonitoredEndpoint> down, List<BlastCampaignItem> stuck) {
    final parts = [
      if (down.isNotEmpty) _many(down.length, 'service is down', 'services are down'),
      if (open.isNotEmpty) _many(open.length, 'problem is still open', 'problems are still open'),
      if (stuck.isNotEmpty) _many(stuck.length, 'campaign has stopped moving', 'campaigns have stopped moving'),
    ];
    if (parts.isEmpty) return 'All quiet. Nothing is broken that I know of.';
    final rest = [for (final p in parts.skip(1)) p.replaceFirst('One', 'one')];
    return switch (rest) {
      [] => '${parts.first}.',
      [final b] => '${parts.first} and $b.',
      _ => '${parts.first}, ${rest.first} and ${rest.last}.',
    };
  }

  void _inspect(String messageId, String subject, {bool urgent = false}) {
    if (messageId.isEmpty) return;
    MailPage.open(context, _c, messageId, subject: subject, urgent: urgent);
  }

  Future<void> _copy(String messageId) => attempt(context, () async {
        final text = await _c.api.getMessageWhatsapp(messageId);
        await Clipboard.setData(ClipboardData(text: text));
        return 'Copied. Paste it into WhatsApp.';
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final open = _c.incidents.where(_isOpen).toList()
      ..sort((a, b) => (a.status == 'active' ? 0 : 1).compareTo(b.status == 'active' ? 0 : 1));
    final solved = _c.incidents.where((i) => !_isOpen(i)).toList();
    final down = _c.monitors.where((m) => m.lastStatus == 'down').toList();
    final monitors = [...down, for (final m in _c.monitors) if (m.lastStatus != 'down') m];
    final stuck = _c.blasts.where((b) => b.isStalled || b.status == 'failing').toList();
    final blasts = [...stuck, for (final b in _c.blasts) if (!stuck.contains(b)) b];
    return RefreshIndicator(
      onRefresh: () => Future.wait([_c.refreshAll(), _c.loadRest()]),
      child: ListView(
        padding: const EdgeInsets.only(top: 20, bottom: 32),
        children: [
          Measure(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageMargin),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(header: true, child: Text('Alerts', style: theme.textTheme.headlineMedium)),
                  const SizedBox(height: 8),
                  Text(
                    _c.status != null
                        ? _standing(open, down, stuck)
                        : _c.errorMessage == null
                            ? 'Looking…'
                            : 'I can’t tell right now.',
                    style: theme.textTheme.bodyLarge?.copyWith(fontSize: 17, height: 1.45),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      OutlinedButton(
                        style: quietButton(context),
                        onPressed: () => showHandover(context, _c),
                        child: const Text('Write the handover'),
                      ),
                      OutlinedButton(
                        style: quietButton(context),
                        onPressed: () => showCatchUp(context, _c),
                        child: const Text('Catch me up'),
                      ),
                    ],
                  ),
                  if (open.isNotEmpty) ...[
                    const SectionTitle('Open now'),
                    for (final (i, inc) in open.indexed) ...[
                      if (i > 0) const Divider(height: 1),
                      _Incident(
                        key: ValueKey(inc.key),
                        item: inc,
                        onOpen: () => _inspect(inc.latestMessageId, inc.latestSubject, urgent: inc.severity == 'critical'),
                        onCopy: () => _copy(inc.latestMessageId),
                        onSolved: () => attempt(context, () async {
                          await _c.resolveIncident(inc.key);
                          return 'Marked as solved.';
                        }),
                      ),
                    ],
                  ],
                  if (_c.correlations.isNotEmpty) ...[
                    const SectionTitle('These belong together'),
                    for (final cl in _c.correlations.take(4))
                      LinkRow(
                        title: cl.title,
                        detail: '${cl.probableRootCause}\n${cl.alertCount} alerts in ${cl.durationMinutes} min. '
                            'Tap for a report on what happened.',
                        onTap: () => showReport(
                          context,
                          title: 'What happened',
                          load: () async => (await _c.api.getRcaReport(cl.id)).whatsappText,
                          onSpeak: _c.speakText,
                        ),
                      ),
                  ],
                  if (_c.predictions.isNotEmpty) ...[
                    const SectionTitle('Getting worse'),
                    for (final w in _c.predictions.take(5))
                      LinkRow(
                        title: w.title,
                        detail: w.detail,
                        onTap: w.latestMessageId.isEmpty ? null : () => _inspect(w.latestMessageId, w.title),
                      ),
                  ],
                  if (blasts.isNotEmpty) ...[
                    const SectionTitle('Message campaigns'),
                    for (final (i, b) in blasts.take(6).indexed) ...[
                      if (i > 0) const Divider(height: 1),
                      _Campaign(
                        item: b,
                        onOpen: () => _inspect(b.latestMessageId, b.account, urgent: b.isStalled),
                        onCopy: b.latestMessageId.isEmpty ? null : () => _copy(b.latestMessageId),
                      ),
                    ],
                  ],
                  SectionTitle(
                    'Sites and services',
                    trailing: TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: theme.colorScheme.primary,
                      ),
                      onPressed: () => MonitorsPage.open(context, _c),
                      child: Text(monitors.isEmpty ? 'Add one' : 'Manage'),
                    ),
                  ),
                  if (monitors.isEmpty)
                    Text(
                      'Give me an address and I check it every minute, day and night.',
                      style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                    ),
                  for (final m in monitors.take(6)) ServiceRow(item: m),
                  const SectionTitle('Look further'),
                  LinkRow(
                    icon: Icons.visibility_outlined,
                    title: 'Watch something for me',
                    detail: _c.missions.where((m) => m.status == 'active').isEmpty
                        ? 'Say what to look out for and I tell you when it happens.'
                        : _many(_c.missions.where((m) => m.status == 'active').length, 'watch is running',
                            'watches are running'),
                    onTap: () => MissionsPage.open(context, _c),
                  ),
                  LinkRow(
                    icon: Icons.construction_outlined,
                    title: 'Planned work',
                    detail: 'Maintenance and deadlines. No alarms while work is planned.',
                    onTap: () => PlannedWorkPage.open(context, _c),
                  ),
                  LinkRow(
                    icon: Icons.notifications_none_rounded,
                    title: 'Every alert and report',
                    detail: 'The mail from servers and systems, sorted.',
                    onTap: widget.onMachineMail,
                  ),
                  if (solved.isNotEmpty) ...[
                    LinkRow(
                      icon: Icons.check_rounded,
                      title: _many(solved.length, 'problem solved in the last day', 'problems solved in the last day'),
                      trailing: Icon(
                        _showSolved ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        size: 22,
                        color: mutedOf(context),
                      ),
                      onTap: () => setState(() => _showSolved = !_showSolved),
                    ),
                    if (_showSolved)
                      for (final s in solved)
                        LinkRow(
                          title: s.title,
                          detail: [
                            if ((s.recoveryMinutes ?? 0) > 0) 'Came back by itself after ${s.recoveryMinutes} min.',
                            'Last alert ${agoInWords(s.lastSeen)}.',
                          ].join(' '),
                          onTap: () => _inspect(s.latestMessageId, s.latestSubject),
                        ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Incident extends StatelessWidget {
  final IncidentItem item;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback onSolved;

  const _Incident({super.key, required this.item, required this.onOpen, required this.onCopy, required this.onSolved});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final urgent = item.status == 'active';
    final times = item.occurrenceCount == 1 ? 'One alert' : '${item.occurrenceCount} alerts';
    final since = item.firstSeen == null ? '' : ' since ${sinceWhen(item.firstSeen!)}';
    final flaps = item.flapCount > 0 ? ' Went up and down ${item.flapCount} times.' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      if (urgent) TextSpan(text: 'Urgent  ', style: TextStyle(color: badOf(context))),
                      TextSpan(text: item.title),
                    ]),
                    style: theme.textTheme.titleLarge?.copyWith(fontSize: 17, height: 1.3),
                  ),
                  const SizedBox(height: 3),
                  Text('$times$since; the last one ${agoInWords(item.lastSeen)}.$flaps', style: theme.textTheme.bodySmall),
                  if (item.latestSummary.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        item.latestSummary,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(height: 1.45),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (item.entities.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final e in item.entities.take(5))
                  ActionChip(
                    tooltip: 'Copy ${e.value}',
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    label: Text(e.value, style: const TextStyle(fontSize: 13)),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      Clipboard.setData(ClipboardData(text: e.value));
                      say(context, 'Copied ${e.value}.');
                    },
                  ),
              ],
            ),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                style: quietButton(context).copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 44))),
                onPressed: onCopy,
                child: const Text('Copy for WhatsApp'),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: theme.colorScheme.onSurface,
                ),
                onPressed: onSolved,
                child: const Text('It is solved'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Campaign extends StatelessWidget {
  final BlastCampaignItem item;
  final VoidCallback onOpen;
  final VoidCallback? onCopy;

  const _Campaign({required this.item, required this.onOpen, this.onCopy});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = item;
    final bad = b.isStalled || b.status == 'failing';
    final speed = b.isStalled
        ? 'Stopped moving'
        : b.status == 'completed'
            ? 'Finished'
            : b.status == 'failing'
                ? 'Too many fail'
                : b.ratePerMin > 0
                    ? '${b.ratePerMin.round()} a minute${b.etaMinutes == null ? '' : ', done in about ${b.etaMinutes} min'}'
                    : 'Waiting for the next report';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(b.account, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium)),
                const SizedBox(width: 12),
                Text(
                  '${b.deliveredPct.toStringAsFixed(b.deliveredPct % 1 == 0 ? 0 : 1)}%',
                  style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: (b.deliveredPct / 100).clamp(0.01, 1),
                minHeight: 6,
                semanticsLabel: 'Delivered',
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                color: bad ? badOf(context) : (b.status == 'completed' ? goodOf(context) : theme.colorScheme.onSurface),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$speed${b.total > 0 ? ', ${amount(b.delivered)} of ${amount(b.total)} delivered' : ''}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: bad ? badOf(context) : mutedOf(context),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (onCopy != null)
                  IconButton(
                    tooltip: 'Copy for WhatsApp',
                    onPressed: onCopy,
                    icon: Icon(Icons.copy_rounded, size: 18, color: mutedOf(context)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One site or service: up or down, in words as well as colour.
class ServiceRow extends StatelessWidget {
  final MonitoredEndpoint item;
  final Widget? trailing;
  final VoidCallback? onTap;

  const ServiceRow({super.key, required this.item, this.trailing, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = item;
    final down = m.lastStatus == 'down', up = m.lastStatus == 'up';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Row(
          children: [
            Icon(
              down ? Icons.error_rounded : (up ? Icons.check_circle_rounded : Icons.help_outline_rounded),
              size: 20,
              color: down ? badOf(context) : (up ? goodOf(context) : mutedOf(context)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                    Text(
                      down
                          ? 'Down. ${m.lastError.isNotEmpty ? m.lastError : 'It answers with ${m.lastCode}'}'
                          : up
                              ? 'Up, answers in ${m.lastLatencyMs} ms. ${m.uptimePct.toStringAsFixed(1)}% of the time so far'
                              : 'Not checked yet',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
