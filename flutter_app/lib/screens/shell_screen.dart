import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import '../widgets/calm.dart';
import '../widgets/jarvis_orb.dart';
import '../widgets/jarvis_overlay.dart';
import 'alerts_screen.dart';
import 'conversation_screen.dart';
import 'duet_screen.dart';
import 'machine_mail_page.dart';
import 'mail_page.dart';
import 'mail_screen.dart';
import 'more_screen.dart';
import 'settings_pages.dart';
import 'today_screen.dart';

enum _Tab { today, mail, jarvis, alerts, more }

/// Five places, with Jarvis in the middle under the thumb.
class ShellScreen extends StatefulWidget {
  final AppController controller;

  const ShellScreen({super.key, required this.controller});

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> {
  _Tab _tab = _Tab.today;

  /// Screens already visited. They keep their place while another one is open.
  final Map<_Tab, Widget> _pages = {};
  final _toJarvis = TextEditingController();
  Timer? _hideNews;
  String? _news;

  AppController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_watchNews);
    _c.opening.addListener(_openTapped);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openTapped());
  }

  @override
  void dispose() {
    _c.removeListener(_watchNews);
    _c.opening.removeListener(_openTapped);
    _hideNews?.cancel();
    _toJarvis.dispose();
    super.dispose();
  }

  /// News shows for a few seconds and leaves by itself: the same thing is on Today.
  void _watchNews() {
    if (_c.liveEventBanner == _news) return;
    _news = _c.liveEventBanner;
    _hideNews?.cancel();
    if (_news != null) _hideNews = Timer(const Duration(seconds: 8), _c.clearBanner);
  }

  void _openTapped() {
    final about = _c.opening.value;
    if (about == null || !mounted || !_c.initialized) return;
    _c.opening.value = null;
    _home(_Tab.today);
    final thread = RegExp(r'thread:([^|]+)').firstMatch(about)?.group(1);
    final message = RegExp(r'msg:([^|]+)').firstMatch(about)?.group(1);
    if (thread != null) {
      ConversationScreen.open(context, _c, threadId: thread, subject: '', onAsk: _ask);
    } else if (message != null) {
      _go(_Tab.alerts);
      if (!message.startsWith('mon_')) {
        MailPage.open(context, _c, message, urgent: true);
      }
    }
  }

  void _go(_Tab tab) {
    if (tab == _tab) return;
    HapticFeedback.selectionClick();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tab = tab);
    if (tab == _Tab.alerts || tab == _Tab.more) _c.loadRest();
  }

  /// Back to the five screens from wherever a page was opened.
  void _home(_Tab tab) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    _go(tab);
  }

  /// Puts words in front of Jarvis, to be finished by the user.
  void _ask(String words) {
    _home(_Tab.jarvis);
    _toJarvis.value = TextEditingValue(text: words, selection: TextSelection.collapsed(offset: words.length));
  }

  /// Says it to Jarvis at once.
  Future<void> _tell(String words) async {
    _home(_Tab.jarvis);
    if (await _c.sendChatMessage(words) == null && mounted) {
      _toJarvis.text = words; // still busy with the last question: give the words back
      say(context, 'Still answering your last question.');
    }
  }

  Widget _page(_Tab tab) => switch (tab) {
        _Tab.today => TodayScreen(
            controller: _c,
            onTell: _tell,
            onAsk: _ask,
            onMail: () => _home(_Tab.mail),
            onAlerts: () => _home(_Tab.alerts),
            onConnections: () => ConnectionsPage.open(context, _c),
          ),
        _Tab.mail => MailScreen(controller: _c, onAsk: _ask, onMachineMail: () => MachineMailPage.open(context, _c)),
        _Tab.jarvis => DuetScreen(controller: _c, input: _toJarvis),
        _Tab.alerts => AlertsScreen(controller: _c, onMachineMail: () => MachineMailPage.open(context, _c)),
        _Tab.more => MoreScreen(controller: _c),
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_c, _c.desk]),
        builder: (context, _) {
          if (!_c.initialized) {
            return const Scaffold(body: Center(child: JarvisOrb(phase: JarvisPhase.thinking, size: 120)));
          }
          if (!_c.isConfigured) return _FirstRun(controller: _c);
          return PopScope(
            canPop: _tab == _Tab.today,
            onPopInvokedWithResult: (gone, _) => gone ? null : _go(_Tab.today),
            child: LayoutBuilder(builder: (context, box) => _frame(context, box.maxWidth)),
          );
        },
      );

  Widget _frame(BuildContext context, double width) {
    final scheme = Theme.of(context).colorScheme;
    _pages[_tab] = _page(_tab); // the others keep what they had and cost nothing
    final body = SafeArea(
      bottom: false,
      child: Stack(
        children: [
          Column(
            children: [
              // Today and Mail say it by themselves while they have nothing to show yet
              if (_c.desk.today != null || (_tab != _Tab.today && _tab != _Tab.mail)) const LostNotice(),
              if (_c.workingOn != null)
                Measure(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                    child: WorkingLine(text: _c.workingOn!, action: 'Stop', onAction: _c.stopWorking),
                  ),
                ),
              Expanded(
                child: IndexedStack(
                  index: _tab.index,
                  children: [
                    for (final t in _Tab.values)
                      HeroMode(
                        enabled: t == _tab,
                        child: TickerMode(enabled: t == _tab, child: _pages[t] ?? const SizedBox.shrink()),
                      ),
                  ],
                ),
              ),
            ],
          ),
          Positioned(
            top: 8,
            left: 14,
            right: 14,
            child: _News(text: _c.liveEventBanner, onOpen: () => _home(_Tab.today), onClose: _c.clearBanner),
          ),
        ],
      ),
    );

    Widget counted(IconData icon, int n) => Badge(
          isLabelVisible: n > 0,
          backgroundColor: scheme.primary,
          textColor: scheme.onPrimary,
          label: Text(n > 99 ? '99+' : '$n'),
          child: Icon(icon),
        );
    // The orb stays itself, in colour: it is the one thing here you can talk to
    final orb = SizedBox.square(
      dimension: 24,
      child: OverflowBox(
        maxWidth: 38,
        maxHeight: 38,
        child: JarvisOrbGlyph(size: 38, phase: jarvisPhaseFromString(_c.talkPhase)),
      ),
    );
    final places = [
      ('Today', const Icon(Icons.wb_sunny_outlined), const Icon(Icons.wb_sunny_rounded)),
      ('Mail', counted(Icons.mail_outline_rounded, _c.mailBadge), counted(Icons.mail_rounded, _c.mailBadge)),
      ('Jarvis', orb, orb),
      (
        'Alerts',
        counted(Icons.notifications_none_rounded, _c.alertBadge),
        counted(Icons.notifications_rounded, _c.alertBadge)
      ),
      ('More', const Icon(Icons.menu_rounded), const Icon(Icons.menu_rounded)),
    ];

    if (width >= 840) {
      final label = Theme.of(context).textTheme.labelMedium;
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              backgroundColor: scheme.surface,
              indicatorColor: scheme.surfaceContainerHighest,
              selectedIconTheme: IconThemeData(color: scheme.onSurface),
              unselectedIconTheme: IconThemeData(color: mutedOf(context)),
              selectedLabelTextStyle: label?.copyWith(fontSize: 14, color: scheme.onSurface),
              unselectedLabelTextStyle: label?.copyWith(fontSize: 14),
              extended: width >= 1140,
              minExtendedWidth: 200,
              labelType: width >= 1140 ? NavigationRailLabelType.none : NavigationRailLabelType.all,
              selectedIndex: _tab.index,
              onDestinationSelected: (i) => _go(_Tab.values[i]),
              destinations: [
                for (final (name, icon, picked) in places)
                  NavigationRailDestination(
                    icon: icon,
                    selectedIcon: picked,
                    label: Text(name),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                  ),
              ],
            ),
            VerticalDivider(width: 1, thickness: 1, color: scheme.outline),
            Expanded(child: body),
          ],
        ),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outline))),
        child: NavigationBarTheme(
          data: NavigationBarThemeData(
            iconTheme: WidgetStateProperty.resolveWith(
              (s) => IconThemeData(
                size: 24,
                color: s.contains(WidgetState.selected) ? scheme.onSurface : mutedOf(context),
              ),
            ),
            labelTextStyle: WidgetStateProperty.resolveWith(
              (s) => TextStyle(
                fontSize: 12,
                fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
                color: s.contains(WidgetState.selected) ? scheme.onSurface : mutedOf(context),
              ),
            ),
          ),
          child: NavigationBar(
            height: 68,
            elevation: 0,
            backgroundColor: scheme.surface,
            surfaceTintColor: Colors.transparent,
            indicatorColor: scheme.surfaceContainerHighest,
            selectedIndex: _tab.index,
            onDestinationSelected: (i) => _go(_Tab.values[i]),
            destinations: [
              for (final (name, icon, picked) in places)
                NavigationDestination(icon: icon, selectedIcon: picked, label: name),
            ],
          ),
        ),
      ),
    );
  }
}

/// Something just happened. Lies over the page, so nothing underneath moves.
class _News extends StatelessWidget {
  final String? text;
  final VoidCallback onOpen;
  final VoidCallback onClose;

  const _News({required this.text, required this.onOpen, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 150),
      switchInCurve: easeOut,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: still
            ? child
            : AnimatedBuilder(
                animation: anim,
                builder: (_, child) => Transform.translate(offset: Offset(0, -8 * (1 - anim.value)), child: child),
                child: child,
              ),
      ),
      child: text == null || text!.trim().isEmpty
          ? const SizedBox.shrink()
          : Measure(
              key: ValueKey(text),
              child: Semantics(
                liveRegion: true,
                child: Material(
                  color: theme.colorScheme.inverseSurface,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      onClose();
                      onOpen();
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              text!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onInverseSurface,
                                height: 1.35,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: onClose,
                            icon: Icon(Icons.close_rounded, size: 20, color: theme.colorScheme.onInverseSurface),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _FirstRun extends StatelessWidget {
  final AppController controller;

  const _FirstRun({required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: JarvisOrb(phase: JarvisPhase.idle, size: 96),
                  ),
                  const SizedBox(height: 20),
                  Text('Connect to your server', style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 8),
                  Text(
                    'Your mail stays there. This phone only needs the address and the key.',
                    style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                  ),
                  const SizedBox(height: 24),
                  ServerForm(controller: controller),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
