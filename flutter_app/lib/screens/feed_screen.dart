import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/message_reader_sheet.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';

class FeedScreen extends StatefulWidget {
  final AppController controller;
  final String? initialFilter;

  const FeedScreen({
    super.key,
    required this.controller,
    this.initialFilter,
  });

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  String _selectedCategory = 'all';
  String _query = '';
  bool _gmailMode = false;
  bool _searchingGmail = false;
  String? _copyingId;
  List<GmailSearchItem> _gmailResults = const [];
  String _lastGmailQuery = '';
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.initialFilter != null && widget.initialFilter!.isNotEmpty) {
      _selectedCategory = widget.initialFilter!;
    }
  }

  @override
  void didUpdateWidget(covariant FeedScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialFilter != null &&
        widget.initialFilter != oldWidget.initialFilter &&
        widget.initialFilter!.isNotEmpty) {
      _selectedCategory = widget.initialFilter!;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _copyWhatsAppDirect(String messageId) async {
    if (_copyingId != null) return;
    HapticFeedback.lightImpact();
    setState(() => _copyingId = messageId);
    try {
      final wa = await widget.controller.api.getMessageWhatsapp(messageId);
      await Clipboard.setData(ClipboardData(text: wa));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Copied clean WhatsApp report to clipboard!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copy failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _copyingId = null);
    }
  }

  void _clearSearch() {
    _searchCtrl.clear();
    setState(() {
      _query = '';
      _gmailResults = const [];
      _lastGmailQuery = '';
    });
  }

  Future<void> _runGmailSearch() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _gmailMode = true;
      _searchingGmail = true;
      _lastGmailQuery = q;
    });
    try {
      final results = await widget.controller.searchGmail(q);
      if (mounted) setState(() => _gmailResults = results);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Search error: $e')));
      }
    } finally {
      if (mounted) setState(() => _searchingGmail = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.controller.inbox;
    final counts = <String, int>{'all': all.length};
    for (final item in all) {
      counts[item.category] = (counts[item.category] ?? 0) + 1;
    }

    final filtered = all.where((item) {
      if (_selectedCategory != 'all' && item.category != _selectedCategory) {
        return false;
      }
      if (_query.isNotEmpty) {
        final q = _query.toLowerCase();
        return item.subject.toLowerCase().contains(q) ||
            item.sender.toLowerCase().contains(q) ||
            item.summary.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    final filters = const [
      ('all', 'All', OpsColors.inkDark),
      ('noc_act_now', 'Act Now', OpsColors.actNow),
      ('noc_watch', 'Watch', OpsColors.watch),
      ('vip', 'VIP', OpsColors.accent),
      ('human', 'Human', OpsColors.human),
      ('noc_fyi', 'FYI', OpsColors.fyi),
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _searchCtrl,
            textInputAction: TextInputAction.search,
            onChanged: (v) => setState(() => _query = v.trim()),
            onSubmitted: (_) {
              if (_gmailMode) _runGmailSearch();
            },
            decoration: InputDecoration(
              hintText: _gmailMode ? 'Search all of Gmail…' : 'Filter by sender, bank or server…',
              prefixIcon: Icon(
                _gmailMode ? Icons.travel_explore_rounded : Icons.search_rounded,
                size: 18,
              ),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_query.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close_rounded, size: 17),
                      onPressed: _clearSearch,
                    ),
                  if (_gmailMode)
                    IconButton(
                      tooltip: 'Search Gmail',
                      icon: const Icon(
                        Icons.arrow_forward_rounded,
                        size: 18,
                        color: OpsColors.accent,
                      ),
                      onPressed: _runGmailSearch,
                    ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: const [
                    ButtonSegment(value: false, label: Text('Triaged')),
                    ButtonSegment(value: true, label: Text('All Gmail')),
                  ],
                  selected: {_gmailMode},
                  onSelectionChanged: (s) {
                    setState(() => _gmailMode = s.first);
                    if (_gmailMode && _searchCtrl.text.trim().isNotEmpty) _runGmailSearch();
                  },
                ),
              ),
              if (!_gmailMode) ...[
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: 'Mark all read',
                  style: IconButton.styleFrom(
                    side: BorderSide(color: Theme.of(context).colorScheme.outline),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: widget.controller.isMarkingRead || all.isEmpty
                      ? null
                      : () async {
                          try {
                            final msg = await widget.controller.markInboxRead(scope: 'all_inbox');
                            if (context.mounted) {
                              ScaffoldMessenger.of(context)
                                  .showSnackBar(SnackBar(content: Text(msg)));
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context)
                                  .showSnackBar(SnackBar(content: Text('Error: $e')));
                            }
                          }
                        },
                  icon: widget.controller.isMarkingRead
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : const Icon(Icons.done_all_rounded, size: 18),
                ),
              ],
            ],
          ),
        ),
        if (!_gmailMode)
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: filters.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, idx) {
                final (key, label, color) = filters[idx];
                final selected = _selectedCategory == key;
                final cnt = counts[key] ?? 0;
                return FilterChip(
                  showCheckmark: false,
                  selected: selected,
                  onSelected: (_) => setState(() => _selectedCategory = key),
                  label: Text(
                    '$label · $cnt',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected && key != 'all' ? color : null,
                    ),
                  ),
                );
              },
            ),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: _gmailMode ? _buildGmailSearchBody() : _buildTriagedFeedBody(filtered),
        ),
      ],
    );
  }

  Widget _buildGmailSearchBody() {
    if (_searchingGmail) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_gmailResults.isEmpty) {
      if (_lastGmailQuery.isNotEmpty) {
        return EmptyOpsState(
          icon: Icons.search_off_rounded,
          title: 'No Gmail results for “$_lastGmailQuery”',
          subtitle: 'Try a sender address, a bank name or a server, or use Gmail operators like from:lead.',
          action: TextButton(onPressed: _clearSearch, child: const Text('Clear search')),
        );
      }
      return const EmptyOpsState(
        icon: Icons.travel_explore_rounded,
        title: 'Search all of Gmail',
        subtitle: 'Type a sender, server or bank (for example FirstBankGH or from:lead), then press Enter.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      itemCount: _gmailResults.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final item = _gmailResults[i];
        return GlassCard(
          accentBorder: OpsColors.accent,
          padding: const EdgeInsets.all(13),
          onTap: () => showMessageReaderSheet(
            ctx,
            controller: widget.controller,
            messageId: item.messageId,
            fallbackSubject: item.subject,
            category: 'human',
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SignalBadge(label: 'GMAIL', color: OpsColors.accent),
                  const Spacer(),
                  Text(
                    formatRelativeTime(item.receivedAt),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: OpsColors.fyi),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                item.subject.isEmpty ? '(No Subject)' : item.subject,
                style: Theme.of(ctx).textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (item.snippet.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.snippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmptyFeed() {
    final c = widget.controller;
    if (c.inbox.isEmpty && c.isLoading) {
      return const _FeedSkeleton();
    }
    if (c.inbox.isEmpty && c.errorMessage != null) {
      return EmptyOpsState(
        icon: Icons.cloud_off_rounded,
        title: 'Can’t reach your Karl Duet server',
        subtitle: c.errorMessage!,
        action: OutlinedButton.icon(
          onPressed: () => c.refreshAll(),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('Try again'),
        ),
      );
    }
    if (c.inbox.isEmpty) {
      return const EmptyOpsState(
        icon: Icons.inbox_rounded,
        title: 'Inbox is quiet',
        subtitle: 'New NOC alerts, reports and VIP threads land here as they arrive. Pull down to refresh.',
      );
    }
    return EmptyOpsState(
      icon: Icons.filter_alt_off_rounded,
      title: _query.isNotEmpty ? 'Nothing matches “$_query”' : 'Nothing in this filter',
      subtitle: 'Try another category or clear the search.',
      action: TextButton(
        onPressed: () {
          _clearSearch();
          setState(() => _selectedCategory = 'all');
        },
        child: const Text('Show everything'),
      ),
    );
  }

  Widget _buildTriagedFeedBody(List<InboxItem> filtered) {
    return RefreshIndicator(
      onRefresh: () => widget.controller.refreshAll(),
      child: filtered.isEmpty
          ? ListView(children: [const SizedBox(height: 56), _buildEmptyFeed()])
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
              itemCount: filtered.length + 1,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (ctx, i) {
                if (i == filtered.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Swipe right to mark read, left to snooze 30 min.',
                      textAlign: TextAlign.center,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  );
                }
                final item = filtered[i];
                return Dismissible(
                  key: ValueKey('feed_${item.messageId}'),
                  background: Container(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.only(left: 20),
                    decoration: BoxDecoration(
                      color: OpsColors.healthy.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.mark_email_read_rounded, size: 18, color: OpsColors.healthy),
                        SizedBox(width: 8),
                        Text('MARK READ',
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: OpsColors.healthy,
                              fontWeight: FontWeight.w700,
                            )),
                      ],
                    ),
                  ),
                  secondaryBackground: Container(
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 20),
                    decoration: BoxDecoration(
                      color: OpsColors.watch.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text('SNOOZE 30M',
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: OpsColors.watch,
                              fontWeight: FontWeight.w700,
                            )),
                        SizedBox(width: 8),
                        Icon(Icons.snooze_rounded, size: 18, color: OpsColors.watch),
                      ],
                    ),
                  ),
                  confirmDismiss: (dir) async {
                    HapticFeedback.mediumImpact();
                    try {
                      if (dir == DismissDirection.startToEnd) {
                        final msg = await widget.controller.quickMarkMessageRead(item.messageId);
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(msg)));
                        }
                      } else {
                        final msg = await widget.controller.quickSnoozeMessage(
                          item.messageId,
                          minutes: 30,
                          subject: item.subject,
                          sender: item.sender,
                        );
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(msg)));
                        }
                      }
                    } catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Error: $e')));
                      }
                    }
                    return false;
                  },
                  child: _InboxRowCard(
                    item: item,
                    copying: _copyingId == item.messageId,
                    onCopyWhatsApp: () => _copyWhatsAppDirect(item.messageId),
                    onTap: () => showMessageReaderSheet(
                      ctx,
                      controller: widget.controller,
                      messageId: item.messageId,
                      fallbackSubject: item.subject,
                      category: item.category,
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _InboxRowCard extends StatelessWidget {
  final InboxItem item;
  final bool copying;
  final VoidCallback onCopyWhatsApp;
  final VoidCallback onTap;

  const _InboxRowCard({
    required this.item,
    required this.copying,
    required this.onCopyWhatsApp,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = OpsColors.forCategory(item.category);
    return GlassCard(
      accentBorder: item.category == 'noc_fyi' ? null : color,
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SignalBadge(label: OpsColors.labelForCategory(item.category), color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.sender,
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                formatRelativeTime(item.processedAt),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10.5,
                  color: OpsColors.fyi,
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                tooltip: 'Copy WhatsApp report',
                visualDensity: VisualDensity.compact,
                icon: copying
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.content_copy_rounded, size: 15, color: OpsColors.healthy),
                onPressed: copying ? null : onCopyWhatsApp,
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            item.subject.isEmpty ? '(No Subject)' : item.subject,
            style: theme.textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              item.summary,
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }
}

/// Placeholder rows while the first inbox sync is in flight.
class _FeedSkeleton extends StatelessWidget {
  const _FeedSkeleton();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final block = isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight;
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(color: block, borderRadius: BorderRadius.circular(4)),
    );
    return Semantics(
      label: 'Loading your inbox',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            for (var i = 0; i < 4; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          bar(52, 16),
                          const SizedBox(width: 8),
                          Expanded(child: bar(double.infinity, 10)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      bar(double.infinity, 13),
                      const SizedBox(height: 8),
                      bar(180, 10),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
