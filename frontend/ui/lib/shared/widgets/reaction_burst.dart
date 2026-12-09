// Instagram-style "super" reactions for every emoji, not only the heart.
//
// The emoji rises from where it was tapped to the middle of the screen with
// an elastic pop and a little wobble, a soft ring ripples out, copies of the
// emoji burst outwards and drift down, a few more float up from the bottom,
// then the big one lifts and fades. Everything is driven by one
// AnimationController, so it costs one rebuild per frame.
//
//   playReactionBurst(context, '😂');                  // full-screen burst
//   playReactionBurst(context, '🔥', from: tapPoint);  // rises from the tap
//   playReactionBurst(context, '👏', small: true, from: tapPoint); // sparkle
//
// ReactionBurst is also a plain widget (fill a Stack with it).

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Plays a reaction burst over everything (root overlay). [from] is a global
/// position (the tapped emoji); the burst rises from the bottom middle when
/// it is null. [small] is a quick sparkle around [from] for emoji rows that
/// insert text rather than react.
void playReactionBurst(BuildContext context, String emoji, {Offset? from, bool small = false}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null || emoji.isEmpty) return;
  small ? HapticFeedback.selectionClick() : HapticFeedback.mediumImpact();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned.fill(
      child: ReactionBurst(
        emoji: emoji,
        from: from,
        small: small,
        onDone: () {
          if (entry.mounted) entry.remove();
        },
      ),
    ),
  );
  overlay.insert(entry);
}

/// The burst itself. Fills its parent; ignores touches.
class ReactionBurst extends StatefulWidget {
  const ReactionBurst({required this.emoji, this.from, this.small = false, this.onDone, super.key});

  final String emoji;

  /// Where it starts, in global coordinates (null: bottom middle).
  final Offset? from;
  final bool small;
  final VoidCallback? onDone;

  @override
  State<ReactionBurst> createState() => _ReactionBurstState();
}

class _Particle {
  _Particle(math.Random r, int i, int n, {required bool small})
      : angle = (i / n) * math.pi * 2 + (r.nextDouble() - .5) * .5,
        reach = small ? 38 + r.nextDouble() * 34 : .22 + r.nextDouble() * .2,
        size = small ? 13 + r.nextDouble() * 8 : 22 + r.nextDouble() * 22,
        spin = (r.nextDouble() - .5) * 2.4,
        delay = r.nextDouble() * (small ? .08 : .12),
        fall = small ? 10 + r.nextDouble() * 12 : 40 + r.nextDouble() * 70;
  final double angle, reach, size, spin, delay, fall;
}

class _Floater {
  _Floater(math.Random r)
      : x = r.nextDouble() * 2 - 1,
        delay = .15 + r.nextDouble() * .4,
        size = 18 + r.nextDouble() * 18,
        sway = (r.nextDouble() - .5) * 50;
  final double x, delay, size, sway;
}

class _ReactionBurstState extends State<ReactionBurst> with SingleTickerProviderStateMixin {
  late final AnimationController t;
  final _rng = math.Random();
  late final List<_Particle> parts;
  late final List<_Floater> floaters;

  @override
  void initState() {
    super.initState();
    final n = widget.small ? 7 : 16;
    parts = [for (var i = 0; i < n; i++) _Particle(_rng, i, n, small: widget.small)];
    floaters = widget.small ? const [] : [for (var i = 0; i < 9; i++) _Floater(_rng)];
    t = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.small ? 650 : 1750),
    );
    t.forward().whenComplete(() => widget.onDone?.call());
  }

  @override
  void dispose() {
    t.dispose();
    super.dispose();
  }

  Widget _emoji(double size) => Text(
        widget.emoji,
        textScaler: TextScaler.noScaling,
        style: TextStyle(fontSize: size, height: 1, decoration: TextDecoration.none),
      );

  @override
  Widget build(BuildContext context) {
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return IgnorePointer(
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth, h = box.maxHeight;
        final origin = () {
          final f = widget.from;
          if (f == null) return Offset(w / 2, h * .88);
          final rb = context.findRenderObject() as RenderBox?;
          return rb == null || !rb.hasSize ? f : rb.globalToLocal(f);
        }();
        return AnimatedBuilder(
          animation: t,
          builder: (context, _) => widget.small
              ? _sparkle(origin)
              : calm
                  ? _calm(w, h)
                  : _full(w, h, origin),
        );
      }),
    );
  }

  /// Reduced motion: a gentle fade and pop in the middle.
  Widget _calm(double w, double h) {
    final v = t.value;
    final o = v < .2 ? v / .2 : (v > .8 ? (1 - v) / .2 : 1.0);
    return Center(child: Opacity(opacity: o.clamp(0.0, 1.0), child: _emoji(96)));
  }

  /// A quick sparkle of small copies around the tap.
  Widget _sparkle(Offset o) {
    final v = t.value;
    return Stack(clipBehavior: Clip.none, children: [
      for (final p in parts)
        () {
          final q = ((v - p.delay) / (1 - p.delay)).clamp(0.0, 1.0);
          final d = p.reach * Curves.easeOutCubic.transform(q);
          final x = o.dx + math.cos(p.angle) * d;
          final y = o.dy + math.sin(p.angle) * d + p.fall * q * q;
          return Positioned(
            left: x - p.size / 2,
            top: y - p.size / 2,
            child: Opacity(
              opacity: (1 - q).clamp(0.0, 1.0),
              child: Transform.scale(scale: .4 + .6 * math.sin(q * math.pi), child: _emoji(p.size)),
            ),
          );
        }(),
    ]);
  }

  Widget _full(double w, double h, Offset origin) {
    final v = t.value;
    final centre = Offset(w / 2, h * .44);
    final unit = math.min(w, h);

    // Main emoji: rise along a gentle curve, elastic pop, wobble, then lift.
    final rise = Curves.easeOutCubic.transform((v / .32).clamp(0.0, 1.0));
    final pop = Curves.elasticOut.transform((v / .5).clamp(0.0, 1.0));
    final lift = Curves.easeInCubic.transform(((v - .72) / .28).clamp(0.0, 1.0));
    final control = Offset((origin.dx + centre.dx) / 2 + (origin.dx < w / 2 ? -40 : 40), (origin.dy + centre.dy) / 2);
    Offset bez(double s) {
      final a = Offset.lerp(origin, control, s)!, b = Offset.lerp(control, centre, s)!;
      return Offset.lerp(a, b, s)!;
    }

    final pos = bez(rise) - Offset(0, 46 * lift);
    final mainSize = 128.0;
    final scale = (.32 + .68 * pop) * (1 + .12 * lift);
    final wobble = math.sin(v * math.pi * 7) * .22 * (1 - (v / .6).clamp(0.0, 1.0));
    final mainOpacity = (1 - lift).clamp(0.0, 1.0);

    // Ring: one soft ripple when the emoji arrives.
    final ring = ((v - .16) / .42).clamp(0.0, 1.0);
    final burstAt = .2;

    return Stack(clipBehavior: Clip.none, children: [
      if (ring > 0 && ring < 1)
        Positioned(
          left: centre.dx - unit * .42 * Curves.easeOutCubic.transform(ring),
          top: centre.dy - unit * .42 * Curves.easeOutCubic.transform(ring),
          child: Container(
            width: unit * .84 * Curves.easeOutCubic.transform(ring),
            height: unit * .84 * Curves.easeOutCubic.transform(ring),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                  color: Colors.white.withValues(alpha: .55 * (1 - ring)), width: 6 * (1 - ring) + 1),
            ),
          ),
        ),
      // Floaters drift up from the bottom.
      for (final f in floaters)
        () {
          final q = ((v - f.delay) / (1 - f.delay)).clamp(0.0, 1.0);
          if (q <= 0) return const SizedBox.shrink();
          final x = w / 2 + f.x * w * .4 + math.sin(q * math.pi * 2) * f.sway / 2;
          final y = h * (.95 - .6 * Curves.easeOutCubic.transform(q));
          return Positioned(
            left: x - f.size / 2,
            top: y,
            child: Opacity(
              opacity: (q < .15 ? q / .15 : 1 - q).clamp(0.0, 1.0),
              child: Transform.rotate(angle: f.sway / 180 * q, child: _emoji(f.size * (.7 + .3 * q))),
            ),
          );
        }(),
      // Burst: copies fly out of the main emoji and fall away.
      for (final p in parts)
        () {
          final q = ((v - burstAt - p.delay) / (.75 - p.delay)).clamp(0.0, 1.0);
          if (q <= 0) return const SizedBox.shrink();
          final d = unit * p.reach * Curves.easeOutQuart.transform(q);
          final x = centre.dx + math.cos(p.angle) * d;
          final y = centre.dy + math.sin(p.angle) * d + p.fall * q * q;
          return Positioned(
            left: x - p.size / 2,
            top: y - p.size / 2,
            child: Opacity(
              opacity: (q < .7 ? 1.0 : (1 - q) / .3).clamp(0.0, 1.0),
              child: Transform.rotate(
                angle: p.spin * q,
                child: Transform.scale(scale: .35 + .65 * Curves.easeOutBack.transform(math.min(1.0, q * 2.2)), child: _emoji(p.size)),
              ),
            ),
          );
        }(),
      Positioned(
        left: pos.dx - mainSize / 2,
        top: pos.dy - mainSize / 2,
        child: Opacity(
          opacity: mainOpacity,
          child: Transform.rotate(
            angle: wobble,
            child: Transform.scale(
              scale: scale,
              child: SizedBox(
                width: mainSize,
                height: mainSize,
                child: Center(
                  child: DecoratedBox(
                    decoration: const BoxDecoration(boxShadow: [
                      BoxShadow(color: Color(0x40000000), blurRadius: 30, spreadRadius: -6, offset: Offset(0, 10)),
                    ]),
                    child: _emoji(104),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// An emoji button that bounces when tapped and throws a small sparkle of
/// itself. For emoji rows (comment bars, quick inserts).
class EmojiPopButton extends StatefulWidget {
  const EmojiPopButton({required this.emoji, required this.onTap, this.size = 26, this.enabled = true, super.key});

  final String emoji;
  final VoidCallback onTap;
  final double size;
  final bool enabled;

  @override
  State<EmojiPopButton> createState() => _EmojiPopButtonState();
}

class _EmojiPopButtonState extends State<EmojiPopButton> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 520));

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Insert ${widget.emoji}',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: widget.enabled
              ? (d) {
                  c.forward(from: 0);
                  playReactionBurst(context, widget.emoji, from: d.globalPosition, small: true);
                  widget.onTap();
                }
              : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              child: AnimatedBuilder(
                animation: c,
                builder: (_, child) {
                  final v = c.value;
                  // squash, overshoot, settle
                  final s = v == 0 ? 1.0 : 1 + .45 * math.sin(v * math.pi) * (1 - v) - .12 * math.sin(v * math.pi * 3) * (1 - v);
                  return Transform.scale(scale: s, child: child);
                },
                child: Text(widget.emoji,
                    textScaler: TextScaler.noScaling, style: TextStyle(fontSize: widget.size)),
              ),
            ),
          ),
        ),
      );
}
