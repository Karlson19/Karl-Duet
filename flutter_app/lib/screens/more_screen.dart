import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import '../widgets/calm.dart';
import 'rules_page.dart';
import 'settings_pages.dart';
import 'work_pages.dart';

const _shifts = [
  ('on_shift', 'Working', 'You hear about everything that matters.'),
  ('night_watch', 'Night', 'Only urgent alerts and VIPs make a sound.'),
  ('off_shift', 'Off', 'Only a VIP or a large outage gets through.'),
  ('pto', 'On leave', 'Nothing is answered for you and routine alerts stay quiet.'),
];

/// Everything that isn't needed every day, named for what it does.
class MoreScreen extends StatelessWidget {
  final AppController controller;

  const MoreScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = controller;
    final mode = c.status?.shiftMode ?? 'on_shift';
    final shift = _shifts.firstWhere((s) => s.$1 == mode, orElse: () => _shifts.first);
    final due = c.personalTasks.length;
    return ListView(
      padding: const EdgeInsets.only(top: 20, bottom: 32),
      children: [
        Measure(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageMargin),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(header: true, child: Text('More', style: theme.textTheme.headlineMedium)),
                const SizedBox(height: 16),
                ViewChips<String>(
                  wrap: true,
                  choices: [for (final (id, name, _) in _shifts) (id, name, 0)],
                  selected: shift.$1,
                  onSelected: c.status == null
                      ? null
                      : (id) => attempt(context, () async {
                            await c.setShiftMode(id);
                            return null;
                          }),
                ),
                const SizedBox(height: 6),
                Text(shift.$3, style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45)),
                const SectionTitle('Have it written'),
                LinkRow(
                  icon: Icons.assignment_turned_in_outlined,
                  title: 'Shift handover',
                  detail: 'What happened in the last 12 hours, for whoever takes over.',
                  onTap: () => showHandover(context, c),
                ),
                LinkRow(
                  icon: Icons.wb_twilight_outlined,
                  title: 'End of the day',
                  detail: 'What got done and what is left for tomorrow.',
                  onTap: () => showWrapUp(context, c),
                ),
                LinkRow(
                  icon: Icons.campaign_outlined,
                  title: 'Update for your boss',
                  detail: 'A short message with how things stand.',
                  onTap: () => showMorningUpdate(context, c),
                ),
                LinkRow(
                  icon: Icons.history_rounded,
                  title: 'While you were away',
                  detail: 'The last 8 hours in a minute.',
                  onTap: () => showCatchUp(context, c),
                ),
                const SectionTitle('Keep track'),
                LinkRow(
                  icon: Icons.check_circle_outline_rounded,
                  title: 'Reminders',
                  detail: due == 0 ? 'Nothing to remember' : (due == 1 ? 'One open' : '$due open'),
                  onTap: () => RemindersPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.visibility_outlined,
                  title: 'Watching for you',
                  detail: 'Say what to look out for and I tell you when it happens.',
                  onTap: () => MissionsPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.menu_book_outlined,
                  title: 'Fixes and people',
                  detail: 'How to solve what comes back, and who knows what.',
                  onTap: () => KnowHowPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.bar_chart_rounded,
                  title: 'This week',
                  detail: 'Your numbers, ready to share.',
                  onTap: () => ReportsPage.open(context, c),
                ),
                const SectionTitle('Settings'),
                LinkRow(
                  icon: Icons.graphic_eq_rounded,
                  title: 'Voice and phone',
                  detail: 'How Jarvis sounds, when it listens, what it may use.',
                  onTap: () => VoicePage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.cable_rounded,
                  title: 'Connections',
                  detail: 'Calendar and the other accounts Jarvis can use.',
                  onTap: () => ConnectionsPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.star_outline_rounded,
                  title: 'VIPs and rules',
                  detail: 'Who comes first and what is filed for you.',
                  onTap: () => RulesPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.lightbulb_outline_rounded,
                  title: 'What Jarvis knows',
                  detail: 'How you write and what you asked it to remember.',
                  onTap: () => KnowsPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.notifications_none_rounded,
                  title: 'Notifications',
                  onTap: () => SoundsPage.open(context, c),
                ),
                LinkRow(
                  icon: Icons.dns_outlined,
                  title: 'Server and AI',
                  onTap: () => ServerPage.open(context, c),
                ),
                SwitchRow(
                  title: 'Pause answers to VIPs',
                  detail: 'Short “on it” answers normally go out by themselves after a few minutes.',
                  value: c.status?.paused ?? false,
                  onChanged: c.status == null
                      ? null
                      : (v) => attempt(context, () async {
                            await c.togglePaused(v);
                            return v ? 'Paused. Nothing goes out by itself.' : 'Back on.';
                          }),
                ),
                SwitchRow(title: 'Dark', value: c.isDarkMode, onChanged: (_) => c.toggleTheme()),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
