import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import 'jarvis_orb.dart';

/// Presses shorter than this count as a tap; longer ones as hold-to-talk.
const Duration kJarvisHoldThreshold = Duration(milliseconds: 350);

/// Opens the full-screen Jarvis voice overlay and ends the session when it
/// closes. With [briefing], Jarvis speaks the live morning brief first.
Future<void> showJarvisOverlay(
  BuildContext context,
  AppController controller, {
  bool briefing = true,
  Object? heroTag,
}) async {
  HapticFeedback.mediumImpact();
  final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      fullscreenDialog: true,
      transitionDuration: Duration(milliseconds: reduceMotion ? 150 : 340),
      reverseTransitionDuration: Duration(milliseconds: reduceMotion ? 120 : 220),
      pageBuilder: (_, _, _) =>
          JarvisOverlay(controller: controller, briefing: briefing, heroTag: heroTag),
    ),
  );
  await controller.stopJarvisMode();
}

/// The Jarvis conversation surface: a breathing orb in the thumb zone,
/// live captions above it, and the wake-word toggle and Done below.
///
/// Tap the orb to talk, or press and hold while you speak and release to
/// send. Tap while Jarvis speaks to cut in. Swipe down, press Back or tap
/// Done to close.
class JarvisOverlay extends StatefulWidget {
  final AppController controller;
  final bool briefing;

  /// Starts a session as soon as the overlay opens.
  final bool autoStart;

  /// Whether this device can record voice. Defaults to Android.
  final bool? voiceSupported;

  /// Shared with the launch button's orb so the orb grows out of it.
  final Object? heroTag;

  /// Reads the live microphone level (0..1). Defaults to the native bridge.
  final Future<double> Function()? readMicLevel;

  const JarvisOverlay({
    super.key,
    required this.controller,
    this.briefing = true,
    this.autoStart = true,
    this.voiceSupported,
    this.heroTag,
    this.readMicLevel,
  });

  @override
  State<JarvisOverlay> createState() => _JarvisOverlayState();
}

enum _PressMode { none, start, listen, interrupt }

class _JarvisOverlayState extends State<JarvisOverlay> with SingleTickerProviderStateMixin {
  /// The overlay is always dark: the orb's light needs a dark field.
  static final ThemeData _overlayTheme = OpsTheme.dark();

  final ValueNotifier<double> _level = ValueNotifier<double>(0);
  final ValueNotifier<double> _drag = ValueNotifier<double>(0);
  late final AnimationController _dragBack =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 240))..addListener(
        () => _drag.value = _dragFrom * (1 - Curves.easeOutCubic.transform(_dragBack.value)),
      );
  double _dragFrom = 0;

  Timer? _levelTimer;
  bool _readingLevel = false;
  JarvisPhase? _lastPhase;
  bool _sessionStarted = false;
  bool _pressed = false;
  _PressMode _pressMode = _PressMode.none;
  Timer? _holdTimer;
  bool _held = false;

  AppController get _c => widget.controller;
  bool get _voiceSupported => widget.voiceSupported ?? NativeBridge.isAndroid;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onController);
    if (widget.autoStart && _voiceSupported) {
      _sessionStarted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _c.startJarvisSession(briefing: widget.briefing);
      });
    }
  }

  @override
  void didUpdateWidget(covariant JarvisOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onController);
    _levelTimer?.cancel();
    _holdTimer?.cancel();
    _dragBack.dispose();
    _level.dispose();
    _drag.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    setState(() {});
    _syncLevelPolling();
  }

  static JarvisPhase phaseOf(AppController c) {
    if (c.jarvisActive) return jarvisPhaseFromString(c.jarvisPhase);
    if (c.jarvisBusy) return JarvisPhase.thinking;
    return JarvisPhase.idle;
  }

  // --- Microphone level ---

  void _syncLevelPolling() {
    final listening =
        _voiceSupported && phaseOf(_c) == JarvisPhase.listening && _c.isRecordingVoice;
    if (listening && _levelTimer == null) {
      _levelTimer = Timer.periodic(const Duration(milliseconds: 70), (_) => _readLevel());
    } else if (!listening && _levelTimer != null) {
      _levelTimer?.cancel();
      _levelTimer = null;
      _level.value = 0;
    }
  }

  Future<void> _readLevel() async {
    if (_readingLevel) return;
    _readingLevel = true;
    try {
      final v = await (widget.readMicLevel ?? NativeBridge.getMicLevel)();
      if (mounted && _levelTimer != null) _level.value = v;
    } finally {
      _readingLevel = false;
    }
  }

  // --- Orb gestures ---

  void _pressDown() {
    if (!_voiceSupported) {
      HapticFeedback.selectionClick();
      return;
    }
    final phase = phaseOf(_c);
    _held = false;
    _holdTimer?.cancel();
    _holdTimer = Timer(kJarvisHoldThreshold, () => _held = true);
    setState(() => _pressed = true);
    HapticFeedback.selectionClick();

    if (!_c.jarvisActive && !_c.jarvisBusy) {
      _pressMode = _PressMode.start;
      _sessionStarted = true;
      _c.beginJarvisHold();
      _c.startJarvisSession(briefing: false);
    } else if (_c.jarvisActive && phase == JarvisPhase.listening) {
      _pressMode = _PressMode.listen;
      _c.beginJarvisHold();
    } else if (_c.jarvisActive && phase == JarvisPhase.speaking) {
      _pressMode = _PressMode.interrupt;
      _c.beginJarvisHold();
    } else {
      _pressMode = _PressMode.none;
    }
  }

  void _pressUp({bool cancelled = false}) {
    if (!_pressed) return;
    _holdTimer?.cancel();
    final held = _held;
    setState(() => _pressed = false);
    switch (_pressMode) {
      case _PressMode.start:
      case _PressMode.interrupt:
        _c.endJarvisHold(submit: held && !cancelled);
        break;
      case _PressMode.listen:
        _c.endJarvisHold(submit: !cancelled);
        break;
      case _PressMode.none:
        break;
    }
    _pressMode = _PressMode.none;
  }

  /// Screen readers send a single activation: treat it as a tap.
  void _semanticTap() {
    _pressDown();
    _pressUp();
  }

  // --- Swipe down to dismiss ---

  void _onDragUpdate(DragUpdateDetails d) {
    if (_pressed) return;
    _dragBack.stop();
    final next = _drag.value + d.delta.dy;
    // Follow the finger down; resist upward pulls.
    _drag.value = next >= 0 ? next : next * 0.2;
  }

  void _onDragEnd(DragEndDetails d) {
    if (_pressed) return;
    final v = d.velocity.pixelsPerSecond.dy;
    if (_drag.value > 110 || v > 700) {
      _close();
    } else {
      _dragFrom = _drag.value;
      _dragBack.forward(from: 0);
    }
  }

  void _close() {
    HapticFeedback.lightImpact();
    Navigator.of(context).maybePop();
  }

  Future<void> _toggleWakeWord() async {
    HapticFeedback.selectionClick();
    final enable = !_c.wakeWordEnabled;
    if (enable) await _c.stopJarvisMode();
    await _c.toggleWakeWord(enable);
  }

  // --- Copy ---

  static String phaseLabel(JarvisPhase p) {
    switch (p) {
      case JarvisPhase.idle:
        return 'Ready';
      case JarvisPhase.listening:
        return 'Listening';
      case JarvisPhase.thinking:
        return 'Thinking';
      case JarvisPhase.speaking:
        return 'Speaking';
    }
  }

  ({String text, bool problem}) _hint(JarvisPhase phase) {
    if (!_voiceSupported) {
      return (
        text: 'Voice runs in the Android app. On this device, type to Duet instead.',
        problem: true,
      );
    }
    switch (phase) {
      case JarvisPhase.listening:
        return (
          text: _c.jarvisHolding ? 'Release to send' : 'Listening. Tap when you’re done.',
          problem: false,
        );
      case JarvisPhase.thinking:
        if (!_c.jarvisActive) return (text: 'Wrapping up…', problem: false);
        final sub = _c.jarvisSubtitle;
        return (text: sub.startsWith('Transcribing') ? sub : 'Working on it…', problem: false);
      case JarvisPhase.speaking:
        return (text: 'Tap to interrupt, or hold to reply', problem: false);
      case JarvisPhase.idle:
        if (_c.wakeWordEnabled) {
          return (
            text: 'Hey Jarvis is on. Say “Hey Jarvis” any time, or tap to talk.',
            problem: false,
          );
        }
        final sub = _c.jarvisSubtitle;
        if (_sessionStarted && sub.startsWith('Microphone')) {
          return (text: 'Allow microphone access, then tap to talk.', problem: true);
        }
        if (_sessionStarted && sub.startsWith('Jarvis error')) {
          return (text: sub, problem: true);
        }
        return (
          text: _sessionStarted
              ? 'Tap to talk again, or hold while you speak.'
              : 'Tap to talk, or hold while you speak.',
          problem: false,
        );
    }
  }

  void _phaseHaptic(JarvisPhase p) {
    switch (p) {
      case JarvisPhase.listening:
        HapticFeedback.mediumImpact();
        break;
      case JarvisPhase.speaking:
        HapticFeedback.lightImpact();
        break;
      case JarvisPhase.thinking:
      case JarvisPhase.idle:
        HapticFeedback.selectionClick();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final phase = phaseOf(_c);
    if (phase != _lastPhase) {
      final hadPhase = _lastPhase != null;
      _lastPhase = phase;
      if (hadPhase) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _lastPhase == phase) _phaseHaptic(phase);
        });
      }
    }

    final mq = MediaQuery.of(context);
    final reduceMotion = mq.disableAnimations;
    final size = mq.size;
    final orbSize = math.min(260.0, math.min(size.width * 0.64, size.height * 0.31));
    final route = ModalRoute.of(context);
    final enter = route?.animation ?? kAlwaysCompleteAnimation;
    final hint = _hint(phase);
    final live = phase == JarvisPhase.listening ? _c.voicePartial : '';

    final scrimIn = CurvedAnimation(
      parent: enter,
      curve: const Interval(0, 0.7, curve: Curves.easeOut),
    );
    final contentIn = CurvedAnimation(
      parent: enter,
      curve: const Interval(0.2, 1, curve: Cubic(0.23, 1, 0.32, 1)),
    );

    Widget orb = JarvisOrb(phase: phase, size: orbSize, level: _level, holding: _c.jarvisHolding);
    if (widget.heroTag != null) {
      orb = HeroMode(
        enabled: !reduceMotion,
        child: Hero(tag: widget.heroTag!, child: orb),
      );
    }

    return Theme(
      data: _overlayTheme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: _onDragUpdate,
            onVerticalDragEnd: _onDragEnd,
            child: ValueListenableBuilder<double>(
              valueListenable: _drag,
              builder: (context, drag, child) {
                final dragFade = (1 - drag.clamp(0.0, 400.0) / 520).clamp(0.0, 1.0);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    FadeTransition(
                      opacity: scrimIn,
                      child: Opacity(
                        opacity: dragFade,
                        child: const ColoredBox(color: Color(0xF209090B)),
                      ),
                    ),
                    Transform.translate(offset: Offset(0, drag), child: child),
                  ],
                );
              },
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      children: [
                        const SizedBox(height: 8),
                        const _DragHandle(),
                        _StatusRow(phase: phase, onClose: _close, reduceMotion: reduceMotion),
                        Expanded(
                          child: _Reveal(
                            animation: contentIn,
                            reduceMotion: reduceMotion,
                            child: _Captions(
                              // While you talk, your words lead as they are heard; until then the
                              // last exchange stays, dimmed
                              heard: live.isEmpty ? _c.jarvisHeard : live,
                              reply: live.isEmpty ? _c.jarvisReply : '',
                              dimmed: phase == JarvisPhase.listening && live.isEmpty,
                              reduceMotion: reduceMotion,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Semantics(
                          button: true,
                          label: 'Jarvis',
                          value: phaseLabel(phase),
                          hint: hint.text,
                          onTap: _semanticTap,
                          excludeSemantics: true,
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (_) => _pressDown(),
                            onPointerUp: (_) => _pressUp(),
                            onPointerCancel: (_) => _pressUp(cancelled: true),
                            child: AnimatedScale(
                              scale: _pressed && !reduceMotion ? 0.96 : 1,
                              duration: const Duration(milliseconds: 160),
                              curve: const Cubic(0.23, 1, 0.32, 1),
                              child: KeyedSubtree(key: const ValueKey('jarvis-orb'), child: orb),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        _Reveal(
                          animation: contentIn,
                          reduceMotion: reduceMotion,
                          child: _Hint(
                            text: hint.text,
                            problem: hint.problem,
                            reduceMotion: reduceMotion,
                          ),
                        ),
                        const SizedBox(height: 18),
                        _Reveal(
                          animation: contentIn,
                          reduceMotion: reduceMotion,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: _WakeWordToggle(
                                    enabled: _c.wakeWordEnabled,
                                    onTap: _toggleWakeWord,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                FilledButton(
                                  key: const ValueKey('jarvis-done'),
                                  onPressed: _close,
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(88, 48),
                                    shape: const StadiumBorder(),
                                    textStyle: Theme.of(context).textTheme.labelLarge
                                        ?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                                  ),
                                  child: const Text('Done'),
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
            ),
          ),
        ),
      ),
    );
  }
}

/// Content rises gently into place after the scrim lands.
class _Reveal extends StatelessWidget {
  final Animation<double> animation;
  final bool reduceMotion;
  final Widget child;

  const _Reveal({required this.animation, required this.reduceMotion, required this.child});

  @override
  Widget build(BuildContext context) {
    if (reduceMotion) return FadeTransition(opacity: animation, child: child);
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) => Opacity(
        opacity: animation.value.clamp(0.0, 1.0),
        child: Transform.translate(offset: Offset(0, 14 * (1 - animation.value)), child: child),
      ),
      child: child,
    );
  }
}

class _DragHandle extends StatelessWidget {
  const _DragHandle();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: OpsColors.inkMutedDark.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  final JarvisPhase phase;
  final VoidCallback onClose;
  final bool reduceMotion;

  const _StatusRow({required this.phase, required this.onClose, required this.reduceMotion});

  @override
  Widget build(BuildContext context) {
    final color = JarvisVoiceColors.forPhase(phase);
    final label = _JarvisOverlayState.phaseLabel(phase);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 8, 0),
      child: Row(
        children: [
          AnimatedContainer(
            duration: Duration(milliseconds: reduceMotion ? 0 : 220),
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                label,
                key: const ValueKey('jarvis-phase-label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: OpsColors.inkDark,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: onClose,
            iconSize: 22,
            color: OpsColors.inkMutedDark,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

/// What you said, small and quiet; what Jarvis says, large and clear.
class _Captions extends StatelessWidget {
  final String heard;
  final String reply;
  final bool dimmed;
  final bool reduceMotion;

  const _Captions({
    required this.heard,
    required this.reply,
    required this.dimmed,
    required this.reduceMotion,
  });

  @override
  Widget build(BuildContext context) {
    final hasHeard = heard.trim().isNotEmpty;
    final hasReply = reply.trim().isNotEmpty;
    final empty = !hasHeard && !hasReply;

    const replyStyle = TextStyle(
      color: OpsColors.inkDark,
      fontSize: 22,
      height: 1.36,
      fontWeight: FontWeight.w400,
      letterSpacing: -0.3,
    );

    const edge = 24.0;
    return LayoutBuilder(
      builder: (context, constraints) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) {
          final f = rect.height <= 0 ? 0.0 : (edge / rect.height).clamp(0.0, 0.5);
          return LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
            stops: [0, f, 1 - f, 1],
          ).createShader(rect);
        },
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: edge),
          child: ConstrainedBox(
            // Short captions sit just above the orb; long ones scroll from the top.
            constraints: BoxConstraints(minHeight: math.max(0, constraints.maxHeight - edge * 2)),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: AnimatedOpacity(
                opacity: dimmed && !empty ? 0.4 : 1,
                duration: Duration(milliseconds: reduceMotion ? 120 : 220),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _CaptionSwap(
                      reduceMotion: reduceMotion,
                      child: hasHeard
                          ? Padding(
                              key: ValueKey('heard:$heard'),
                              padding: const EdgeInsets.only(bottom: 14),
                              child: Text(
                                heard,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: OpsColors.inkMutedDark,
                                  fontSize: 16,
                                  height: 1.4,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(key: ValueKey('heard:none')),
                    ),
                    _CaptionSwap(
                      reduceMotion: reduceMotion,
                      child: empty
                          ? const Text(
                              'What needs attention?',
                              key: ValueKey('reply:greeting'),
                              style: replyStyle,
                            )
                          : Semantics(
                              key: ValueKey('reply:$reply'),
                              liveRegion: true,
                              child: Text(reply, style: replyStyle),
                            ),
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

/// Cross-fades caption text; new text settles up into place.
class _CaptionSwap extends StatelessWidget {
  final Widget child;
  final bool reduceMotion;

  const _CaptionSwap({required this.child, required this.reduceMotion});

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Duration(milliseconds: reduceMotion ? 120 : 260),
      reverseDuration: const Duration(milliseconds: 120),
      switchInCurve: const Cubic(0.23, 1, 0.32, 1),
      switchOutCurve: Curves.easeOut,
      layoutBuilder: (current, previous) =>
          Stack(alignment: Alignment.topLeft, children: [...previous, ?current]),
      transitionBuilder: (child, animation) {
        if (reduceMotion) return FadeTransition(opacity: animation, child: child);
        return FadeTransition(
          opacity: animation,
          child: AnimatedBuilder(
            animation: animation,
            builder: (context, child) =>
                Transform.translate(offset: Offset(0, 8 * (1 - animation.value)), child: child),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _Hint extends StatelessWidget {
  final String text;
  final bool problem;
  final bool reduceMotion;

  const _Hint({required this.text, required this.problem, required this.reduceMotion});

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // Reserve two lines so the orb does not jump when the hint changes.
    final minHeight = scaler.scale(14) * 1.4 * 2;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: AnimatedSwitcher(
          duration: Duration(milliseconds: reduceMotion ? 100 : 180),
          switchInCurve: Curves.ease,
          switchOutCurve: Curves.ease,
          child: Text(
            text,
            key: ValueKey(text),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: problem ? OpsColors.watch : OpsColors.inkMutedDark,
              fontSize: 14,
              height: 1.4,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _WakeWordToggle extends StatelessWidget {
  final bool enabled;
  final VoidCallback onTap;

  const _WakeWordToggle({required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = enabled ? OpsColors.healthy : OpsColors.inkMutedDark;
    return Semantics(
      toggled: enabled,
      button: true,
      label: 'Hey Jarvis wake word',
      excludeSemantics: true,
      child: Material(
        color: enabled ? OpsColors.healthy.withValues(alpha: 0.12) : Colors.transparent,
        shape: StadiumBorder(
          side: BorderSide(
            color: enabled ? OpsColors.healthy.withValues(alpha: 0.45) : OpsColors.borderDark,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('jarvis-wake-toggle'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    enabled ? Icons.hearing_rounded : Icons.hearing_disabled_outlined,
                    size: 17,
                    color: color,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      enabled ? 'Hey Jarvis on' : 'Hey Jarvis off',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: enabled ? OpsColors.healthy : OpsColors.inkDark,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A still, small orb that opens Jarvis. The orb grows out of it into the
/// overlay when [heroTag] is set.
class JarvisOrbGlyph extends StatelessWidget {
  final double size;
  final Object? heroTag;

  const JarvisOrbGlyph({super.key, this.size = 28, this.heroTag});

  @override
  Widget build(BuildContext context) {
    final orb = JarvisOrb(phase: JarvisPhase.idle, size: size, animate: false);
    if (heroTag == null) return orb;
    return Hero(tag: heroTag!, child: orb);
  }
}

/// Full-width entry to Jarvis, for the Radar's Shift Autopilot panel.
class JarvisLaunchTile extends StatelessWidget {
  final AppController controller;
  final bool briefing;
  final String title;
  final String subtitle;
  final Object heroTag;

  const JarvisLaunchTile({
    super.key,
    required this.controller,
    this.briefing = true,
    this.title = 'Talk to Jarvis',
    this.subtitle = 'Speaks your brief, then listens',
    this.heroTag = 'jarvis-orb-launch-tile',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: '$title. $subtitle',
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('jarvis-launch-tile'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => showJarvisOverlay(context, controller, briefing: briefing, heroTag: heroTag),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              JarvisOrbGlyph(size: 44, heroTag: heroTag),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 2),
                    Text(subtitle, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, size: 22, color: theme.textTheme.bodySmall?.color),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact round button that opens Jarvis straight into listening, for the
/// Duet composer.
class JarvisVoiceButton extends StatelessWidget {
  final AppController controller;
  final Object heroTag;

  const JarvisVoiceButton({
    super.key,
    required this.controller,
    this.heroTag = 'jarvis-orb-voice-button',
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Talk to Jarvis',
      child: Semantics(
        button: true,
        label: 'Talk to Jarvis',
        excludeSemantics: true,
        child: InkResponse(
          key: const ValueKey('jarvis-voice-button'),
          radius: 24,
          onTap: () => showJarvisOverlay(context, controller, briefing: false, heroTag: heroTag),
          child: SizedBox.square(
            dimension: 48,
            child: Center(child: JarvisOrbGlyph(size: 34, heroTag: heroTag)),
          ),
        ),
      ),
    );
  }
}
