import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../theme/ops_theme.dart';

/// What Jarvis is doing right now, as the orb shows it.
enum JarvisPhase { idle, listening, thinking, speaking }

/// Maps the controller's string phase ('idle' | 'listening' | 'thinking' |
/// 'speaking') onto [JarvisPhase].
JarvisPhase jarvisPhaseFromString(String phase) {
  switch (phase) {
    case 'listening':
      return JarvisPhase.listening;
    case 'thinking':
      return JarvisPhase.thinking;
    case 'speaking':
      return JarvisPhase.speaking;
    default:
      return JarvisPhase.idle;
  }
}

/// The two voices of the duet. Your voice is the steel blue the app already
/// uses for people; Jarvis speaks in the Karl Duet terracotta.
class JarvisVoiceColors {
  static const Color you = OpsColors.human;
  static const Color jarvis = OpsColors.accent;
  static final Color both = Color.lerp(you, jarvis, 0.5)!;

  static Color forPhase(JarvisPhase phase) {
    switch (phase) {
      case JarvisPhase.listening:
        return you;
      case JarvisPhase.thinking:
        return both;
      case JarvisPhase.speaking:
        return jarvis;
      case JarvisPhase.idle:
        return OpsColors.inkMutedDark;
    }
  }
}

/// A living orb made of two voices.
///
/// Idle: both voices rest together and breathe slowly.
/// Listening: your (blue) voice swells and ripples with the microphone level.
/// Thinking: the two voices orbit each other.
/// Speaking: Jarvis's (terracotta) voice leads with a syllabic pulse.
///
/// Phase changes morph rather than cut. With [animate] off, or when the
/// platform asks for reduced motion, the orb holds still and only its colour
/// and glow cross-fade between phases.
class JarvisOrb extends StatefulWidget {
  final JarvisPhase phase;
  final double size;

  /// Live microphone level, 0..1. Only read while listening.
  final ValueListenable<double>? level;

  /// Whether the user is pressing and holding to talk.
  final bool holding;

  /// Continuous motion. Off for small static glyphs such as launch buttons.
  final bool animate;

  const JarvisOrb({
    super.key,
    required this.phase,
    this.size = 220,
    this.level,
    this.holding = false,
    this.animate = true,
  });

  @override
  State<JarvisOrb> createState() => _JarvisOrbState();
}

class _JarvisOrbState extends State<JarvisOrb> with SingleTickerProviderStateMixin {
  late final JarvisOrbFrame _frame = JarvisOrbFrame(widget.phase);
  late final Ticker _ticker = createTicker(_onTick);
  Duration _last = Duration.zero;
  bool _reduceMotion = false;

  bool get _continuous => widget.animate && !_reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant JarvisOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase != widget.phase ||
        oldWidget.holding != widget.holding ||
        oldWidget.animate != widget.animate) {
      _frame.target = widget.phase;
      _frame.holding = widget.holding;
      _syncTicker();
    }
    if (oldWidget.level != widget.level) {
      oldWidget.level?.removeListener(_onLevel);
      widget.level?.addListener(_onLevel);
    }
  }

  @override
  void initState() {
    super.initState();
    _frame.holding = widget.holding;
    widget.level?.addListener(_onLevel);
  }

  void _onLevel() {
    _frame.targetLevel = (widget.level?.value ?? 0).clamp(0.0, 1.0);
    _syncTicker();
  }

  void _syncTicker() {
    _frame.motion = _continuous;
    final needsTicks = _continuous || !_frame.settled;
    if (needsTicks && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!needsTicks && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final dt = _last == Duration.zero
        ? 1 / 60
        : ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    _frame.advance(dt, moving: _continuous);
    if (!_continuous && _frame.settled) _ticker.stop();
  }

  @override
  void dispose() {
    widget.level?.removeListener(_onLevel);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(painter: JarvisOrbPainter(_frame)),
      ),
    );
  }
}

/// Mutable per-frame state of the orb. Repaints its painter without
/// rebuilding any widgets.
class JarvisOrbFrame extends ChangeNotifier {
  JarvisOrbFrame(JarvisPhase initial) : target = initial {
    _weights[initial.index] = 1;
  }

  JarvisPhase target;
  bool holding = false;

  /// False under reduced motion: the voice level then lights the glow only.
  bool motion = true;
  double targetLevel = 0;

  /// Seconds of animated time. Frozen when motion is off.
  double t = 1.7;

  /// Accumulated orbit angle of the two voices.
  double swirl = 0.6;

  /// Smoothed microphone level, 0..1.
  double level = 0;

  final List<double> _weights = [0, 0, 0, 0];

  double weight(JarvisPhase p) => _weights[p.index];

  bool get settled {
    for (var i = 0; i < _weights.length; i++) {
      final goal = i == target.index ? 1.0 : 0.0;
      if ((_weights[i] - goal).abs() > 0.002) return false;
    }
    return (level - (target == JarvisPhase.listening ? targetLevel : 0)).abs() < 0.002;
  }

  void advance(double dt, {required bool moving}) {
    // Phase morph: critically damped approach, ~240ms to settle.
    final k = 1 - math.exp(-dt / 0.085);
    for (var i = 0; i < _weights.length; i++) {
      final goal = i == target.index ? 1.0 : 0.0;
      _weights[i] += (goal - _weights[i]) * k;
    }

    // Voice level: fast attack, slower release, like a VU meter.
    final goalLevel = target == JarvisPhase.listening ? targetLevel : 0.0;
    final tau = goalLevel > level ? 0.045 : 0.18;
    level += (goalLevel - level) * (1 - math.exp(-dt / tau));

    if (moving) {
      t += dt;
      final wThink = weight(JarvisPhase.thinking);
      swirl += dt * (0.28 + 2.6 * wThink);
    }
    notifyListeners();
  }
}

class JarvisOrbPainter extends CustomPainter {
  JarvisOrbPainter(this.frame) : super(repaint: frame);

  final JarvisOrbFrame frame;

  static const _tau = math.pi * 2;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame;
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final r = s * 0.29;
    final t = f.t;

    final wI = f.weight(JarvisPhase.idle);
    final wL = f.weight(JarvisPhase.listening);
    final wT = f.weight(JarvisPhase.thinking);
    final wS = f.weight(JarvisPhase.speaking);
    final level = f.level;
    final hold = f.holding ? 1.0 : 0.0;

    // Rhythms.
    final breath = math.sin(t * _tau / 4.2);
    final listenBreath = math.sin(t * _tau / 2.4);
    final syllable =
        (0.55 * math.sin(t * _tau * 3.1) + 0.45 * math.sin(t * _tau * 4.7 + 1.3)) *
        (0.6 + 0.4 * math.sin(t * _tau * 0.62));
    final pulse = syllable.clamp(-1.0, 1.0) * 0.5 + 0.5; // 0..1

    // How much each voice leads.
    final scaleYou =
        wI * (0.9 + 0.03 * breath) +
        wL * (1.0 + 0.04 * listenBreath + (f.motion ? 0.34 : 0.0) * level + 0.05 * hold) +
        wT * 0.74 +
        wS * 0.62;
    final scaleJarvis =
        wI * (0.9 + 0.03 * breath) + wL * 0.6 + wT * 0.74 + wS * (0.96 + 0.13 * pulse);
    final alphaYou = wI * 0.42 + wL * 1.0 + wT * 0.9 + wS * 0.38;
    final alphaJarvis = wI * 0.85 + wL * 0.38 + wT * 0.9 + wS * 1.0;
    final energy = wI * 0.45 + wL * (0.7 + 0.3 * level) + wT * 0.8 + wS * (0.8 + 0.2 * pulse);

    // Positions: resting slightly apart so the overlap reads as two voices;
    // orbiting each other while thinking.
    final orbit = r * (0.08 + 0.26 * wT + 0.02 * wI);
    final dir = Offset(math.cos(f.swirl), math.sin(f.swirl));
    final posYou = c + dir * orbit;
    final posJarvis = c - dir * orbit;

    // Organic wobble.
    final wobYou =
        0.022 * wI + (0.035 + (f.motion ? 0.13 : 0.0) * level) * wL + 0.05 * wT + 0.018 * wS;
    final wobJarvis = 0.022 * wI + 0.02 * wL + 0.05 * wT + (0.03 + 0.05 * pulse) * wS;

    // 1. Light spill around the orb, tinted by whoever holds the floor.
    final youLead = wL + 0.5 * wT;
    final jarvisLead = wS + wI + 0.5 * wT;
    final lead = Color.lerp(
      JarvisVoiceColors.you,
      JarvisVoiceColors.jarvis,
      jarvisLead / (youLead + jarvisLead + 1e-6),
    )!;
    final haloR = r * 2.05;
    // Isolate the additive mixing so the orb glows the same on any background.
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawCircle(
      c,
      haloR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            lead.withValues(alpha: 0.34 * energy),
            lead.withValues(alpha: 0.12 * energy),
            lead.withValues(alpha: 0),
          ],
          stops: const [0, 0.42, 1],
        ).createShader(Rect.fromCircle(center: c, radius: haloR)),
    );

    // 2. The two voices, mixed additively so their overlap glows brighter.
    _drawVoice(
      canvas,
      center: posJarvis,
      radius: r * scaleJarvis,
      wobble: wobJarvis,
      t: t,
      seed: 2.1,
      color: JarvisVoiceColors.jarvis,
      alpha: alphaJarvis,
    );
    _drawVoice(
      canvas,
      center: posYou,
      radius: r * scaleYou,
      wobble: wobYou,
      t: t * 1.12,
      seed: 0.4,
      color: JarvisVoiceColors.you,
      alpha: alphaYou,
    );

    // 3. The Karl Duet spark at the heart: turns while thinking, beats while speaking.
    final sparkR = r * (0.30 + 0.07 * pulse * wS - 0.08 * wL + 0.02 * breath * wI);
    final sparkAlpha = 0.9 * (wI + wT + wS) + 0.45 * wL;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(f.swirl * 0.6 * wT + 0.08 * math.sin(t * 0.7));
    canvas.drawPath(
      _sparkPath(sparkR),
      Paint()
        ..blendMode = BlendMode.plus
        ..color = OpsColors.inkDark.withValues(alpha: sparkAlpha.clamp(0.0, 1.0) * 0.85),
    );
    canvas.restore();
    canvas.restore();
  }

  void _drawVoice(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required double wobble,
    required double t,
    required double seed,
    required Color color,
    required double alpha,
  }) {
    if (alpha <= 0.01 || radius <= 0.5) return;
    final bright = Color.lerp(color, Colors.white, 0.18)!;
    final pale = Color.lerp(color, Colors.white, 0.5)!;

    // Wide, soft light around the voice.
    final glowR = radius * 1.5;
    canvas.drawPath(
      _blobPath(center, radius * 1.38, wobble * 1.3, t * 0.8, seed + 1.1),
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: 0.30 * alpha),
            color.withValues(alpha: 0),
          ],
          stops: const [0.35, 1],
        ).createShader(Rect.fromCircle(center: center, radius: glowR)),
    );

    // Translucent body: luminous centre, soft edge.
    final bodyR = radius * 1.08;
    canvas.drawPath(
      _blobPath(center, radius, wobble, t, seed),
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: [
            bright.withValues(alpha: 0.62 * alpha),
            color.withValues(alpha: 0.46 * alpha),
            color.withValues(alpha: 0.10 * alpha),
          ],
          stops: const [0, 0.62, 1],
        ).createShader(Rect.fromCircle(center: center, radius: bodyR)),
    );

    // A current inside the voice that drifts on its own, so the light
    // looks fluid rather than solid.
    final drift = Offset(math.cos(t * 0.9 + seed), math.sin(t * 1.15 + seed * 2)) * (radius * 0.16);
    final innerC = center + drift;
    final innerR = radius * 0.62;
    canvas.drawPath(
      _blobPath(innerC, innerR, wobble * 1.6 + 0.04, t * 1.4, seed + 3.3),
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: [
            pale.withValues(alpha: 0.42 * alpha),
            pale.withValues(alpha: 0),
          ],
          stops: const [0, 1],
        ).createShader(Rect.fromCircle(center: innerC, radius: innerR * 1.1)),
    );
  }

  static Path _blobPath(Offset c, double r, double wobble, double t, double seed) {
    const n = 64;
    final pts = List<Offset>.generate(n, (i) {
      final a = i / n * _tau;
      final d =
          1 +
          wobble *
              (0.55 * math.sin(2 * a + t * 1.3 + seed) +
                  0.30 * math.sin(3 * a - t * 1.9 + seed * 1.7) +
                  0.15 * math.sin(5 * a + t * 2.7 + seed * 0.6));
      return c + Offset(math.cos(a), math.sin(a)) * (r * d);
    });
    // Quadratic curves through midpoints give a smooth closed outline.
    final path = Path();
    final first = Offset.lerp(pts[n - 1], pts[0], 0.5)!;
    path.moveTo(first.dx, first.dy);
    for (var i = 0; i < n; i++) {
      final p = pts[i];
      final next = pts[(i + 1) % n];
      final mid = Offset.lerp(p, next, 0.5)!;
      path.quadraticBezierTo(p.dx, p.dy, mid.dx, mid.dy);
    }
    path.close();
    return path;
  }

  static Path _sparkPath(double sr) {
    final ir = sr * 0.28;
    return Path()
      ..moveTo(0, -sr)
      ..quadraticBezierTo(ir * 0.4, -ir * 0.4, sr, 0)
      ..quadraticBezierTo(ir * 0.4, ir * 0.4, 0, sr)
      ..quadraticBezierTo(-ir * 0.4, ir * 0.4, -sr, 0)
      ..quadraticBezierTo(-ir * 0.4, -ir * 0.4, 0, -sr)
      ..close();
  }

  @override
  bool shouldRepaint(covariant JarvisOrbPainter oldDelegate) => oldDelegate.frame != frame;
}
