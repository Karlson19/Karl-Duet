import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import 'calm.dart' show easeOut;
import 'jarvis_overlay.dart';

/// Where you type to Jarvis, with the voice orb in it when there is nothing to send.
class AskBar extends StatelessWidget {
  final AppController controller;
  final TextEditingController input;
  final ValueChanged<String> onSend;

  /// Off while the large orb is on screen: one voice button at a time.
  final bool showOrb;
  final String? hint;
  final String heroTag;

  const AskBar({
    super.key,
    required this.controller,
    required this.input,
    required this.onSend,
    this.showOrb = true,
    this.hint,
    this.heroTag = 'jarvis-orb-duet',
  });

  /// During a talk: what he heard or says, so you can see that he is with you.
  String? get _talk {
    final words = controller.wakeWordStatus;
    return switch (controller.talkPhase) {
      'listening' when words == 'Listening' => 'Listening, just talk',
      // While you speak the newest words matter most
      'listening' when words.length > 30 => '…${words.substring(words.length - 30).trimLeft()}',
      'idle' => null,
      _ => words,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waiting = controller.messageToConfirm;
    final hint = _talk ??
        this.hint ??
        (waiting != null && waiting.needsText ? 'Message to ${waiting.to}' : 'Ask or tell Jarvis…');
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 3, 4, 3),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(27),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: input,
                minLines: 1,
                maxLines: 5,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.35),
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.send,
                onSubmitted: onSend,
                decoration: InputDecoration(
                  hintText: hint,
                  hintMaxLines: 1,
                  hintStyle: theme.textTheme.bodyLarge?.copyWith(
                    height: 1.35,
                    color: theme.textTheme.bodySmall!.color,
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: input,
              builder: (context, value, _) {
                final hasText = value.text.trim().isNotEmpty;
                return SizedBox.square(
                  dimension: 48,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    switchInCurve: easeOut,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: MediaQuery.disableAnimationsOf(context) ? child : ScaleTransition(
                        scale: Tween<double>(begin: 0.9, end: 1).animate(anim),
                        child: child,
                      ),
                    ),
                    child: hasText
                        ? IconButton.filled(
                            key: const ValueKey('send'),
                            tooltip: 'Send',
                            style: IconButton.styleFrom(
                              backgroundColor: theme.colorScheme.primary,
                              foregroundColor: theme.colorScheme.onPrimary,
                              fixedSize: const Size.square(40),
                            ),
                            onPressed: () => onSend(input.text),
                            icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                          )
                        : showOrb
                            ? JarvisVoiceButton(
                                key: const ValueKey('jarvis'),
                                controller: controller,
                                heroTag: heroTag,
                              )
                            : const SizedBox.shrink(),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
