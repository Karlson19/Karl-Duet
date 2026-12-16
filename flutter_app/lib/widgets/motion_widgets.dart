import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/ops_theme.dart';

enum AgentMood { calm, thinking, urgent, paused }

/// Minimalist Swiss/Claude geometric emblem rendered cleanly at 60fps.
/// Replaces blurry neon plasma orbs with crisp concentric reticle lines and a sculpted terracotta spark.
class AgentOrb extends StatefulWidget {
  final AgentMood mood;
  final double size;

  const AgentOrb({
    super.key,
    required this.mood,
    this.size = 48,
  });

  @override
  State<AgentOrb> createState() => _AgentOrbState();
}

class _AgentOrbState extends State<AgentOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 10),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Color _accentColor() {
    switch (widget.mood) {
      case AgentMood.urgent:
        return OpsColors.actNow;
      case AgentMood.thinking:
        return OpsColors.accent;
      case AgentMood.paused:
        return OpsColors.fyi;
      case AgentMood.calm:
        return OpsColors.accent;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = _accentColor();
    final speed = widget.mood == AgentMood.thinking
        ? 3.0
        : widget.mood == AgentMood.urgent
            ? 2.0
            : widget.mood == AgentMood.paused
                ? 0.0
                : 0.8;

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, _) => CustomPaint(
          painter: _PrecisionMarkPainter(
            phase: _ctrl.value * math.pi * 2 * speed,
            accent: accent,
            ringBase: isDark ? OpsColors.borderDark : OpsColors.borderLight,
            surface: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
            urgent: widget.mood == AgentMood.urgent,
            thinking: widget.mood == AgentMood.thinking,
          ),
        ),
      ),
    );
  }
}

class _PrecisionMarkPainter extends CustomPainter {
  final double phase;
  final Color accent;
  final Color ringBase;
  final Color surface;
  final bool urgent;
  final bool thinking;

  _PrecisionMarkPainter({
    required this.phase,
    required this.accent,
    required this.ringBase,
    required this.surface,
    required this.urgent,
    required this.thinking,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide * 0.45;

    // Crisp matte disk
    canvas.drawCircle(c, r, Paint()..color = surface);

    // Subtle precision hairline ring
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = urgent ? accent.withValues(alpha: 0.55) : ringBase,
    );

    // Sweeping active telemetry arc (clean, zero blur)
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.shortestSide * 0.045).clamp(1.2, 2.4)
      ..strokeCap = StrokeCap.round
      ..color = accent.withValues(alpha: thinking || urgent ? 0.95 : 0.72);
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r),
      phase - math.pi / 2,
      thinking ? math.pi * 0.75 : math.pi * 0.48,
      false,
      arcPaint,
    );

    // Sculpted 4-point editorial spark at center
    final sr = size.shortestSide * (0.20 + (urgent ? 0.03 * math.sin(phase * 3).abs() : 0));
    final ir = sr * 0.28;
    final path = Path()
      ..moveTo(c.dx, c.dy - sr)
      ..quadraticBezierTo(c.dx + ir * 0.4, c.dy - ir * 0.4, c.dx + sr, c.dy)
      ..quadraticBezierTo(c.dx + ir * 0.4, c.dy + ir * 0.4, c.dx, c.dy + sr)
      ..quadraticBezierTo(c.dx - ir * 0.4, c.dy + ir * 0.4, c.dx - sr, c.dy)
      ..quadraticBezierTo(c.dx - ir * 0.4, c.dy - ir * 0.4, c.dx, c.dy - sr)
      ..close();
    canvas.drawPath(path, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(covariant _PrecisionMarkPainter old) =>
      old.phase != phase || old.accent != accent || old.urgent != urgent;
}

/// Matte precision canvas backdrop — eliminates distracting blurry neon aurora blobs.
/// Shows only a crisp 2px top alert hairline when an urgent VIP countdown is ticking.
class AuroraMeshBackground extends StatelessWidget {
  final Widget child;
  final bool urgentGlow;

  const AuroraMeshBackground({
    super.key,
    required this.child,
    this.urgentGlow = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        children: [
          if (urgentGlow)
            Container(
              height: 2,
              width: double.infinity,
              color: OpsColors.actNow,
            ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Architectural matte panel with crisp 1px hairline border and optional left semantic rail.
/// Preserves the GlassCard symbol name across screens while delivering flat Swiss precision.
class GlassCard extends StatelessWidget {
  final Widget child;
  final Color? accentBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final double borderRadius;

  const GlassCard({
    super.key,
    required this.child,
    this.accentBorder,
    this.padding = const EdgeInsets.all(15),
    this.onTap,
    this.borderRadius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;
    final border = isDark ? OpsColors.borderDark : OpsColors.borderLight;

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: accentBorder != null ? accentBorder!.withValues(alpha: 0.42) : border,
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(borderRadius),
          onTap: onTap,
          child: accentBorder != null
              ? IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(width: 3, color: accentBorder),
                      Expanded(child: Padding(padding: padding, child: child)),
                    ],
                  ),
                )
              : Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Smoothly rolling tabular monospace integer counter for telemetry tiles.
class AnimatedMetricCounter extends StatelessWidget {
  final int value;
  final TextStyle? style;

  const AnimatedMetricCounter({super.key, required this.value, this.style});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<int>(
      tween: IntTween(begin: 0, end: value),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => Text(
        '$v',
        style: (style ?? Theme.of(context).textTheme.headlineMedium)?.copyWith(
          fontFamily: 'monospace',
          fontWeight: FontWeight.w700,
          letterSpacing: -1.0,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// Subtle fast slide-up + fade entrance for cards and lists.
class StaggeredReveal extends StatefulWidget {
  final Widget child;
  final int index;

  const StaggeredReveal({super.key, required this.child, this.index = 0});

  @override
  State<StaggeredReveal> createState() => _StaggeredRevealState();
}

class _StaggeredRevealState extends State<StaggeredReveal> with SingleTickerProviderStateMixin {
  Timer? _delayTimer;
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final Animation<double> _opacity = CurvedAnimation(parent: _ac, curve: Curves.easeOut);
  late final Animation<Offset> _offset = Tween<Offset>(
    begin: const Offset(0, 0.04),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _ac, curve: Curves.easeOutCubic));

  @override
  void initState() {
    super.initState();
    final delayMs = (widget.index * 30).clamp(0, 150);
    if (delayMs == 0) {
      _ac.forward();
    } else {
      _delayTimer = Timer(Duration(milliseconds: delayMs), () {
        if (mounted) _ac.forward();
      });
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _offset, child: widget.child),
    );
  }
}
