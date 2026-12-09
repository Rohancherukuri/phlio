// Phlio Stream · Movies — charts as printed poster collages.
//
// Built from the Stream catalogue: Top 10 per category (Movies, TV Series,
// Reality), Top 10 per genre when titles carry genres (Horror gets a ghost,
// Sci-Fi a rocket, Comedy a grin…), Free to watch and New & Now. Each is a
// poster-shaped ChartCover with a film strip; a chart opens on a full-bleed
// poster page with black label boxes and big ranked numerals.

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'stream_art.dart';
import 'stream_screen.dart' show streamCategory;

/// One movie chart and its titles (at most 10).
class MovieChart {
  const MovieChart(this.title, this.tag, this.icon, this.region, this.items);
  final String title, tag, icon, region;
  final List<Map> items;
  String get seed => 'movie/$tag';
  String get name => title == 'TOP 10' ? 'Top 10 · $tag' : tag;
}

const _genreIcons = {
  'horror': 'ghost',
  'thriller': 'ghost',
  'sci-fi': 'rocket',
  'science fiction': 'rocket',
  'fantasy': 'rocket',
  'comedy': 'smile',
  'family': 'smile',
  'romance': 'heart',
  'action': 'bolt',
  'adventure': 'bolt',
  'crime': 'bolt',
  'documentary': 'tv',
  'drama': 'star',
  'animation': 'star',
};

List<String> _genres(Map item) {
  final g = item['genres'] ?? item['genre'];
  if (g is List) return [for (final x in g) if ('$x'.trim().isNotEmpty) '$x'.trim()];
  if (g is String) return [for (final x in g.split(RegExp(r'[,/|]'))) if (x.trim().isNotEmpty) x.trim()];
  return const [];
}

bool _free(Map item) => (item['media_url'] as String?)?.isNotEmpty == true;

/// The charts for [items] (video titles only), skipping empty ones.
List<MovieChart> movieCharts(List<Map> items) {
  final out = <MovieChart>[];
  void add(String title, String tag, String icon, String region, Iterable<Map> list) {
    final l = list.take(10).toList();
    if (l.length >= 2) out.add(MovieChart(title, tag, icon, region, l));
  }

  add('TOP 10', 'Movies', 'clapper', 'FILM', items.where((i) => streamCategory(i) == 'Movies'));
  add('TOP 10', 'TV Series', 'tv', 'TV', items.where((i) => streamCategory(i) == 'TV Series'));
  add('TOP 10', 'Reality', 'star', 'REAL', items.where((i) => streamCategory(i) == 'Reality Shows'));
  // The most common genres get their own charts.
  final counts = <String, int>{};
  for (final i in items) {
    for (final g in _genres(i)) {
      counts[g] = (counts[g] ?? 0) + 1;
    }
  }
  final top = counts.entries.where((e) => e.value >= 2).toList()..sort((a, b) => b.value.compareTo(a.value));
  for (final e in top.take(4)) {
    final key = e.key.toLowerCase();
    add('TOP 10', e.key, _genreIcons[key] ?? 'clapper', e.key.length <= 5 ? e.key.toUpperCase() : e.key.substring(0, 4).toUpperCase(),
        items.where((i) => _genres(i).contains(e.key)));
  }
  add('FREE', 'Watch free', 'ticket', 'FREE', items.where(_free));
  add('NEW & NOW', 'Just added', 'popcorn', 'NEW', items.reversed);
  return out;
}

/// Row of poster-shaped chart covers.
class MovieChartsRow extends StatelessWidget {
  const MovieChartsRow({required this.charts, required this.poster, required this.open, super.key});
  final List<MovieChart> charts;
  final Widget Function(Map item) poster;
  final void Function(Map item) open;

  @override
  Widget build(BuildContext context) {
    if (charts.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const StageHeading('Charts'),
      SizedBox(
        height: 232,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: charts.length,
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (_, i) {
            final c = charts[i];
            return GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => MovieChartScreen(chart: c, poster: poster, open: open)));
              },
              child: SizedBox(
                width: 140,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ChartCover(
                    title: c.title,
                    tag: c.tag,
                    seed: c.seed,
                    region: c.region,
                    icon: c.icon,
                    movie: true,
                    art: poster(c.items.first),
                  ),
                  const SizedBox(height: 6),
                  Text(c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                ]),
              ),
            );
          },
        ),
      ),
    ]);
  }
}

/// Section heading in the condensed italic display type.
class StageHeading extends StatelessWidget {
  const StageHeading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
        child: Text(text.toUpperCase(), style: stageFont(size: 28, weight: FontWeight.w900)),
      );
}

/// A movie chart page: the #1 poster full-bleed with label boxes, then the
/// ranked titles with big numerals.
class MovieChartScreen extends StatelessWidget {
  const MovieChartScreen({required this.chart, required this.poster, required this.open, super.key});
  final MovieChart chart;
  final Widget Function(Map item) poster;
  final void Function(Map item) open;

  @override
  Widget build(BuildContext context) {
    final p = chartPaletteFor(chart.seed);
    final first = chart.items.first;
    return Scaffold(
      backgroundColor: Colors.black,
      body: CustomScrollView(slivers: [
        SliverAppBar(
          pinned: true,
          expandedHeight: 440,
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Text(chart.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          flexibleSpace: FlexibleSpaceBar(
            collapseMode: CollapseMode.parallax,
            background: Stack(fit: StackFit.expand, children: [
              poster(first),
              const ColoredBox(color: Color(0x66000000)),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 26,
                child: CustomPaint(painter: FilmStripPainter(p.frame, Colors.black)),
              ),
              Positioned(
                left: 16,
                right: 92,
                bottom: 44,
                child: LabelStack([
                  LabelBox(chart.title == 'TOP 10' ? 'CHARTS' : 'STREAM', size: 11, weight: FontWeight.w900, letterSpacing: 1.6),
                  LabelBox(chart.title, size: 50, style: stageFont(size: 50, weight: FontWeight.w900)),
                  LabelBox(chart.tag, size: 15),
                  LabelBox('No. 1 · ${first['title']}', size: 12, weight: FontWeight.w500),
                ]),
              ),
              Positioned(
                right: 16,
                bottom: 44,
                child: PlayRingButton(playing: false, size: 62, onTap: () => open(first)),
              ),
            ]),
          ),
        ),
        SliverList.builder(
          itemCount: chart.items.length,
          itemBuilder: (_, i) {
            final item = chart.items[i];
            return InkWell(
              onTap: () => open(item),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 16, 10),
                child: Row(children: [
                  SizedBox(
                    width: 58,
                    child: Text('${i + 1}',
                        textAlign: TextAlign.center,
                        style: stageFont(size: 56, color: i == 0 ? p.frame : Colors.white, weight: FontWeight.w900)),
                  ),
                  SizedBox(width: 72, height: 104, child: ClipRRect(borderRadius: BorderRadius.circular(4), child: poster(item))),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${item['title']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
                      const SizedBox(height: 4),
                      Text(
                        [streamCategory(item), ..._genres(item).take(2)].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 12.5),
                      ),
                      const SizedBox(height: 6),
                      LabelBox(_free(item) ? 'WATCH FREE' : 'DETAILS & LINKS',
                          size: 10, weight: FontWeight.w900, background: Colors.white, color: Colors.black, letterSpacing: 1),
                    ]),
                  ),
                ]),
              ),
            );
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 32)),
      ]),
    );
  }
}
