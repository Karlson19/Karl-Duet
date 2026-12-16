import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../theme/ops_theme.dart';
import 'motion_widgets.dart';

String formatRelativeTime(DateTime? dt) {
  if (dt == null) return '';
  final local = dt.toLocal();
  final diff = DateTime.now().difference(local);
  if (diff.inSeconds < 60) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  return DateFormat('MMM d, HH:mm').format(local);
}

/// Editorial uppercase section kicker with optional trailing control.
class SectionKicker extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const SectionKicker({super.key, required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing!,
        ],
      ],
    );
  }
}

/// Restrained Linear-style inline telemetry pill with crisp dot indicator.
class SignalBadge extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;

  const SignalBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.11 : 0.09),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.28), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
          ] else ...[
            Container(
              width: 5.5,
              height: 5.5,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontFamily: 'monospace',
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LivePulseDot extends StatefulWidget {
  final bool connected;

  const LivePulseDot({super.key, required this.connected});

  @override
  State<LivePulseDot> createState() => _LivePulseDotState();
}

class _LivePulseDotState extends State<LivePulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.connected ? OpsColors.healthy : OpsColors.watch;
    return AnimatedBuilder(
      animation: _ac,
      builder: (_, _) => Container(
        width: 7.5,
        height: 7.5,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.65 + (_ac.value * 0.35)),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// Swiss telemetry KPI tile — matte surface, crisp tabular monospace metric, subtle indicator dot.
class KpiBentoCard extends StatelessWidget {
  final String title;
  final int numericValue;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final VoidCallback? onTap;

  const KpiBentoCard({
    super.key,
    required this.title,
    required this.numericValue,
    required this.subtitle,
    required this.icon,
    required this.accent,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = numericValue > 0;
    return GlassCard(
      borderRadius: 12,
      accentBorder: active ? accent : null,
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: active ? accent : OpsColors.fyi.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: 'monospace',
                    letterSpacing: 0.7,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(icon, size: 14, color: active ? accent : OpsColors.fyi),
            ],
          ),
          AnimatedMetricCounter(
            value: numericValue,
            style: theme.textTheme.headlineMedium?.copyWith(fontSize: 30),
          ),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// Crisp visual Bento Stat-Card Grid for parsed NALO Blast / SMS Delivery / Latency reports.
class ReportStatCardsGrid extends StatelessWidget {
  final List<StatCardItem> cards;

  const ReportStatCardsGrid({super.key, required this.cards});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 520 ? 3 : 2;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: cards.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            mainAxisExtent: 82,
          ),
          itemBuilder: (_, idx) {
            final item = cards[idx];
            final col = OpsColors.forTone(item.tone);
            final hasTone = item.tone != 'neutral';
            return Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: hasTone
                      ? col.withValues(alpha: 0.35)
                      : (isDark ? OpsColors.borderDark : OpsColors.borderLight),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      if (hasTone) ...[
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 5),
                      ],
                      Expanded(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: OpsColors.fyi,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Flexible(
                        child: Text(
                          item.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.6,
                            color: hasTone
                                ? col
                                : (isDark ? OpsColors.inkDark : OpsColors.inkLight),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      if (item.sub.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(
                          item.sub,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: hasTone ? col.withValues(alpha: 0.85) : OpsColors.fyi,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

/// Crisp Swiss horizontal-scrollable monospace data table for parsed NALO report emails.
class ReportDataTableView extends StatelessWidget {
  final ReportTableData table;

  const ReportDataTableView({super.key, required this.table});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final headerBg = isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight;
    final colCount = [
      table.headers.length,
      ...table.rows.map((r) => r.length),
    ].fold<int>(0, (a, b) => a > b ? a : b);

    if (colCount == 0) return const SizedBox.shrink();

    return Container(
      decoration: BoxDecoration(
        color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderCol),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (table.title.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: headerBg,
                border: Border(bottom: BorderSide(color: borderCol)),
              ),
              child: Text(
                table.title.toUpperCase(),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: table.headers.isEmpty ? 0 : 34,
              dataRowMinHeight: 34,
              dataRowMaxHeight: 40,
              horizontalMargin: 12,
              columnSpacing: 18,
              headingRowColor: WidgetStateProperty.all(headerBg),
              dividerThickness: 0.7,
              columns: [
                for (var c = 0; c < colCount; c++)
                  DataColumn(
                    label: Text(
                      c < table.headers.length ? table.headers[c] : '',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: OpsColors.fyi,
                      ),
                    ),
                  ),
              ],
              rows: [
                for (final r in table.rows.take(20))
                  DataRow(
                    cells: [
                      for (var c = 0; c < colCount; c++)
                        DataCell(
                          Text(
                            c < r.length ? r[c] : '',
                            style: TextStyle(
                              fontFamily: c > 0 ? 'monospace' : null,
                              fontSize: 12,
                              fontWeight: c == 0 ? FontWeight.w600 : FontWeight.w500,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CountdownProgressBar extends StatelessWidget {
  final DateTime sendAfter;
  final DateTime? createdAt;

  const CountdownProgressBar({
    super.key,
    required this.sendAfter,
    this.createdAt,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().toUtc();
    final target = sendAfter.toUtc();
    final rem = target.difference(now);
    final remSec = rem.inSeconds.clamp(0, 3600);
    final totalSec = createdAt != null
        ? target.difference(createdAt!.toUtc()).inSeconds.clamp(1, 3600)
        : 180;
    final progress = (1.0 - (remSec / totalSec)).clamp(0.0, 1.0);
    final mm = (remSec ~/ 60).toString().padLeft(2, '0');
    final ss = (remSec % 60).toString().padLeft(2, '0');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Text(
                'Auto-sending unless cancelled or you reply first',
                style: TextStyle(fontSize: 11.5, color: OpsColors.watch, fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              remSec == 0 ? 'SENDING' : '$mm:$ss',
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: OpsColors.actNow,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 4,
            backgroundColor: OpsColors.actNow.withValues(alpha: 0.14),
            valueColor: const AlwaysStoppedAnimation<Color>(OpsColors.actNow),
          ),
        ),
      ],
    );
  }
}

class EmptyOpsState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  const EmptyOpsState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isDark ? OpsColors.borderDark : OpsColors.borderLight,
                ),
              ),
              child: Icon(icon, size: 26, color: OpsColors.accent),
            ),
            const SizedBox(height: 14),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
