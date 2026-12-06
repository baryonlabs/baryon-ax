import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'design.dart';

/// What the face shows. The screen decides the mood from the call; levels come from the phone's
/// microphone and speaker (VoiceEngine "level" events), about 15 times a second.
enum FaceMood { idle, listening, thinking, speaking, question, error }

class FaceState {
  const FaceState({this.mood = FaceMood.idle, this.mic = 0, this.voice = 0});
  final FaceMood mood;
  final double mic; // 0..1 how loud the caller is
  final double voice; // 0..1 how loud the secretary is
}

/// What 슬라임 is doing, in a few words: the line under the slime and its TalkBack label.
String moodLabel(FaceMood mood) => switch (mood) {
  FaceMood.idle => '기다리는 중',
  FaceMood.listening => '듣고 있어요',
  FaceMood.thinking => '생각하는 중',
  FaceMood.speaking => '말하는 중',
  FaceMood.question => '대답이 필요해요',
  FaceMood.error => '문제가 생겼어요',
};

/// 슬라임: the blue headset slime of the launcher icon (assets/icon/slime.png), drawn as vectors
/// so it can move. It breathes and blinks while it waits, its ear cups glow teal while it listens,
/// lavender dots circle while it thinks, its mouth follows the voice while it talks, it tilts its
/// head under a yellow ring when it needs an answer and droops, greyed, when something fails.
class FloatingFace extends StatefulWidget {
  const FloatingFace({super.key, required this.state, this.size = 96});

  final FaceState state;
  final double size;

  /// No animation in widget tests (pumpAndSettle would never settle); the pose is the mood's.
  static final bool animated = !Platform.environment.containsKey(
    'FLUTTER_TEST',
  );

  @override
  State<FloatingFace> createState() => _FloatingFaceState();
}

/// Where each feature heads for in a mood; the face eases toward it every frame.
class Pose {
  const Pose({
    this.eye = 1,
    this.smile = 0.6,
    this.brow = 0,
    this.think = 0,
    this.listen = 0,
    this.glow = 0,
    this.ask = 0,
    this.sad = 0,
    this.lookX = 0,
    this.lookY = 0,
  });
  final double eye, smile, brow, think, listen, glow, ask, sad, lookX, lookY;

  static Pose of(FaceMood mood) => switch (mood) {
    FaceMood.idle => const Pose(),
    FaceMood.listening => const Pose(smile: 0.4, listen: 1, lookY: -0.2),
    FaceMood.thinking => const Pose(
      eye: 0.8,
      smile: 0.15,
      think: 1,
      lookX: 0.5,
      lookY: -0.8,
    ),
    FaceMood.speaking => const Pose(smile: 0.5, glow: 1),
    FaceMood.question => const Pose(smile: 0.1, brow: 1, ask: 1, lookX: -0.3),
    FaceMood.error => const Pose(eye: 0.7, smile: -0.7, brow: -1, sad: 1),
  };
}

class _FloatingFaceState extends State<FloatingFace>
    with SingleTickerProviderStateMixin {
  Ticker? ticker;
  Duration last = Duration.zero;
  double time = 0;
  final random = math.Random();

  // Smoothed values, eased toward the mood's pose every frame.
  late Pose pose = Pose.of(widget.state.mood);
  double mouth = 0, listen = 0, blink = 0;
  double nextBlink = 2.5, blinkStart = -1;
  double wanderX = 0, wanderY = 0, nextWander = 3;

  bool get moving => FloatingFace.animated && ticker != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = !FloatingFace.animated || Motion.reduced(context);
    if (still && ticker != null) {
      ticker!.dispose();
      ticker = null;
    } else if (!still && ticker == null) {
      ticker = createTicker(tick)..start();
    }
  }

  @override
  void didUpdateWidget(FloatingFace old) {
    super.didUpdateWidget(old);
    if (!moving) pose = Pose.of(widget.state.mood);
  }

  @override
  void dispose() {
    ticker?.dispose();
    super.dispose();
  }

  void tick(Duration elapsed) {
    final dt = ((elapsed - last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    last = elapsed;
    time += dt;
    final goal = Pose.of(widget.state.mood);
    double ease(double value, double to, double rate) =>
        value + (to - value) * (1 - math.exp(-rate * dt));
    final idle = widget.state.mood == FaceMood.idle;
    pose = Pose(
      eye: ease(pose.eye, goal.eye, 8),
      smile: ease(pose.smile, goal.smile, 6),
      brow: ease(pose.brow, goal.brow, 7),
      think: ease(pose.think, goal.think, 5),
      listen: ease(pose.listen, goal.listen, 6),
      glow: ease(pose.glow, goal.glow, 6),
      ask: ease(pose.ask, goal.ask, 6),
      sad: ease(pose.sad, goal.sad, 4),
      lookX: ease(pose.lookX, idle ? wanderX : goal.lookX, 3),
      lookY: ease(pose.lookY, idle ? wanderY : goal.lookY, 3),
    );
    listen = ease(
      listen,
      widget.state.mood == FaceMood.listening
          ? (widget.state.mic * 6).clamp(0.0, 1.0)
          : 0,
      10,
    );
    // The mouth follows the voice; with no level (typed answers) it chatters gently while speaking.
    var open = (widget.state.voice * 7).clamp(0.0, 1.0);
    if (widget.state.mood == FaceMood.speaking && widget.state.voice == 0) {
      open = 0.35 + 0.3 * math.sin(time * 13) * math.sin(time * 5.3);
    }
    if (widget.state.mood != FaceMood.speaking) open = 0;
    mouth = ease(mouth, open, 18);
    if (time > nextWander) {
      wanderX = random.nextDouble() * 1.2 - 0.6;
      wanderY = random.nextDouble() * 0.6 - 0.3;
      nextWander = time + 2.5 + random.nextDouble() * 3;
    }
    if (time > nextBlink) {
      blinkStart = time;
      nextBlink = time + 2.5 + random.nextDouble() * 4;
    }
    final since = time - blinkStart;
    blink = blinkStart >= 0 && since < 0.16
        ? math.sin(since / 0.16 * math.pi)
        : 0;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final tone = SlimeTone.of(context);
    return Semantics(
      label: '슬라임: ${moodLabel(widget.state.mood)}',
      image: true,
      child: SizedBox.square(
        dimension: widget.size,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: SlimePainter(
              pose: pose,
              time: moving ? time : 0,
              mouth: mouth,
              listenLevel: listen,
              blink: blink,
              tone: tone,
            ),
          ),
        ),
      ),
    );
  }
}

/// The slime itself, in a unit square scaled to the canvas. Proportions follow the launcher icon.
class SlimePainter extends CustomPainter {
  SlimePainter({
    required this.pose,
    required this.tone,
    this.time = 0,
    this.mouth = 0,
    this.listenLevel = 0,
    this.blink = 0,
  });

  final Pose pose;
  final SlimeTone tone;
  final double time, mouth, listenLevel, blink;

  static const top = Color(0xFF9AD3FF);
  static const middle = Color(0xFF4A92F8);
  static const bottom = Color(0xFF2560EA);
  static const ink = Color(0xFF1E2433);
  static const headset = Color(0xFFFFD166);
  static const cheek = Color(0xFFB39DDB);

  Color _grey(Color c) {
    if (pose.sad <= 0) return c;
    final l = (c.r * 0.3 + c.g * 0.59 + c.b * 0.11);
    final g = Color.from(alpha: c.a, red: l, green: l, blue: l * 1.08);
    return Color.lerp(c, g, pose.sad * 0.6)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    canvas.scale(s);
    Offset p(double x, double y) => Offset(x, y);

    // Breathing and bouncing: squash and stretch around the feet.
    final breathe = math.sin(time * 1.6);
    final talk = mouth * 0.04;
    final squash = 0.012 * breathe + talk - pose.sad * 0.03;
    final hop = pose.sad * 0.02; // droops when something fails

    // Glow behind the slime, tinted by what it is doing.
    final glowColor = pose.ask > 0.05
        ? tone.question
        : pose.think > 0.05
        ? tone.thinking
        : pose.listen > 0.05
        ? tone.listening
        : pose.sad > 0.05
        ? tone.error
        : tone.speaking;
    final glow =
        0.25 +
        0.45 *
            math.max(
              pose.glow,
              math.max(pose.listen, math.max(pose.think, pose.ask)),
            );
    canvas.drawCircle(
      p(0.5, 0.56),
      0.42,
      Paint()
        ..shader = RadialGradient(
          colors: [
            glowColor.withValues(alpha: 0.38 * glow),
            glowColor.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: p(0.5, 0.56), radius: 0.42)),
    );

    // Listening: ripples that follow the caller's voice.
    if (pose.listen > 0.02) {
      for (var i = 0; i < 2; i++) {
        final phase = (time * 0.9 + i * 0.5) % 1.0;
        final r = 0.33 + 0.1 * phase + 0.04 * listenLevel;
        canvas.drawCircle(
          p(0.5, 0.56),
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.012 + 0.01 * listenLevel
            ..color = tone.listening.withValues(
              alpha: pose.listen * (1 - phase) * (0.35 + 0.5 * listenLevel),
            ),
        );
      }
    }

    // Shadow on the floor.
    canvas.drawOval(
      Rect.fromCenter(
        center: p(0.5, 0.795),
        width: 0.58 * (1 - squash),
        height: 0.05,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.22),
    );

    canvas.save();
    // Head tilt for a question, squash around the feet.
    canvas.translate(0.5, 0.775 + hop);
    canvas.rotate(-0.09 * pose.ask);
    canvas.scale(1 + squash, 1 - squash);
    canvas.translate(-0.5, -0.775);

    // Body: a dome with flared feet.
    final body = Path()
      ..moveTo(0.23, 0.705)
      ..cubicTo(0.225, 0.47, 0.33, 0.315, 0.5, 0.315)
      ..cubicTo(0.67, 0.315, 0.775, 0.47, 0.77, 0.705)
      ..quadraticBezierTo(0.81, 0.725, 0.808, 0.755)
      ..quadraticBezierTo(0.806, 0.777, 0.785, 0.777)
      ..lineTo(0.215, 0.777)
      ..quadraticBezierTo(0.194, 0.777, 0.192, 0.755)
      ..quadraticBezierTo(0.19, 0.725, 0.23, 0.705)
      ..close();
    canvas.drawPath(
      body,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_grey(top), _grey(middle), _grey(bottom)],
          stops: const [0, 0.55, 1],
        ).createShader(const Rect.fromLTRB(0.19, 0.315, 0.81, 0.777)),
    );
    // Rim light while it talks.
    if (pose.glow > 0.02) {
      canvas.drawPath(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.012
          ..color = Colors.white.withValues(alpha: 0.35 * pose.glow),
      );
    }
    // Shine.
    final shine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: 0.55);
    canvas.drawPath(
      Path()
        ..moveTo(0.34, 0.445)
        ..quadraticBezierTo(0.37, 0.37, 0.455, 0.352),
      shine..strokeWidth = 0.03,
    );
    canvas.drawPath(
      Path()
        ..moveTo(0.27, 0.716)
        ..quadraticBezierTo(0.295, 0.742, 0.325, 0.74),
      shine
        ..strokeWidth = 0.016
        ..color = Colors.white.withValues(alpha: 0.45),
    );

    // Eyes, looking around; a blink closes them.
    final lookX = pose.lookX * 0.018, lookY = pose.lookY * 0.012;
    final open = (pose.eye * (1 - blink)).clamp(0.08, 1.0);
    for (final x in [0.428, 0.572]) {
      final c = p(x + lookX, 0.552 + lookY + pose.sad * 0.01);
      canvas.drawOval(
        Rect.fromCenter(center: c, width: 0.072, height: 0.094 * open),
        Paint()..color = ink,
      );
      if (open > 0.4) {
        canvas.drawCircle(
          c + const Offset(0.012, -0.02),
          0.0135,
          Paint()..color = Colors.white,
        );
        canvas.drawCircle(
          c + const Offset(-0.012, 0.02),
          0.0065,
          Paint()..color = Colors.white.withValues(alpha: 0.8),
        );
      }
    }
    // Brows only when they say something: one up for a question, both down when sad.
    if (pose.brow.abs() > 0.1) {
      final b = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 0.014
        ..color = ink.withValues(alpha: pose.brow.abs().clamp(0, 1));
      if (pose.brow > 0) {
        canvas.drawLine(p(0.545, 0.48), p(0.6, 0.465), b);
      } else {
        canvas.drawLine(p(0.4, 0.49), p(0.455, 0.5), b);
        canvas.drawLine(p(0.545, 0.5), p(0.6, 0.49), b);
      }
    }
    // Cheeks.
    for (final x in [0.371, 0.629]) {
      canvas.drawOval(
        Rect.fromCenter(center: p(x, 0.618), width: 0.064, height: 0.03),
        Paint()..color = _grey(cheek).withValues(alpha: 0.85),
      );
    }
    // Mouth: a smile (or frown) at rest, open with the voice.
    final mouthY = 0.645;
    if (mouth > 0.06) {
      final h = 0.012 + 0.045 * mouth;
      final r = RRect.fromRectAndRadius(
        Rect.fromCenter(center: p(0.5, mouthY + h / 3), width: 0.07, height: h),
        Radius.circular(h / 2),
      );
      canvas.drawRRect(r, Paint()..color = ink);
      canvas.save();
      canvas.clipRRect(r);
      canvas.drawOval(
        Rect.fromCenter(
          center: p(0.5, mouthY + h * 0.85),
          width: 0.05,
          height: h * 0.7,
        ),
        Paint()..color = const Color(0xFFF08A9B),
      );
      canvas.restore();
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(0.472, mouthY)
          ..quadraticBezierTo(0.5, mouthY + 0.03 * pose.smile, 0.528, mouthY),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 0.012
          ..color = ink,
      );
    }

    // Headset: band, ear cups (teal while it listens) and the microphone (glows while it talks).
    final band = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 0.032
      ..color = _grey(headset);
    canvas.drawPath(
      Path()
        ..moveTo(0.27, 0.525)
        ..cubicTo(0.285, 0.405, 0.4, 0.372, 0.5, 0.372)
        ..cubicTo(0.6, 0.372, 0.715, 0.405, 0.73, 0.525),
      band,
    );
    final cupColor = _grey(
      Color.lerp(
        headset,
        tone.listening,
        (pose.listen * (0.5 + 0.5 * listenLevel)).clamp(0, 1),
      )!,
    );
    for (final x in [0.27, 0.73]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: p(x, 0.535), width: 0.062, height: 0.106),
          const Radius.circular(0.028),
        ),
        Paint()..color = cupColor,
      );
    }
    canvas.drawPath(
      Path()
        ..moveTo(0.726, 0.585)
        ..quadraticBezierTo(0.72, 0.68, 0.6, 0.682),
      band..strokeWidth = 0.016,
    );
    if (pose.glow > 0.02 || mouth > 0.06) {
      canvas.drawCircle(
        p(0.587, 0.682),
        0.04,
        Paint()
          ..color = headset.withValues(
            alpha: 0.35 * math.max(pose.glow, mouth),
          ),
      );
    }
    canvas.drawCircle(p(0.587, 0.682), 0.02, Paint()..color = _grey(headset));
    canvas.restore();

    // Thinking: three dots circling above the head.
    if (pose.think > 0.02) {
      for (var i = 0; i < 3; i++) {
        final a = time * 2.4 + i * 2 * math.pi / 3;
        final depth = (math.sin(a) + 1) / 2;
        canvas.drawCircle(
          p(0.5 + 0.2 * math.cos(a), 0.25 + 0.035 * math.sin(a)),
          0.016 + 0.01 * depth,
          Paint()
            ..color = tone.thinking.withValues(
              alpha: pose.think * (0.5 + 0.5 * depth),
            ),
        );
      }
    }
    // A question: a pulsing yellow ring and a little "?" bubble.
    if (pose.ask > 0.02) {
      final pulse = (math.sin(time * 4) + 1) / 2;
      canvas.drawCircle(
        p(0.5, 0.56),
        0.39 + 0.015 * pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.014
          ..color = tone.question.withValues(
            alpha: pose.ask * (0.55 + 0.35 * pulse),
          ),
      );
      canvas.drawCircle(
        p(0.76, 0.3),
        0.055 * pose.ask,
        Paint()..color = headset,
      );
    }
    canvas.restore();
    if (pose.ask > 0.3) {
      // The "?" in real pixels (text does not scale down to a unit square well).
      final q = TextPainter(
        text: TextSpan(
          text: '?',
          style: TextStyle(
            fontFamily: fontFamily,
            fontSize: 0.075 * s * pose.ask,
            fontWeight: FontWeight.w700,
            color: ink,
            height: 1,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final at = Offset(
        (size.width - s) / 2 + 0.76 * s,
        (size.height - s) / 2 + 0.3 * s,
      );
      q.paint(canvas, at - Offset(q.width / 2, q.height / 2));
    }
  }

  @override
  bool shouldRepaint(SlimePainter old) =>
      old.pose != pose ||
      old.time != time ||
      old.mouth != mouth ||
      old.listenLevel != listenLevel ||
      old.blink != blink ||
      old.tone != tone;
}
