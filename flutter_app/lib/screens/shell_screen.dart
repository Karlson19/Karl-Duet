import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';
import 'command_center_screen.dart';
import 'duet_screen.dart';
import 'feed_screen.dart';
import 'queue_screen.dart';
import 'rules_studio_screen.dart';
import 'system_screen.dart';
import 'war_room_screen.dart';

class ShellScreen extends StatefulWidget {
  final AppController controller;

  const ShellScreen({super.key, required this.controller});

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> {
  // 0: Radar, 1: War-Room, 2: Duet, 3: Feed, 4: Queue, 5: Rules, 6: System
  int _tabIndex = 0;
  String? _feedFilter;

  void _navigate(int index, {String? feedFilter}) {
    HapticFeedback.selectionClick();
    setState(() {
      _tabIndex = index;
      if (feedFilter != null) _feedFilter = feedFilter;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;

    if (!c.initialized) {
      return const Scaffold(body: Center(child: AgentOrb(mood: AgentMood.thinking, size: 56)));
    }

    if (!c.isConfigured) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Karl Duet — Connect'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Container(height: 1, color: borderCol),
          ),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: SystemScreen(controller: c),
          ),
        ),
      );
    }

    final badgeCount = c.urgentBadgeCount;
    final activeIncidents = c.incidents.where((i) => i.status == 'active').length;
    final hasUrgentCountdown = c.pending.any((p) => p.isDelayedAck);
    final titles = const [
      'Karl Duet',
      'War-Room',
      'Duet',
      'Feed',
      'Queue',
      'Rules Studio',
      'System',
    ];

    final pages = [
      CommandCenterScreen(controller: c, onNavigate: _navigate),
      WarRoomScreen(controller: c),
      DuetScreen(controller: c),
      FeedScreen(controller: c, initialFilter: _feedFilter),
      QueueScreen(controller: c),
      RulesStudioScreen(controller: c),
      SystemScreen(controller: c),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        final isExtended = constraints.maxWidth >= 1140;

        final bodyContent = Column(
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: c.liveEventBanner != null
                  ? Container(
                      key: ValueKey(c.liveEventBanner),
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: (hasUrgentCountdown ? OpsColors.actNow : OpsColors.accent)
                            .withValues(alpha: 0.12),
                        border: Border(bottom: BorderSide(color: borderCol)),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                      child: Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: hasUrgentCountdown ? OpsColors.actNow : OpsColors.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              c.liveEventBanner!,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          InkWell(
                            onTap: c.clearBanner,
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(Icons.close_rounded, size: 15),
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: KeyedSubtree(
                  key: ValueKey(_tabIndex),
                  child: pages[_tabIndex],
                ),
              ),
            ),
          ],
        );

        if (isDesktop) {
          return Scaffold(
            body: AuroraMeshBackground(
              urgentGlow: hasUrgentCountdown,
              child: Row(
                children: [
                  Container(
                    width: isExtended ? 210 : 72,
                    decoration: BoxDecoration(
                      color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                      border: Border(right: BorderSide(color: borderCol)),
                    ),
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
                          child: Row(
                            mainAxisAlignment:
                                isExtended ? MainAxisAlignment.start : MainAxisAlignment.center,
                            children: [
                              AgentOrb(
                                mood: hasUrgentCountdown
                                    ? AgentMood.urgent
                                    : (c.isChatThinking || c.isPolling
                                        ? AgentMood.thinking
                                        : AgentMood.calm),
                                size: 30,
                              ),
                              if (isExtended) ...[
                                const SizedBox(width: 10),
                                const Text(
                                  'Karl Duet',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15.5,
                                    letterSpacing: -0.4,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                        const SizedBox(height: 8),
                        Expanded(
                          child: ListView(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            children: [
                              _RailItem(
                                icon: Icons.grid_view_rounded,
                                label: 'Radar',
                                selected: _tabIndex == 0,
                                extended: isExtended,
                                onTap: () => _navigate(0),
                              ),
                              _RailItem(
                                icon: Icons.radar_rounded,
                                label: 'War-Room',
                                badge: activeIncidents,
                                selected: _tabIndex == 1,
                                extended: isExtended,
                                onTap: () => _navigate(1),
                              ),
                              _RailItem(
                                icon: Icons.auto_awesome_rounded,
                                label: 'Duet AI',
                                selected: _tabIndex == 2,
                                extended: isExtended,
                                onTap: () => _navigate(2),
                              ),
                              _RailItem(
                                icon: Icons.inbox_rounded,
                                label: 'Feed',
                                selected: _tabIndex == 3,
                                extended: isExtended,
                                onTap: () => _navigate(3),
                              ),
                              _RailItem(
                                icon: Icons.bolt_rounded,
                                label: 'Queue',
                                badge: badgeCount,
                                selected: _tabIndex == 4,
                                extended: isExtended,
                                onTap: () => _navigate(4),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: Divider(height: 1),
                              ),
                              _RailItem(
                                icon: Icons.tune_rounded,
                                label: 'Rules',
                                selected: _tabIndex == 5,
                                extended: isExtended,
                                onTap: () => _navigate(5),
                              ),
                              _RailItem(
                                icon: Icons.settings_outlined,
                                label: 'System',
                                selected: _tabIndex == 6,
                                extended: isExtended,
                                onTap: () => _navigate(6),
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: IconButton(
                            tooltip: 'Refresh all',
                            icon: c.isLoading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 1.8),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 19),
                            onPressed: () => c.refreshAll(),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Container(
                          height: 54,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          decoration: BoxDecoration(
                            color: theme.scaffoldBackgroundColor,
                            border: Border(bottom: BorderSide(color: borderCol)),
                          ),
                          child: Row(
                            children: [
                              Text(titles[_tabIndex], style: theme.textTheme.titleLarge),
                              const Spacer(),
                              LivePulseDot(connected: c.wsConnected),
                              const SizedBox(width: 7),
                              Text(
                                c.wsConnected ? 'LIVE' : 'SYNC',
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.9,
                                  color: c.wsConnected ? OpsColors.healthy : OpsColors.watch,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(child: bodyContent),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        // Mobile Layout — Clean Swiss Header + Bespoke Matte Docked Bottom Bar
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 54,
            title: Row(
              children: [
                AgentOrb(
                  mood: hasUrgentCountdown
                      ? AgentMood.urgent
                      : (c.isChatThinking || c.isPolling ? AgentMood.thinking : AgentMood.calm),
                  size: 26,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    titles[_tabIndex],
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            actions: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                margin: const EdgeInsets.only(right: 4),
                decoration: BoxDecoration(
                  color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: borderCol),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LivePulseDot(connected: c.wsConnected),
                    const SizedBox(width: 5),
                    Text(
                      c.wsConnected ? 'LIVE' : 'SYNC',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: c.wsConnected ? OpsColors.healthy : OpsColors.watch,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Rules & VIP Studio',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: _tabIndex == 5 ? OpsColors.accent : null,
                ),
                onPressed: () => _navigate(5),
              ),
              IconButton(
                tooltip: 'System & Settings',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.settings_outlined,
                  size: 20,
                  color: _tabIndex == 6 ? OpsColors.accent : null,
                ),
                onPressed: () => _navigate(6),
              ),
              const SizedBox(width: 4),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Container(height: 1, color: borderCol),
            ),
          ),
          body: AuroraMeshBackground(
            urgentGlow: hasUrgentCountdown,
            child: bodyContent,
          ),
          bottomNavigationBar: _EditorialBottomBar(
            selectedIndex: _tabIndex,
            activeIncidents: activeIncidents,
            queueCount: badgeCount,
            onSelect: (i) => _navigate(i),
          ),
        );
      },
    );
  }
}

class _RailItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool extended;
  final int badge;
  final VoidCallback onTap;

  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.extended,
    this.badge = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeBg = isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight;
    final ink = selected
        ? (isDark ? OpsColors.inkDark : OpsColors.inkLight)
        : (isDark ? OpsColors.inkMutedDark : OpsColors.inkMutedLight);

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 0, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            mainAxisAlignment: extended ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: selected ? OpsColors.accent : ink),
              if (extended) ...[
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: ink,
                    ),
                  ),
                ),
                if (badge > 0)
                  Text(
                    '$badge',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: OpsColors.accent,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EditorialBottomBar extends StatelessWidget {
  final int selectedIndex;
  final int activeIncidents;
  final int queueCount;
  final ValueChanged<int> onSelect;

  const _EditorialBottomBar({
    required this.selectedIndex,
    required this.activeIncidents,
    required this.queueCount,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;
    final border = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final muted = isDark ? OpsColors.inkMutedDark : OpsColors.inkMutedLight;

    final tabs = [
      (0, Icons.grid_view_rounded, 'Radar', 0),
      (1, Icons.radar_rounded, 'War-Room', activeIncidents),
      (2, Icons.auto_awesome_rounded, 'Duet', 0),
      (3, Icons.inbox_rounded, 'Feed', 0),
      (4, Icons.bolt_rounded, 'Queue', queueCount),
    ];

    return Container(
      decoration: BoxDecoration(
        color: bg,
        border: Border(top: BorderSide(color: border, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 58),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                for (final (idx, icon, label, badge) in tabs)
                  Expanded(
                    child: InkWell(
                      onTap: () => onSelect(idx),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: selectedIndex == idx ? 20 : 0,
                            height: 2,
                            margin: const EdgeInsets.only(bottom: 5),
                            decoration: BoxDecoration(
                              color: OpsColors.accent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                icon,
                                size: 20,
                                color: selectedIndex == idx ? OpsColors.accent : muted,
                              ),
                              if (badge > 0)
                                Positioned(
                                  right: -8,
                                  top: -5,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: idx == 1 ? OpsColors.actNow : OpsColors.accent,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      '$badge',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontFamily: 'monospace',
                                        fontSize: 9,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: selectedIndex == idx ? FontWeight.w700 : FontWeight.w500,
                              color: selectedIndex == idx
                                  ? (isDark ? OpsColors.inkDark : OpsColors.inkLight)
                                  : muted,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
