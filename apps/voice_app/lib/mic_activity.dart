import 'dart:math' as math;

import 'package:flutter/material.dart';

/// What the microphone is doing right now, as the owner should see it around 슬라임.
///
/// off: the app is not listening (no call, no recording) — nothing is drawn.
/// muted: a call is on but the microphone is switched off.
/// silence: listening, nothing louder than the room.
/// sound: listening and something is heard (not yet recognised as speech).
/// speech: the phone's voice detector hears speech; it is being sent to 슬라임.
enum MicActivity { off, muted, silence, sound, speech }

/// RMS (0..1) above which the room is no longer "silent". Room tone on a phone is ~0.002–0.008.
const double micSoundThreshold = 0.012;

MicActivity micActivityOf({
  required bool listening,
  required bool muted,
  required bool speech,
  required double level,
}) {
  if (muted) return MicActivity.muted;
  if (!listening) return MicActivity.off;
  if (speech) return MicActivity.speech;
  if (level >= micSoundThreshold) return MicActivity.sound;
  return MicActivity.silence;
}

/// RMS 0..1 to a display level 0..1 (square root so quiet voices still move the bars).
double micDisplayLevel(double rms) =>
    (math.sqrt(rms.clamp(0.0, 1.0)) * 2.2).clamp(0.0, 1.0);

String micActivityLabel(MicActivity activity) => switch (activity) {
  MicActivity.off => '마이크 대기',
  MicActivity.muted => '마이크 꺼짐',
  MicActivity.silence => '듣는 중: 조용함',
  MicActivity.sound => '듣는 중: 소리 감지',
  MicActivity.speech => '듣는 중: 말소리 보내는 중',
};

IconData micActivityIcon(MicActivity activity) => switch (activity) {
  MicActivity.off => Icons.mic_none,
  MicActivity.muted => Icons.mic_off,
  MicActivity.silence => Icons.mic_none,
  MicActivity.sound => Icons.mic,
  MicActivity.speech => Icons.record_voice_over,
};

/// Logo B blue slime colours (same family as the face's teal ripples).
class _Ink {
  static const slime = Color(0xFF5CC7DB); // SlimeTone.listening (dark)
  static const speech = Color(0xFFBFF3FF);
  static const quiet = Color(0xFF8FA3C7);
  static const muted = Color(0xFF8A8F9C);
  static const badge = Color(0xE613203C); // the face's navy
}

/// A ring of level ticks around 슬라임 (or the mic button) and, optionally, a small badge with an
/// icon and level bars, so the state reads without colour too. Repaints only when the level or
/// state changes (the phone sends levels ~14 times a second), so it adds no animation loop.
class MicActivityRing extends StatelessWidget {
  const MicActivityRing({
    super.key,
    required this.activity,
    required this.level,
    required this.size,
    this.child,
    this.badge = true,
    this.radius = 0.36,
  });

  final MicActivity activity;

  /// Raw RMS 0..1 from the phone.
  final double level;
  final double size;
  final Widget? child;
  final bool badge;

  /// Ring radius as a share of [size] (the face's sphere is 0.33).
  final double radius;

  @override
  Widget build(BuildContext context) {
    final shown = micDisplayLevel(activity == MicActivity.muted ? 0 : level);
    return Semantics(
      container: true,
      label: activity == MicActivity.off ? null : micActivityLabel(activity),
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            ?child,
            if (activity != MicActivity.off)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    key: ValueKey('mic-ring-${activity.name}'),
                    painter: _RingPainter(activity, shown, radius, badge),
                  ),
                ),
              ),
            if (badge && activity != MicActivity.off)
              Positioned(
                bottom: size * 0.02,
                child: IgnorePointer(
                  child: MicActivityBadge(
                    activity: activity,
                    level: level,
                    height: (size * 0.19).clamp(16.0, 26.0),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Icon + four level bars. The icon and the bar shape (flat dots / moving bars / tall bars)
/// carry the state for people who cannot tell the colours apart.
class MicActivityBadge extends StatelessWidget {
  const MicActivityBadge({
    super.key,
    required this.activity,
    required this.level,
    this.height = 18,
  });

  final MicActivity activity;
  final double level;
  final double height;

  @override
  Widget build(BuildContext context) {
    final color = _color(activity);
    final shown = micDisplayLevel(activity == MicActivity.muted ? 0 : level);
    return ExcludeSemantics(
      child: Container(
        key: Key('mic-badge-${activity.name}'),
        height: height,
        padding: EdgeInsets.symmetric(horizontal: height * 0.3),
        decoration: BoxDecoration(
          color: _Ink.badge,
          borderRadius: BorderRadius.circular(height / 2),
          border: Border.all(color: color.withValues(alpha: 0.6), width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(micActivityIcon(activity), size: height * 0.68, color: color),
            SizedBox(width: height * 0.15),
            SizedBox(
              width: height * 1.1,
              height: height * 0.6,
              child: CustomPaint(painter: _BarsPainter(activity, shown, color)),
            ),
          ],
        ),
      ),
    );
  }
}

Color _color(MicActivity activity) => switch (activity) {
  MicActivity.off || MicActivity.muted => _Ink.muted,
  MicActivity.silence => _Ink.quiet,
  MicActivity.sound => _Ink.slime,
  MicActivity.speech => _Ink.speech,
};

class _RingPainter extends CustomPainter {
  _RingPainter(this.activity, this.level, this.radius, this.badge);

  final MicActivity activity;
  final double level; // display level 0..1
  final double radius;
  final bool badge; // leave the bottom of the ring free for the badge

  static const ticks = 28;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide * radius;
    final unit = size.shortestSide / 96;
    final color = _color(activity);

    if (activity == MicActivity.muted) {
      // Dashed grey ring: the mic is off (the badge shows the crossed-out mic).
      final dash = Paint()
        ..color = color.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 * unit
        ..strokeCap = StrokeCap.round;
      const dashes = 16;
      for (var i = 0; i < dashes; i++) {
        final start = i / dashes * 2 * math.pi;
        canvas.drawArc(
          Rect.fromCircle(center: c, radius: r),
          start,
          math.pi / dashes,
          false,
          dash,
        );
      }
      return;
    }

    if (activity == MicActivity.speech) {
      // Solid bright ring and an outer halo that follows the voice.
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = color.withValues(alpha: 0.9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5 * unit,
      );
      canvas.drawCircle(
        c,
        r + (4 + 8 * level) * unit,
        Paint()
          ..color = color.withValues(alpha: 0.25 + 0.35 * level)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 * unit,
      );
    }

    // Radial ticks: dots when quiet, short-to-long bars that follow the level when sound is heard.
    final tick = Paint()
      ..color = color.withValues(
        alpha: activity == MicActivity.silence ? 0.45 : 0.95,
      )
      ..strokeWidth = (activity == MicActivity.silence ? 2 : 2.4) * unit
      ..strokeCap = StrokeCap.round;
    final inner = r + (activity == MicActivity.speech ? 4 : 2) * unit;
    final reach = activity == MicActivity.silence ? 0.0 : (2 + 12 * level);
    for (var i = 0; i < ticks; i++) {
      final angle = i / ticks * 2 * math.pi - math.pi / 2;
      if (badge && (angle - math.pi / 2).abs() < math.pi / 5) continue;
      // A little variation around the ring so it looks like a voice, not a gauge.
      final wobble = 0.55 + 0.45 * math.sin(i * 1.7 + level * 23).abs();
      final length = reach * wobble * unit;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final a = c + dir * inner;
      if (length < 0.5) {
        canvas.drawCircle(a, tick.strokeWidth / 2, tick);
      } else {
        canvas.drawLine(a, c + dir * (inner + length), tick);
      }
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.activity != activity ||
      old.level != level ||
      old.radius != radius ||
      old.badge != badge;
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.activity, this.level, this.color);

  final MicActivity activity;
  final double level;
  final Color color;

  static const shape = [0.55, 1.0, 0.8, 0.45];

  @override
  void paint(Canvas canvas, Size size) {
    final gap = size.width / (shape.length * 2 - 1);
    final paint = Paint()
      ..color = color
      ..strokeWidth = gap
      ..strokeCap = StrokeCap.round;
    final base = size.height - gap / 2;
    for (var i = 0; i < shape.length; i++) {
      final x = gap / 2 + i * gap * 2;
      final quiet =
          activity == MicActivity.silence || activity == MicActivity.muted;
      final h = quiet
          ? 0.0
          : (size.height - gap) *
                (activity == MicActivity.speech
                    ? math.max(0.5, level)
                    : level) *
                shape[i];
      canvas.drawLine(Offset(x, base), Offset(x, base - h), paint);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.activity != activity || old.level != level || old.color != color;
}
