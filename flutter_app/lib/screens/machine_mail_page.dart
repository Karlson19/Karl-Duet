import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../widgets/calm.dart';
import 'mail_page.dart';

/// Mail from servers and systems, sorted by how much it matters.
class MachineMailPage extends StatefulWidget {
  final AppController controller;

  const MachineMailPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MachineMailPage(controller: c)));

  @override
  State<MachineMailPage> createState() => _MachineMailPageState();
}

class _MachineMailPageState extends State<MachineMailPage> {
  static const _kinds = ['noc_act_now', 'noc_watch', 'noc_fyi'];

  final _search = TextEditingController();
  String _kind = 'all';

  AppController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.loadRest();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _markRead() => attempt(context, () => _c.markInboxRead(scope: 'fyi_only'));

  Future<void> _copy(String messageId) => attempt(context, () async {
    await Clipboard.setData(ClipboardData(text: await _c.api.getMessageWhatsapp(messageId)));
    return 'Copied. Paste it into WhatsApp.';
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_c, _search]),
    builder: (context, _) {
      final words = _search.text.trim().toLowerCase();
      final all = [
        for (final m in _c.inbox)
          if (_kinds.contains(m.category)) m,
      ];
      int count(String k) => all.where((m) => m.category == k).length;
      final shown = [
        for (final m in all)
          if ((_kind == 'all' || m.category == _kind) &&
              (words.isEmpty || '${m.subject} ${m.sender} ${m.summary}'.toLowerCase().contains(words)))
            m,
      ];
      return Scaffold(
        appBar: AppBar(
          title: const Text('Alerts and reports'),
          actions: [
            if (count('noc_fyi') > 0)
              TextButton(
                onPressed: _c.isMarkingRead ? null : _markRead,
                child: Text(_c.isMarkingRead ? 'Marking…' : 'Mark routine read'),
              ),
          ],
        ),
        body: Column(
          children: [
            const LostNotice(padding: EdgeInsets.fromLTRB(14, 4, 14, 8)),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _c.loadRest,
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Measure(
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(pageMargin, 4, pageMargin, 10),
                              child: TextField(
                                controller: _search,
                                textInputAction: TextInputAction.search,
                                decoration: searchField(
                                  'Server, bank or sender',
                                  onClear: words.isEmpty ? null : _search.clear,
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: ViewChips<String>(
                                selected: _kind,
                                onSelected: (k) => setState(() => _kind = k),
                                choices: [
                                  ('all', 'All', 0),
                                  ('noc_act_now', 'Urgent', count('noc_act_now')),
                                  ('noc_watch', 'Worth watching', count('noc_watch')),
                                  ('noc_fyi', 'Routine', count('noc_fyi')),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (shown.isEmpty)
                      SliverToBoxAdapter(
                        child: Measure(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                            child: Nothing(
                              title: words.isEmpty ? 'Nothing here' : 'Nothing found for “${_search.text.trim()}”',
                              detail: words.isEmpty ? 'Alerts and reports show up as they come in.' : null,
                            ),
                          ),
                        ),
                      ),
                    SliverList.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) => Measure(
                        child: _Row(mail: shown[i], onCopy: () => _copy(shown[i].messageId), controller: _c),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 32)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _Row extends StatelessWidget {
  final InboxItem mail;
  final AppController controller;
  final VoidCallback onCopy;

  const _Row({required this.mail, required this.controller, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = mail;
    return InkWell(
      onTap: () =>
          MailPage.open(context, controller, m.messageId, subject: m.subject, urgent: m.category == 'noc_act_now'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(pageMargin, 12, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        if (m.category == 'noc_act_now')
                          TextSpan(
                            text: 'Urgent  ',
                            style: TextStyle(color: badOf(context)),
                          ),
                        TextSpan(text: m.subject.isEmpty ? 'No subject' : m.subject),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(height: 1.3),
                  ),
                  if (m.summary.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        m.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.4),
                      ),
                    ),
                  const SizedBox(height: 3),
                  Text(ago(m.processedAt), style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Copy for WhatsApp',
              onPressed: onCopy,
              icon: Icon(Icons.copy_rounded, size: 18, color: mutedOf(context)),
            ),
          ],
        ),
      ),
    );
  }
}
