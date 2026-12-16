import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/jarvis_orb.dart';
import '../widgets/jarvis_overlay.dart';
import '../widgets/phone_setup.dart';

const _easeOut = Cubic(0.23, 1, 0.32, 1);

/// The conversation with Jarvis: two voices on one page. Yours is the blue of the orb, Jarvis's is
/// plain text at reading size. The orb under the thumb is the one way to talk.
class DuetScreen extends StatefulWidget {
  final AppController controller;

  const DuetScreen({super.key, required this.controller});

  @override
  State<DuetScreen> createState() => _DuetScreenState();
}

class _DuetScreenState extends State<DuetScreen> {
  final _inputCtrl = TextEditingController();

  AppController get _c => widget.controller;

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    if (text.trim().isEmpty) return;
    HapticFeedback.lightImpact();
    _inputCtrl.clear();
    final answer = await _c.sendChatMessage(text);
    if (answer == null) {
      // Still busy with the last question: give the words back instead of dropping them
      _inputCtrl.text = text;
      _note('Still answering your last question.');
    }
  }

  void _note(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _try(Future<String> Function() run) async {
    HapticFeedback.mediumImpact();
    try {
      _note(await run());
    } catch (e) {
      _note('That failed: $e');
    }
  }

  void _answer(String words) {
    if (_c.messageToConfirm != null) {
      _send(words);
      return;
    }
    setState(() {}); // the card is out of date
    _note('That message timed out, so nothing was sent. Ask Jarvis again.');
  }

  void _newChat() {
    final old = _c.clearChat();
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: const Text('Started a new chat.'),
        action: SnackBarAction(label: 'Undo', onPressed: () => _c.restoreChat(old)),
      ));
  }

  @override
  Widget build(BuildContext context) {
    // A short screen, big text or an open keyboard leaves no room for the large orb
    return LayoutBuilder(
      builder: (context, box) =>
          _page(roomy: box.maxHeight / MediaQuery.textScalerOf(context).scale(1) > 560),
    );
  }

  Widget _page({required bool roomy}) {
    final empty = _c.chatTurns.isEmpty;
    return Column(
      children: [
        _Column(child: _VoiceStrip(controller: _c, onNewChat: _newChat)),
        if (_c.dictating) _Column(child: _DictationBar(onStop: _c.stopDictation)),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: empty ? _Opening(controller: _c, onSay: _send) : _conversation(),
            ),
          ),
        ),
        if (empty && roomy) _BigOrb(controller: _c),
        _Column(
          child: _Composer(controller: _c, input: _inputCtrl, onSend: _send, showOrb: !empty || !roomy),
        ),
      ],
    );
  }

  Widget _conversation() {
    final turns = _c.chatTurns;
    final waiting = _c.messageToConfirm;
    final confirming = waiting != null && !waiting.needsText;
    final extra = _c.isChatThinking || _c.phoneBusy ? 1 : 0;
    return ListView.builder(
      // Newest at the bottom, next to the composer, with no scrolling to catch up
      reverse: true,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      itemCount: turns.length + extra,
      itemBuilder: (context, i) {
        if (i < extra) return _Thinking(onPhone: _c.phoneBusy);
        final index = turns.length - 1 - (i - extra);
        final turn = turns[index];
        final latest = index == turns.length - 1;
        final Widget child;
        if (turn.role == 'user') {
          child = _YourWords(text: turn.text);
        } else if (latest && confirming) {
          child = _MessageCard(
            message: waiting,
            // The same words you could have said, so the chat shows what you decided
            onSend: () => _answer('Yes, send it'),
            onCancel: () => _answer("No, don't send it"),
          );
        } else {
          child = _Answer(
            turn: turn,
            latest: latest,
            onAction: () => _try(() => _c.executeChatAction(turn)),
            onPhoneAction: ([action]) =>
                _try(() => _c.executeDeviceActionForTurn(turn, overrideAction: action)),
            onSpeak: () => _c.speakText(turn.text),
          );
        }
        // Your words sit close to the answer they led to; a new question starts after a clear gap
        return Padding(
          key: ObjectKey(turn),
          padding: EdgeInsets.only(bottom: turn.role == 'user' ? 12 : 28),
          child: _Arrive(turn: turn, child: child),
        );
      },
    );
  }
}

/// One measure for everything on the page, so wide screens keep the lines readable.
class _Column extends StatelessWidget {
  final Widget child;

  const _Column({required this.child});

  @override
  Widget build(BuildContext context) => Center(
        heightFactor: 1,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: child),
      );
}

/// New lines rise a few pixels as they land; older ones are simply there.
class _Arrive extends StatelessWidget {
  final ChatTurn turn;
  final Widget child;

  const _Arrive({required this.turn, required this.child});

  @override
  Widget build(BuildContext context) {
    final fresh = DateTime.now().difference(turn.timestamp) < const Duration(milliseconds: 600);
    final still = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: fresh ? 0 : 1, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: _easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, still ? 0 : 8 * (1 - t)), child: child),
      ),
      child: child,
    );
  }
}

// --- Top strip ------------------------------------------------------------------------------------

/// Whether Jarvis is listening, whether answers are read aloud, and a fresh page.
class _VoiceStrip extends StatelessWidget {
  final AppController controller;
  final VoidCallback onNewChat;

  const _VoiceStrip({required this.controller, required this.onNewChat});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.color!;
    final on = c.wakeWordEnabled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
      child: Row(
        children: [
          Expanded(
            child: MergeSemantics(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  HapticFeedback.selectionClick();
                  c.toggleWakeWord(!on);
                },
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      SizedBox(
                        height: 32,
                        child: FittedBox(
                          child: Switch(
                            value: on,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            onChanged: (v) {
                              HapticFeedback.selectionClick();
                              c.toggleWakeWord(v);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Hey Jarvis', style: theme.textTheme.titleSmall),
                            Text(
                              c.voicePartial.isNotEmpty
                                  ? c.voicePartial
                                  : on || c.wakeWordStatus != 'Off'
                                      ? c.wakeWordStatus
                                      : 'Turn on to talk any time',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: c.ttsAutoSpeak ? 'Stop reading answers aloud' : 'Read answers aloud',
            isSelected: c.ttsAutoSpeak,
            onPressed: () {
              HapticFeedback.selectionClick();
              c.toggleTtsAutoSpeak(!c.ttsAutoSpeak);
            },
            icon: Icon(Icons.volume_off_outlined, size: 22, color: muted),
            selectedIcon: Icon(Icons.volume_up_rounded, size: 22, color: theme.colorScheme.primary),
          ),
          if (c.chatTurns.isNotEmpty)
            IconButton(
              tooltip: 'New chat',
              onPressed: onNewChat,
              icon: Icon(Icons.edit_square, size: 20, color: muted),
            ),
        ],
      ),
    );
  }
}

class _DictationBar extends StatelessWidget {
  final VoidCallback onStop;

  const _DictationBar({required this.onStop});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      decoration: BoxDecoration(
        color: _yourTint(context),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Typing what you say into the open app',
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(64, 44),
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: onStop,
            child: const Text('Stop'),
          ),
        ],
      ),
    );
  }
}

// --- Opening view ---------------------------------------------------------------------------------

class _Opening extends StatelessWidget {
  final AppController controller;
  final ValueChanged<String> onSay;

  const _Opening({required this.controller, required this.onSay});

  static String _greeting(int hour) => switch (hour) {
        >= 5 && < 12 => 'Good morning.',
        >= 12 && < 17 => 'Good afternoon.',
        _ => 'Good evening.',
      };

  /// What is waiting, in one sentence, most pressing first.
  static String standing(AppController c) {
    String n(int count, String one, String many) => count == 1 ? 'One $one' : '$count $many';
    final open = c.incidents.where((i) => i.status == 'active').length;
    final parts = [
      if (c.pending.isNotEmpty) n(c.pending.length, 'reply is waiting for your yes', 'replies are waiting for your yes'),
      if (open > 0) n(open, 'incident is still open', 'incidents are still open'),
      if (c.commitments.isNotEmpty)
        n(c.commitments.length, 'person is waiting to hear from you', 'people are waiting to hear from you'),
      if (c.followups.isNotEmpty) n(c.followups.length, 'follow-up is due', 'follow-ups are due'),
    ];
    if (parts.isEmpty) return 'Nothing is waiting for you right now.';
    return '${parts.take(2).join(' and ').replaceFirstMapped(RegExp(r'(?<= and )One'), (_) => 'one')}.';
  }

  static const _dictate = 'Open Samsung Notes and start dictating';
  static const _sayings = [
    (Icons.inbox_outlined, 'What needs my attention?'),
    (Icons.event_outlined, "What's on my calendar this week?"),
    (Icons.edit_note_rounded, _dictate),
    (Icons.chat_bubble_outline_rounded, 'Send a WhatsApp message'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.color!;
    final setup = PhoneSetup.needed(controller);
    final list = ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, _fade),
      children: [
        Text(_greeting(DateTime.now().hour), style: theme.textTheme.headlineMedium),
        const SizedBox(height: 8),
        Text(standing(controller), style: theme.textTheme.bodyLarge?.copyWith(fontSize: 17, color: muted)),
        const SizedBox(height: 16),
        if (setup)
          _Saying(
            icon: Icons.touch_app_outlined,
            text: 'Let Jarvis use your phone',
            accent: true,
            trailing: 'Set up',
            onTap: () => PhoneSetup.show(context, controller),
          ),
        for (final (icon, text) in _sayings)
          // Typing needs the hands, so it isn't offered before they are on
          if (!setup || text != _dictate) _Saying(icon: icon, text: text, onTap: () => onSay(text)),
        _Saying(
          icon: Icons.record_voice_over_outlined,
          text: 'Read me my brief',
          onTap: controller.speakMorningBriefing,
        ),
      ],
    );
    // When the list is taller than the space above the orb, it fades out instead of being cut in half
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (box) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Colors.white, Colors.white, Colors.transparent],
        stops: [0, box.height > _fade ? 1 - _fade / box.height : 0, 1],
      ).createShader(box),
      child: list,
    );
  }

  static const _fade = 16.0;
}

class _Saying extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool accent;
  final String? trailing;
  final VoidCallback onTap;

  const _Saying({
    required this.icon,
    required this.text,
    required this.onTap,
    this.accent = false,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Icon(icon, size: 21, color: accent ? primary : theme.textTheme.bodySmall!.color),
            const SizedBox(width: 14),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(text, style: theme.textTheme.bodyLarge?.copyWith(height: 1.3)),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 10),
              Text(trailing!, style: theme.textTheme.titleSmall?.copyWith(color: primary)),
            ],
          ],
        ),
      ),
    );
  }
}

/// The way in: one large orb where the thumb already is.
class _BigOrb extends StatefulWidget {
  final AppController controller;

  const _BigOrb({required this.controller});

  @override
  State<_BigOrb> createState() => _BigOrbState();
}

class _BigOrbState extends State<_BigOrb> {
  bool _down = false;

  static const _hero = 'jarvis-orb-duet-large';

  void _open() =>
      showJarvisOverlay(context, widget.controller, briefing: false, heroTag: _hero);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: 'Talk to Jarvis',
        excludeSemantics: true,
        onTap: _open,
        child: InkResponse(
          key: const ValueKey('duet-orb'),
          radius: 76,
          splashColor: Colors.transparent, // the orb itself answers the press
          highlightColor: Colors.transparent,
          onHighlightChanged: (down) => setState(() => _down = down),
          onTap: _open,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: _down ? 0.96 : 1,
                duration: const Duration(milliseconds: 140),
                curve: _easeOut,
                child: Hero(tag: _hero, child: JarvisOrb(phase: JarvisPhase.idle, size: 108)),
              ),
              Text(
                'Tap to talk',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// --- Conversation ---------------------------------------------------------------------------------

Color _yourTint(BuildContext context) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  return Color.alphaBlend(
    theme.colorScheme.secondary.withValues(alpha: dark ? 0.17 : 0.1),
    theme.scaffoldBackgroundColor,
  );
}

class _YourWords extends StatelessWidget {
  final String text;

  const _YourWords({required this.text});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: FractionallySizedBox(
        widthFactor: 0.84,
        alignment: Alignment.centerRight,
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: BoxDecoration(
              color: _yourTint(context),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(6),
              ),
            ),
            child: Text(text, style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.35)),
          ),
        ),
      ),
    );
  }
}

class _Thinking extends StatelessWidget {
  final bool onPhone;

  const _Thinking({required this.onPhone});

  @override
  Widget build(BuildContext context) {
    // Most phone work is over in a blink; the row stays unseen unless there is something to wait for
    return TweenAnimationBuilder<double>(
      key: ValueKey(onPhone),
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: onPhone ? 500 : 160),
      curve: onPhone ? const Interval(0.6, 1, curve: _easeOut) : _easeOut,
      builder: (context, t, child) => Opacity(opacity: t, child: child),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Semantics(
          liveRegion: true,
          child: Row(
            children: [
              const JarvisOrb(phase: JarvisPhase.thinking, size: 32),
              const SizedBox(width: 10),
              Text(onPhone ? 'Doing it…' : 'Thinking…', style: Theme.of(context).textTheme.bodyLarge),
            ],
          ),
        ),
      ),
    );
  }
}

class _Answer extends StatelessWidget {
  final ChatTurn turn;
  final bool latest;
  final VoidCallback onAction;
  final void Function([Map<String, dynamic>? action]) onPhoneAction;
  final VoidCallback onSpeak;

  const _Answer({
    required this.turn,
    required this.latest,
    required this.onAction,
    required this.onPhoneAction,
    required this.onSpeak,
  });

  /// "On your phone", or how long the answer took. Which model wrote it belongs in System.
  String get _source {
    if (turn.onPhone || turn.providerTag.startsWith('jarvis_device')) return 'On your phone';
    final ms = int.tryParse(RegExp(r'(\d+)ms').firstMatch(turn.providerTag)?.group(1) ?? '');
    return ms == null ? '' : '${(ms / 1000).toStringAsFixed(1)} seconds';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.color!;
    final choosing = turn.deviceSuggestions.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: latest, // TalkBack reads a new answer without hunting for it
          child: SelectableText(
            turn.text,
            style: theme.textTheme.bodyLarge?.copyWith(fontSize: 16.5, height: 1.5),
          ),
        ),
        // For a phone action the highlight only repeats the label of the action below
        if (turn.highlights.isNotEmpty && turn.deviceAction == null) ...[
          const SizedBox(height: 10),
          for (final h in turn.highlights)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 8, right: 12),
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(color: theme.colorScheme.primary, shape: BoxShape.circle),
                    ),
                  ),
                  Expanded(child: Text(h, style: theme.textTheme.bodyLarge?.copyWith(height: 1.4))),
                ],
              ),
            ),
        ],
        if (choosing) ...[
          const SizedBox(height: 8),
          for (final (i, s) in turn.deviceSuggestions.indexed)
            if (s['action'] is Map<String, dynamic>)
              _Choice(
                number: i + 1,
                suggestion: s,
                onTap: () => onPhoneAction(s['action'] as Map<String, dynamic>),
              ),
        ] else if (turn.deviceAction != null) ...[
          const SizedBox(height: 12),
          _PhoneActionRow(turn: turn, onRun: onPhoneAction),
        ],
        if (turn.suggestedAction != 'none') ...[
          const SizedBox(height: 12),
          turn.actionExecuted
              ? const _Done(text: 'Done')
              : OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: onAction,
                  child: Text(
                    turn.suggestedActionLabel.isNotEmpty ? turn.suggestedActionLabel : 'Do it',
                  ),
                ),
        ],
        if (latest)
          Transform.translate(
            offset: const Offset(-12, 0), // the icons' glyphs, not their tap areas, line up with the text
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Read aloud',
                  onPressed: onSpeak,
                  icon: Icon(Icons.volume_up_outlined, size: 20, color: muted),
                ),
                IconButton(
                  tooltip: 'Copy',
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    Clipboard.setData(ClipboardData(text: turn.text));
                  },
                  icon: Icon(Icons.copy_rounded, size: 18, color: muted),
                ),
                const SizedBox(width: 4),
                Text(_source, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
      ],
    );
  }
}

class _Done extends StatelessWidget {
  final String text;

  const _Done({required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_rounded, size: 18, color: _doneColor(context)),
        const SizedBox(width: 6),
        Text(text, style: Theme.of(context).textTheme.titleSmall),
      ],
    );
  }
}

Color _doneColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? OpsColors.healthy : const Color(0xFF15803D);

IconData _actionIcon(String type) => switch (type) {
      'spotify_play' => Icons.music_note_rounded,
      'youtube_search' => Icons.play_circle_outline_rounded,
      'maps_navigate' || 'maps_search' => Icons.near_me_outlined,
      'order_food' => Icons.restaurant_rounded,
      'book_ride' => Icons.local_taxi_outlined,
      'whatsapp_draft' || 'sms_draft' => Icons.chat_bubble_outline_rounded,
      'call_dial' => Icons.call_outlined,
      'set_alarm' || 'set_timer' => Icons.alarm_rounded,
      'flashlight' => Icons.flashlight_on_outlined,
      _ => Icons.phone_android_rounded,
    };

/// What Jarvis did on the phone, whether it worked, and a way to do it again.
class _PhoneActionRow extends StatelessWidget {
  final ChatTurn turn;
  final VoidCallback onRun;

  const _PhoneActionRow({required this.turn, required this.onRun});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final done = turn.actionExecuted;
    final label = turn.suggestedActionLabel.isNotEmpty ? turn.suggestedActionLabel : 'Phone action';
    final status = turn.deviceActionStatus == turn.text ? '' : turn.deviceActionStatus;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.colorScheme.outline),
      ),
      child: Row(
        children: [
          Icon(
            _actionIcon((turn.deviceAction?['type'] ?? '').toString()),
            size: 20,
            color: theme.textTheme.bodySmall!.color,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.titleSmall),
                  if (status.isNotEmpty) Text(status, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ),
          if (done)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(Icons.check_rounded, size: 18, color: _doneColor(context), semanticLabel: 'Done'),
            ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(64, 44),
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: onRun,
            child: Text(done ? 'Again' : 'Try again'),
          ),
        ],
      ),
    );
  }
}

/// A contact Jarvis is asking about. The number is what you can say instead of tapping.
class _Choice extends StatelessWidget {
  final int number;
  final Map<String, dynamic> suggestion;
  final VoidCallback onTap;

  const _Choice({required this.number, required this.suggestion, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = ((suggestion['action'] as Map)['type'] ?? '').toString();
    final name = (suggestion['name'] ?? '').toString();
    final phone = (suggestion['number'] ?? '').toString();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: theme.colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: theme.colorScheme.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Text('$number', style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary)),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name.isEmpty ? phone : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      if (name.isNotEmpty && phone.isNotEmpty) Text(phone, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                Icon(_actionIcon(type), size: 20, color: theme.textTheme.bodySmall!.color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The exact message about to go out, and who it goes to. Nothing is sent without Send or a spoken yes.
class _MessageCard extends StatelessWidget {
  final MessageToConfirm message;
  final VoidCallback onSend;
  final VoidCallback onCancel;

  const _MessageCard({required this.message, required this.onSend, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.colorScheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${message.app} to ${message.to}', style: theme.textTheme.titleMedium),
          if (message.phone.isNotEmpty && message.phone != message.to)
            Text(message.phone, style: theme.textTheme.bodySmall),
          const SizedBox(height: 14),
          _YourWords(text: message.text),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: onCancel,
                  child: const Text("Don't send"),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                  ),
                  onPressed: onSend,
                  child: const Text('Send'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('Say “yes” to send, or “change it to” and the new words.', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

// --- Composer -------------------------------------------------------------------------------------

class _Composer extends StatelessWidget {
  final AppController controller;
  final TextEditingController input;
  final ValueChanged<String> onSend;

  /// Off while the large orb is on screen: one voice button at a time.
  final bool showOrb;

  const _Composer({
    required this.controller,
    required this.input,
    required this.onSend,
    required this.showOrb,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waiting = controller.messageToConfirm;
    final hint = waiting != null && waiting.needsText ? 'Message to ${waiting.to}' : 'Ask or tell Jarvis…';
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
                    switchInCurve: _easeOut,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(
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
                                heroTag: 'jarvis-orb-duet',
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
