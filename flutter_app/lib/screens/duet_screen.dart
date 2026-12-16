import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import '../widgets/jarvis_overlay.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/ops_widgets.dart';

/// Claude-inspired editorial conversational NOC & Executive Email co-pilot.
class DuetScreen extends StatefulWidget {
  final AppController controller;

  const DuetScreen({super.key, required this.controller});

  @override
  State<DuetScreen> createState() => _DuetScreenState();
}

class _DuetScreenState extends State<DuetScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  static const _quickPrompts = [
    'Play Afrobeats on Spotify',
    'Show me directions to East Legon',
    'Order chicken jollof on Bolt Food',
    'What is the USD to GHS exchange rate right now?',
    'What is on my calendar this week?',
    'Give me a sharp briefing of today\'s NOC alerts & emails',
  ];

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    if (text.trim().isEmpty) return;
    HapticFeedback.lightImpact();
    _inputCtrl.clear();
    await widget.controller.sendChatMessage(text);
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _runSuggestedAction(ChatTurn turn) async {
    HapticFeedback.mediumImpact();
    try {
      final msg = await widget.controller.executeChatAction(turn);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  Future<void> _runDeviceAction(ChatTurn turn, {Map<String, dynamic>? overrideAction}) async {
    HapticFeedback.mediumImpact();
    final msg = await widget.controller.executeDeviceActionForTurn(
      turn,
      overrideAction: overrideAction,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _toggleVoice() async {
    final c = widget.controller;
    if (!NativeBridge.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Walkie-Talkie Voice Mode runs natively on Android.')),
      );
      return;
    }
    if (c.isRecordingVoice) {
      HapticFeedback.mediumImpact();
      try {
        final spoken = await c.stopVoiceAndAskDuet();
        _scrollToBottom();
        if (mounted && spoken.startsWith('No speech')) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(spoken)));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Voice error: $e')));
        }
      }
    } else {
      HapticFeedback.heavyImpact();
      final ok = await c.startVoiceCapture();
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Grant Microphone permission and tap Mic again.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final turns = c.chatTurns;

    final orbMood = c.isRecordingVoice
        ? AgentMood.urgent
        : (c.isChatThinking || c.isTranscribingVoice)
            ? AgentMood.thinking
            : c.pending.any((p) => p.isDelayedAck)
                ? AgentMood.urgent
                : (c.status?.paused == true ? AgentMood.paused : AgentMood.calm);

    return Column(
      children: [
        // Minimalist Audio Controls Strip
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: borderCol)),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => c.toggleTtsAutoSpeak(!c.ttsAutoSpeak),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        c.ttsAutoSpeak ? Icons.volume_up_rounded : Icons.volume_off_outlined,
                        size: 15,
                        color: c.ttsAutoSpeak ? OpsColors.accent : OpsColors.fyi,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        c.ttsAutoSpeak ? 'Auto-Speak ON' : 'Auto-Speak',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.ttsAutoSpeak ? OpsColors.accent : OpsColors.fyi,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => c.toggleWakeWord(!c.wakeWordEnabled),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        c.wakeWordEnabled ? Icons.hearing_rounded : Icons.hearing_disabled_outlined,
                        size: 15,
                        color: c.wakeWordEnabled ? OpsColors.healthy : OpsColors.fyi,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        c.wakeWordEnabled ? 'Hey Jarvis ON' : 'Hey Jarvis',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.wakeWordEnabled ? OpsColors.healthy : OpsColors.fyi,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  HapticFeedback.lightImpact();
                  c.speakMorningBriefing();
                },
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.record_voice_over_outlined, size: 15, color: OpsColors.fyi),
                      SizedBox(width: 5),
                      Text('Audio Brief',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
              if (c.isRecordingVoice)
                const SignalBadge(label: 'LISTENING', color: OpsColors.actNow)
              else if (c.isTranscribingVoice)
                const SignalBadge(label: 'WHISPER STT', color: OpsColors.accent)
              else if (turns.isNotEmpty)
                InkWell(
                  onTap: c.clearChat,
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Text(
                      'New Chat',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: OpsColors.fyi,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: turns.isEmpty
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
                  children: [
                    Center(child: AgentOrb(mood: orbMood, size: 68)),
                    const SizedBox(height: 18),
                    Text(
                      'What needs attention?',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'NOC alerts, VIP guard, Google Calendar, Spotify, Maps, food delivery, live FX & web search.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 26),
                    const SectionKicker(title: 'Quick Prompts'),
                    const SizedBox(height: 10),
                    for (var i = 0; i < _quickPrompts.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GlassCard(
                          borderRadius: 10,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          onTap: () => _send(_quickPrompts[i]),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _quickPrompts[i],
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Icon(Icons.north_east_rounded, size: 15, color: OpsColors.fyi),
                            ],
                          ),
                        ),
                      ),
                  ],
                )
              : ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
                  itemCount: turns.length + (c.isChatThinking ? 1 : 0),
                  itemBuilder: (ctx, i) {
                    if (i == turns.length) {
                      return Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Row(
                          children: [
                            const AgentOrb(mood: AgentMood.thinking, size: 26),
                            const SizedBox(width: 10),
                            Text(
                              'Analyzing live inbox telemetry…',
                              style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                            ),
                          ],
                        ),
                      );
                    }
                    final t = turns[i];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: t.role == 'user'
                          ? _UserMessage(turn: t)
                          : _EditorialAssistantReply(
                              turn: t,
                              onRunAction: () => _runSuggestedAction(t),
                              onRunDeviceAction: () => _runDeviceAction(t),
                              onPickDeviceSuggestion: (act) => _runDeviceAction(t, overrideAction: act),
                              onSpeak: () => c.speakText(t.text),
                            ),
                    );
                  },
                ),
        ),

        // Matte Precision Composer
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: borderCol)),
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
            decoration: BoxDecoration(
              color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: c.isRecordingVoice ? OpsColors.actNow : borderCol,
                width: c.isRecordingVoice ? 1.4 : 1,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: _send,
                    decoration: const InputDecoration(
                      hintText: 'Ask Karl Duet anything…',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: c.isRecordingVoice ? 'Stop and send' : 'Dictate a message',
                  onPressed: (c.isChatThinking || c.isTranscribingVoice) ? null : _toggleVoice,
                  icon: c.isTranscribingVoice
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : Icon(
                          c.isRecordingVoice ? Icons.stop_circle_rounded : Icons.mic_none_rounded,
                          size: 21,
                          color: c.isRecordingVoice ? OpsColors.actNow : OpsColors.accent,
                        ),
                ),
                // Empty composer: talk to Jarvis. Typed text: send it.
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _inputCtrl,
                  builder: (context, value, _) {
                    final hasText = value.text.trim().isNotEmpty;
                    return SizedBox.square(
                      dimension: 48,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 160),
                        switchInCurve: const Cubic(0.23, 1, 0.32, 1),
                        transitionBuilder: (child, anim) => FadeTransition(
                          opacity: anim,
                          child: ScaleTransition(
                            scale: Tween<double>(begin: 0.9, end: 1).animate(anim),
                            child: child,
                          ),
                        ),
                        child: hasText
                            ? Center(
                                key: const ValueKey('send'),
                                child: SizedBox.square(
                                  dimension: 36,
                                  child: FilledButton(
                                    style: FilledButton.styleFrom(
                                      padding: EdgeInsets.zero,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    onPressed:
                                        c.isChatThinking ? null : () => _send(_inputCtrl.text),
                                    child: const Icon(Icons.arrow_upward_rounded, size: 18),
                                  ),
                                ),
                              )
                            : JarvisVoiceButton(
                                key: const ValueKey('jarvis'),
                                controller: c,
                                heroTag: 'jarvis-orb-duet',
                              ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _UserMessage extends StatelessWidget {
  final ChatTurn turn;

  const _UserMessage({required this.turn});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isDark ? OpsColors.borderDark : OpsColors.borderLight,
            ),
          ),
          child: Text(
            turn.text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
        ),
      ),
    );
  }
}

class _EditorialAssistantReply extends StatelessWidget {
  final ChatTurn turn;
  final VoidCallback onRunAction;
  final VoidCallback onRunDeviceAction;
  final void Function(Map<String, dynamic> action) onPickDeviceSuggestion;
  final VoidCallback onSpeak;

  const _EditorialAssistantReply({
    required this.turn,
    required this.onRunAction,
    required this.onRunDeviceAction,
    required this.onPickDeviceSuggestion,
    required this.onSpeak,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const AgentOrb(mood: AgentMood.calm, size: 22),
            const SizedBox(width: 8),
            const Text(
              'Karl Duet',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
            if (turn.providerTag.isNotEmpty) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  turn.providerTag,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 10,
                    color: OpsColors.fyi,
                  ),
                ),
              ),
            ] else
              const Spacer(),
            IconButton(
              tooltip: 'Read aloud',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.volume_up_outlined, size: 16, color: OpsColors.fyi),
              onPressed: onSpeak,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 30),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                turn.text,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
              ),
              if (turn.highlights.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final h in turn.highlights)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('• ',
                            style: TextStyle(color: OpsColors.accent, fontWeight: FontWeight.w700)),
                        Expanded(child: Text(h, style: theme.textTheme.bodyMedium)),
                      ],
                    ),
                  ),
              ],
              if (turn.deviceSuggestions.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in turn.deviceSuggestions)
                      if (s['action'] is Map<String, dynamic>)
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                          ),
                          onPressed: () =>
                              onPickDeviceSuggestion(s['action'] as Map<String, dynamic>),
                          icon: Icon(
                            ((s['action'] as Map<String, dynamic>)['type'] == 'whatsapp_draft')
                                ? Icons.chat_bubble_outline_rounded
                                : Icons.call_rounded,
                            size: 15,
                            color: OpsColors.accent,
                          ),
                          label: Text(
                            (s['name'] ?? s['number'] ?? 'Contact').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                ),
              ],
              if (turn.deviceAction != null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SignalBadge(
                      label: turn.actionExecuted
                          ? 'HANDS EXECUTED'
                          : (NativeBridge.isAndroid ? 'DEVICE ACTION' : 'ANDROID HANDS'),
                      color: turn.actionExecuted ? OpsColors.healthy : OpsColors.accent,
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      ),
                      onPressed: onRunDeviceAction,
                      icon: const Icon(Icons.play_arrow_rounded, size: 15, color: OpsColors.accent),
                      label: Text(
                        turn.suggestedActionLabel.isNotEmpty
                            ? turn.suggestedActionLabel
                            : 'Run again',
                      ),
                    ),
                  ],
                ),
                if (turn.deviceActionStatus.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    turn.deviceActionStatus,
                    style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                  ),
                ],
              ],
              if (turn.suggestedAction != 'none') ...[
                const SizedBox(height: 12),
                turn.actionExecuted
                    ? const SignalBadge(label: 'EXECUTED', color: OpsColors.healthy)
                    : OutlinedButton.icon(
                        onPressed: onRunAction,
                        icon: const Icon(Icons.bolt_rounded, size: 15, color: OpsColors.accent),
                        label: Text(
                          turn.suggestedActionLabel.isNotEmpty
                              ? turn.suggestedActionLabel
                              : 'Run ${turn.suggestedAction}',
                        ),
                      ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
