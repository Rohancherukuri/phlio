// Phlio Stream — the poster language shared by Music and Movies.
//
// Flat, printed-looking pieces instead of glows and gradients:
//  * ChartCover: a framed collage cover for charts (pixel icon, region tile,
//    artwork, big condensed italic title with a genre tag, a bar chart or a
//    film strip, and a warped checkerboard strip), coloured per chart.
//  * LabelBox / LabelStack: solid black caption boxes laid over imagery.
//  * FeatureBanner: a full-bleed banner with label boxes and a ring play button.
//  * PlayRingButton: round play button with a progress ring.
//  * StreamWaveform: a seeded waveform that fills with playback progress.
// All motifs are drawn here (no third-party logos or artwork).

import 'dart:math' as math;

import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

/// Condensed italic display type used for chart titles and big numerals.
TextStyle stageFont({double size = 40, Color color = Colors.white, FontWeight weight = FontWeight.w800}) =>
    GoogleFonts.barlowCondensed(
      fontSize: size,
      color: color,
      fontWeight: weight,
      fontStyle: FontStyle.italic,
      height: 1.0,
      letterSpacing: -.5,
    );

/// A stable hash for seeding colours and shapes (same on every run).
int stableHash(String s) => s.codeUnits.fold(7, (a, c) => (a * 31 + c) & 0x7fffffff);

/// One chart colourway: [frame] around the tiles, [bg] behind them, [ink]
/// for type and pixels, [accent] for stripes and highlights.
class ChartPalette {
  const ChartPalette(this.frame, this.bg, this.ink, this.accent);
  final Color frame, bg, ink, accent;
}

/// Phlio's chart colourways (Foxy violet, peach, pink, teal, lime, blue, red, yellow).
const chartPalettes = [
  ChartPalette(Color(0xFF8D78FF), Color(0xFF14102B), Color(0xFFFFB58F), Color(0xFFE795D7)),
  ChartPalette(Color(0xFFFFB58F), Color(0xFF1B0F0A), Color(0xFFFFFFFF), Color(0xFF8D78FF)),
  ChartPalette(Color(0xFFE795D7), Color(0xFF1A0B17), Color(0xFFFFF1A8), Color(0xFF68D7CD)),
  ChartPalette(Color(0xFF68D7CD), Color(0xFF061A1A), Color(0xFFFFFFFF), Color(0xFFFFB58F)),
  ChartPalette(Color(0xFFC6F36B), Color(0xFF0F1405), Color(0xFFFFFFFF), Color(0xFFE795D7)),
  ChartPalette(Color(0xFF72A7FF), Color(0xFF07122A), Color(0xFFFFD43B), Color(0xFFF5636B)),
  ChartPalette(Color(0xFFF5636B), Color(0xFF1E0708), Color(0xFFFFFFFF), Color(0xFFFFD43B)),
  ChartPalette(Color(0xFFFFD43B), Color(0xFF161204), Color(0xFFFFFFFF), Color(0xFF72A7FF)),
];

ChartPalette chartPaletteFor(String seed) => chartPalettes[stableHash(seed) % chartPalettes.length];

// -- label boxes -----------------------------------------------------------------------------

/// Text in a solid box (black on imagery by default).
class LabelBox extends StatelessWidget {
  const LabelBox(
    this.text, {
    this.size = 14,
    this.weight = FontWeight.w700,
    this.background = Colors.black,
    this.color = Colors.white,
    this.style,
    this.maxLines = 1,
    this.letterSpacing,
    super.key,
  });
  final String text;
  final double size;
  final FontWeight weight;
  final Color background, color;
  final TextStyle? style;
  final int maxLines;
  final double? letterSpacing;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: background),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: size * .45, vertical: size * .18),
          child: Text(
            text,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: style ??
                TextStyle(color: color, fontSize: size, fontWeight: weight, height: 1.2, letterSpacing: letterSpacing),
          ),
        ),
      );
}

/// Label boxes stacked flush left with a small gap, like printed captions.
class LabelStack extends StatelessWidget {
  const LabelStack(this.boxes, {this.gap = 4, super.key});
  final List<Widget> boxes;
  final double gap;
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, b) in boxes.indexed) ...[if (i > 0) SizedBox(height: gap), b],
        ],
      );
}

// -- pixel icons -----------------------------------------------------------------------------

/// 8×8 pixel motifs drawn for Phlio (X = filled).
const pixelIcons = <String, List<String>>{
  'note': ['..XXXXXX', '..X....X', '..X....X', '..X....X', 'XXX..XXX', 'XXX..XXX', 'XX...XX.', '........'],
  'heart': ['.XX..XX.', 'XXXXXXXX', 'XXXXXXXX', 'XXXXXXXX', '.XXXXXX.', '..XXXX..', '...XX...', '........'],
  'flame': ['...X....', '...XX...', '..XXX.X.', '.XXXXXX.', '.XX.XXX.', 'XX..XXXX', 'XX...XXX', '.XXXXXX.'],
  'bolt': ['....XXX.', '...XXX..', '..XXX...', '.XXXXXX.', '....XX..', '...XX...', '..XX....', '.X......'],
  'star': ['...XX...', '...XX...', 'XXXXXXXX', '.XXXXXX.', '..XXXX..', '.XXXXXX.', '.XX..XX.', 'X......X'],
  'clapper': ['X.X.X.X.', 'XXXXXXXX', '........', 'XXXXXXXX', 'X......X', 'X.XXXX.X', 'X......X', 'XXXXXXXX'],
  'popcorn': ['.X.XX.X.', 'XXXXXXXX', '.XXXXXX.', 'X.X..X.X', 'X.X..X.X', 'X.X..X.X', '.X.XX.X.', '.XXXXXX.'],
  'ticket': ['XXXXXXXX', 'X.XXXX.X', 'XXXXXXXX', '.XXXXXX.', '.XXXXXX.', 'XXXXXXXX', 'X.XXXX.X', 'XXXXXXXX'],
  'tv': ['X.....X.', '.X...X..', '..X.X...', 'XXXXXXXX', 'X......X', 'X......X', 'X......X', 'XXXXXXXX'],
  'ghost': ['..XXXX..', '.XXXXXX.', 'XX.XX.XX', 'XX.XX.XX', 'XXXXXXXX', 'XXXXXXXX', 'XXXXXXXX', 'X.X..X.X'],
  'rocket': ['...XX...', '..XXXX..', '..X..X..', '..XXXX..', '..XXXX..', '.XXXXXX.', 'XX.XX.XX', '...XX...'],
  'smile': ['.XXXXXX.', 'XXXXXXXX', 'XX.XX.XX', 'XXXXXXXX', 'X.XXXX.X', 'XX....XX', '.XXXXXX.', '..XXXX..'],
};

/// One of [pixelIcons], scaled to fit and centred.
class PixelIcon extends StatelessWidget {
  const PixelIcon(this.name, {required this.color, super.key});
  final String name;
  final Color color;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _PixelPainter(pixelIcons[name] ?? pixelIcons['note']!, color), child: const SizedBox.expand());
}

class _PixelPainter extends CustomPainter {
  _PixelPainter(this.rows, this.color);
  final List<String> rows;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final cell = (math.min(size.width, size.height) / 8).floorToDouble();
    if (cell <= 0) return;
    final ox = (size.width - cell * 8) / 2, oy = (size.height - cell * 8) / 2;
    final paint = Paint()..color = color;
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows[y].length; x++) {
        if (rows[y][x] == 'X') canvas.drawRect(Rect.fromLTWH(ox + x * cell, oy + y * cell, cell, cell), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_PixelPainter old) => old.color != color || old.rows != rows;
}

// -- pattern painters --------------------------------------------------------------------------

/// Diagonal stripes ([a] on [b]).
class StripePainter extends CustomPainter {
  StripePainter(this.a, this.b, {this.step = 14});
  final Color a, b;
  final double step;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = b);
    final p = Paint()
      ..color = a
      ..strokeWidth = step / 2;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var x = -size.height; x < size.width + size.height; x += step) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(StripePainter old) => old.a != a || old.b != b || old.step != step;
}

/// A checkerboard whose columns stretch and squeeze like a warped print.
class CheckerWarpPainter extends CustomPainter {
  CheckerWarpPainter(this.a, this.b, {this.rows = 2});
  final Color a, b;
  final int rows;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = b);
    const cols = 16;
    final weights = [for (var i = 0; i < cols; i++) .45 + (math.sin(i * .55) + 1) * .55];
    final total = weights.fold<double>(0, (s, w) => s + w);
    final paint = Paint()..color = a;
    final rh = size.height / rows;
    var x = 0.0;
    for (var i = 0; i < cols; i++) {
      final w = size.width * weights[i] / total;
      for (var r = 0; r < rows; r++) {
        if ((i + r).isEven) canvas.drawRect(Rect.fromLTWH(x, r * rh, w + .5, rh), paint);
      }
      x += w;
    }
  }

  @override
  bool shouldRepaint(CheckerWarpPainter old) => old.a != a || old.b != b || old.rows != rows;
}

/// A little bar chart (heights seeded), last bar in [accent].
class BarsPainter extends CustomPainter {
  BarsPainter(this.seed, this.ink, this.accent);
  final String seed;
  final Color ink, accent;
  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(stableHash(seed));
    const n = 7;
    final slot = size.width / n;
    for (var i = 0; i < n; i++) {
      final h = size.height * (.25 + .7 * ((i + 1) / n) * (.6 + rnd.nextDouble() * .4));
      canvas.drawRect(
        Rect.fromLTWH(i * slot + slot * .18, size.height - h, slot * .64, h),
        Paint()..color = i == n - 1 ? accent : ink,
      );
    }
  }

  @override
  bool shouldRepaint(BarsPainter old) => old.seed != seed || old.ink != ink || old.accent != accent;
}

/// A strip of film: sprocket holes along both edges and frames between.
class FilmStripPainter extends CustomPainter {
  FilmStripPainter(this.ink, this.bg);
  final Color ink, bg;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = ink);
    final hole = Paint()..color = bg;
    final band = size.height * .22;
    final hw = band * .9;
    for (var x = hw * .5; x < size.width; x += hw * 1.9) {
      canvas.drawRect(Rect.fromLTWH(x, band * .2, hw, band * .6), hole);
      canvas.drawRect(Rect.fromLTWH(x, size.height - band * .8, hw, band * .6), hole);
    }
    const frames = 3;
    final fw = size.width / frames;
    for (var i = 0; i < frames; i++) {
      canvas.drawRect(Rect.fromLTWH(i * fw + fw * .08, band, fw * .84, size.height - band * 2), hole);
    }
  }

  @override
  bool shouldRepaint(FilmStripPainter old) => old.ink != ink || old.bg != bg;
}

// -- chart cover -----------------------------------------------------------------------------

/// A framed collage cover for a chart ("TOP 50", "NEW & HOT", "TOP 10"…).
/// [art] fills the big tile (the #1 track's cover or film's poster); a
/// striped tile stands in until it loads. [movie] swaps the bar chart for a
/// film strip and uses a poster (portrait) shape.
class ChartCover extends StatelessWidget {
  const ChartCover({
    required this.title,
    required this.tag,
    required this.seed,
    this.region = 'ALL',
    this.icon = 'note',
    this.art,
    this.movie = false,
    super.key,
  });
  final String title, tag, seed, region, icon;
  final Widget? art;
  final bool movie;

  @override
  Widget build(BuildContext context) {
    final p = chartPaletteFor(seed);
    return AspectRatio(
      aspectRatio: movie ? .72 : 1,
      child: LayoutBuilder(builder: (_, box) {
        final w = box.maxWidth;
        final gap = math.max(2.0, w * .018);
        Widget tile(Widget child, {Color? color}) =>
            ClipRect(child: ColoredBox(color: color ?? p.bg, child: SizedBox.expand(child: child)));
        return ColoredBox(
          color: p.frame,
          child: Padding(
            padding: EdgeInsets.all(gap * 2),
            child: Column(children: [
              Expanded(
                flex: movie ? 6 : 4,
                child: Row(children: [
                  Expanded(
                    flex: 2,
                    child: Column(children: [
                      Expanded(
                        child: tile(Padding(padding: EdgeInsets.all(w * .04), child: PixelIcon(icon, color: p.ink))),
                      ),
                      SizedBox(height: gap),
                      Expanded(
                        child: tile(
                          Padding(
                            padding: EdgeInsets.all(w * .03),
                            child: FittedBox(child: Text(region, style: stageFont(size: 40, color: p.bg, weight: FontWeight.w900))),
                          ),
                          color: p.ink,
                        ),
                      ),
                    ]),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: 3,
                    child: tile(art ?? CustomPaint(painter: StripePainter(p.accent, p.bg, step: w * .08))),
                  ),
                ]),
              ),
              SizedBox(height: gap),
              Expanded(
                flex: 3,
                child: tile(Padding(
                  padding: EdgeInsets.fromLTRB(w * .04, w * .02, w * .04, w * .03),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: FittedBox(
                        alignment: Alignment.centerLeft,
                        child: Text(title, maxLines: 1, style: stageFont(size: 80, color: p.ink, weight: FontWeight.w900)),
                      ),
                    ),
                    SizedBox(height: gap),
                    ColoredBox(
                      color: p.accent,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: w * .025, vertical: w * .008),
                        child: Text(tag.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: p.bg, fontSize: math.max(7.0, w * .055), fontWeight: FontWeight.w900, letterSpacing: .8)),
                      ),
                    ),
                  ]),
                )),
              ),
              SizedBox(height: gap),
              Expanded(
                flex: movie ? 2 : 1,
                child: Row(children: [
                  Expanded(
                    flex: 2,
                    child: tile(Padding(
                      padding: EdgeInsets.all(movie ? 0.0 : w * .02),
                      child: CustomPaint(
                        painter: movie ? FilmStripPainter(p.ink, p.bg) : BarsPainter(seed, p.ink, p.accent),
                      ),
                    )),
                  ),
                  SizedBox(width: gap),
                  Expanded(flex: 3, child: tile(CustomPaint(painter: CheckerWarpPainter(p.ink, p.bg)))),
                ]),
              ),
            ]),
          ),
        );
      }),
    );
  }
}

// -- banner, play button, waveform -------------------------------------------------------------

/// A big full-bleed banner: [art] behind a flat dim, [labels] as black boxes
/// top-left (the first one in display type), title and subtitle boxes at the
/// bottom, a ring play button and a warped checker strip along the edge.
class FeatureBanner extends StatelessWidget {
  const FeatureBanner({
    required this.labels,
    required this.title,
    this.subtitle,
    this.art,
    this.onTap,
    this.onPlay,
    this.playing = false,
    this.seed = 'phlio',
    this.height = 230,
    this.margin = const EdgeInsets.fromLTRB(14, 12, 14, 4),
    super.key,
  });
  final List<String> labels;
  final String title;
  final String? subtitle;
  final Widget? art;
  final VoidCallback? onTap, onPlay;
  final bool playing;
  final String seed;
  final double height;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final p = chartPaletteFor(seed);
    return Padding(
      padding: margin,
      child: Semantics(
        button: onTap != null,
        label: '${labels.join(', ')}. $title',
        child: GestureDetector(
          onTap: onTap,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: height,
              child: Stack(fit: StackFit.expand, children: [
                art ?? CustomPaint(painter: StripePainter(p.frame, p.bg, step: 26)),
                const ColoredBox(color: Color(0x4D000000)),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 10,
                  child: CustomPaint(painter: CheckerWarpPainter(p.frame, Colors.black)),
                ),
                Positioned(
                  left: 14,
                  top: 14,
                  right: 80,
                  child: LabelStack([
                    for (final (i, l) in labels.indexed)
                      i == 0
                          ? LabelBox(l, size: 30, style: stageFont(size: 30, weight: FontWeight.w900))
                          : LabelBox(l, size: 13, weight: FontWeight.w600),
                  ]),
                ),
                Positioned(
                  left: 14,
                  right: 84,
                  bottom: 24,
                  child: LabelStack([
                    LabelBox(title, size: 17, weight: FontWeight.w800),
                    if (subtitle != null && subtitle!.isNotEmpty) LabelBox(subtitle!, size: 13, weight: FontWeight.w500),
                  ]),
                ),
                if (onPlay != null)
                  Positioned(right: 14, bottom: 22, child: PlayRingButton(playing: playing, onTap: onPlay!, size: 56)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A round play / pause button with an optional progress ring around it.
class PlayRingButton extends StatelessWidget {
  const PlayRingButton({required this.playing, required this.onTap, this.progress, this.size = 56, this.icon, super.key});
  final bool playing;
  final VoidCallback onTap;
  final double? progress;
  final double size;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: playing ? 'Pause' : 'Play',
        child: Semantics(
          button: true,
          label: playing ? 'Pause' : 'Play',
          child: GestureDetector(
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: CustomPaint(
                painter: _RingPainter(progress ?? 0),
                child: Padding(
                  padding: EdgeInsets.all(size * .09),
                  child: DecoratedBox(
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                    child: Icon(icon ?? (playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                        color: Colors.black, size: size * .46),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.progress);
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3);
    canvas.drawOval(r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = const Color(0x59FFFFFF));
    if (progress > 0) {
      canvas.drawArc(r, -math.pi / 2, 2 * math.pi * progress.clamp(0.0, 1.0), false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.progress != progress;
}

/// A waveform (seeded per song, so it looks the same every time) that fills
/// with [played] up to [progress]. Tap or drag to seek when [onSeek] is set.
class StreamWaveform extends StatelessWidget {
  const StreamWaveform({
    required this.seed,
    required this.progress,
    this.onSeek,
    this.played = Colors.white,
    this.rest = const Color(0x73FFFFFF),
    this.height = 56,
    super.key,
  });
  final String seed;
  final double progress, height;
  final ValueChanged<double>? onSeek;
  final Color played, rest;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        void seek(double dx) => onSeek?.call((dx / box.maxWidth).clamp(0.0, 1.0));
        return Semantics(
          slider: true,
          value: '${(progress * 100).round()}%',
          child: GestureDetector(
            onTapDown: onSeek == null ? null : (d) => seek(d.localPosition.dx),
            onHorizontalDragUpdate: onSeek == null ? null : (d) => seek(d.localPosition.dx),
            child: CustomPaint(
              size: Size(box.maxWidth, height),
              painter: _WavePainter(seed, progress, played, rest),
            ),
          ),
        );
      });
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.seed, this.progress, this.played, this.rest);
  final String seed;
  final double progress;
  final Color played, rest;
  @override
  void paint(Canvas canvas, Size size) {
    const bar = 2.6, gap = 1.4;
    final n = (size.width / (bar + gap)).floor();
    if (n <= 0) return;
    final rnd = math.Random(stableHash(seed));
    final top = size.height * .7; // bars above the line, a short reflection below
    final on = Paint()..color = played;
    final off = Paint()..color = rest;
    final onDim = Paint()..color = played.withValues(alpha: .45);
    final offDim = Paint()..color = rest.withValues(alpha: .3);
    var last = .5;
    for (var i = 0; i < n; i++) {
      final shape = .35 + .65 * (.5 + .5 * math.sin(i * .19 + stableHash(seed) % 7));
      final v = (last * .45 + rnd.nextDouble() * .55) * shape;
      last = v;
      final h = math.max(2.0, top * (.12 + .88 * v));
      final x = i * (bar + gap);
      final done = (i + .5) / n <= progress;
      canvas.drawRect(Rect.fromLTWH(x, top - h, bar, h), done ? on : off);
      canvas.drawRect(Rect.fromLTWH(x, top + 1, bar, h * .35), done ? onDim : offDim);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.progress != progress || old.seed != seed || old.played != played || old.rest != rest;
}
