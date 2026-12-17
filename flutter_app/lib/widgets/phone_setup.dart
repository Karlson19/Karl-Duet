import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import '../theme/ops_theme.dart';

/// The three things Jarvis needs switched on to run the phone, each with what it is for.
/// Android makes the user flip these themselves, so every row opens the right page.
class PhoneSetup extends StatelessWidget {
  final AppController controller;

  const PhoneSetup({super.key, required this.controller});

  /// True when something on the list is still off.
  static bool needed(AppController c) =>
      c.phoneAbilities.isNotEmpty &&
      (c.phoneAbilities['hands'] != true || c.phoneAbilities['notifications'] != true);

  static Future<void> show(BuildContext context, AppController controller) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Let Jarvis use your phone', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 16),
              PhoneSetup(controller: controller),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final has = controller.phoneAbilities;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Ability(
              icon: Icons.mic_none_rounded,
              title: 'Microphone',
              detail: 'Hears you. The phone writes down what you say; if it can\'t, your own server does.',
              on: has['mic'] == true,
              onTurnOn: () => controller.openPhoneSetting('app'),
            ),
            _Ability(
              icon: Icons.touch_app_outlined,
              title: 'Jarvis hands',
              detail: 'Types what you dictate, presses Send after your yes, and hears you during calls. '
                  'Open Installed apps, then Jarvis hands.',
              on: has['hands'] == true,
              onTurnOn: () => controller.openPhoneSetting('hands'),
            ),
            _Ability(
              icon: Icons.notifications_none_rounded,
              title: 'Notification access',
              detail: 'Answers “any WhatsApp messages?” and “did I miss a call?”',
              on: has['notifications'] == true,
              onTurnOn: () => controller.openPhoneSetting('notifications'),
            ),
            const SizedBox(height: 4),
            Text(
              'Jarvis looks at the screen only when you ask for something there. While it does a job for you '
              'inside an app, the words on that screen go to your own server and its AI, to choose the next tap. '
              'Notifications it reads to you are never sent anywhere.',
              style: theme.textTheme.bodySmall,
            ),
            if (has['hands'] != true)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 48),
                    foregroundColor: theme.colorScheme.primary,
                  ),
                  onPressed: () => controller.openPhoneSetting('app'),
                  child: const Text('Greyed out? Open app info, tap ⋮, then Allow restricted settings'),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Ability extends StatelessWidget {
  final IconData icon;
  final String title;
  final String detail;
  final bool on;
  final VoidCallback onTurnOn;

  const _Ability({
    required this.icon,
    required this.title,
    required this.detail,
    required this.on,
    required this.onTurnOn,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.color!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: muted),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(detail, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (on)
            Semantics(
              label: '$title is on',
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.check_rounded,
                      size: 18,
                      color: theme.brightness == Brightness.dark ? OpsColors.healthy : const Color(0xFF15803D),
                    ),
                    const SizedBox(width: 4),
                    const Text('On', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            )
          else
            FilledButton(
              onPressed: () {
                HapticFeedback.selectionClick();
                onTurnOn();
              },
              style: FilledButton.styleFrom(minimumSize: const Size(84, 44)),
              child: const Text('Turn on'),
            ),
        ],
      ),
    );
  }
}
