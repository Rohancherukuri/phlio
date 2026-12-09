// Phlio Stream · Music — charts dressed as printed collage covers.
//
// Every chart is a live Audius chart (trending by genre and time range, or
// underground trending for New & Hot). The row on Explore shows each as a
// ChartCover with the #1 track's artwork; a chart opens on a full-bleed page
// with black label boxes, a ring play button and the numbered list.

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/content/stream_art.dart';
import 'music_models.dart';
import 'music_player.dart';
import 'music_ui.dart';
import 'now_playing.dart' show MiniPlayer;
import 'open_music_api.dart';

/// One Audius chart: what the cover says and which chart it reads.
class MusicChart {
  const MusicChart(this.title, this.genre,
      {this.time = 'week', this.underground = false, this.icon = 'note', this.region = 'ALL'});
  final String title, genre, time, icon, region;
  final bool underground;

  /// Key for [audiusTrendingProvider].
  (String, String, bool) get key => (genre, time, underground);

  /// The name shown under the cover and on the chart page.
  String get name => underground
      ? 'New & Hot'
      : time == 'allTime'
          ? 'All-time Top 50'
          : genre == 'All'
              ? 'Top 50'
              : 'Top 50 · $genre';

  /// The tag on the cover.
  String get tag => underground
      ? 'Rising artists'
      : genre == 'All'
          ? (time == 'allTime' ? 'All time' : 'All genres')
          : genre;

  String get seed => '$genre/$time/$underground';
}

/// The charts on Explore, in order.
const musicCharts = [
  MusicChart('TOP 50', 'All'),
  MusicChart('NEW & HOT', 'All', underground: true, icon: 'flame', region: 'NEW'),
  MusicChart('TOP 50', 'Electronic', icon: 'bolt', region: 'EDM'),
  MusicChart('TOP 50', 'Hip-Hop/Rap', icon: 'flame', region: 'RAP'),
  MusicChart('TOP 50', 'Pop', icon: 'heart', region: 'POP'),
  MusicChart('TOP 50', 'Lo-Fi', icon: 'note', region: 'LO-FI'),
  MusicChart('TOP 50', 'R&B/Soul', icon: 'heart', region: 'R&B'),
  MusicChart('TOP 50', 'House', icon: 'bolt', region: 'HOUSE'),
  MusicChart('ALL TIME', 'All', time: 'allTime', icon: 'star', region: 'ALL'),
];

/// Opens a chart page.
Future<void> openMusicChart(BuildContext context, MusicChart chart) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MusicChartScreen(chart: chart)));

/// Horizontal row of chart covers.
class MusicChartsRow extends ConsumerWidget {
  const MusicChartsRow({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = RetroPaletteScope.of(context);
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: musicCharts.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) {
          final c = musicCharts[i];
          final top = ref.watch(audiusTrendingProvider(c.key)).valueOrNull;
          final first = top == null || top.isEmpty ? null : top.first;
          return GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              openMusicChart(context, c);
            },
            child: SizedBox(
              width: 150,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ChartCover(
                  title: c.title,
                  tag: c.tag,
                  seed: c.seed,
                  region: c.region,
                  icon: c.icon,
                  art: first == null ? null : Artwork(track: first, radius: 0),
                ),
                const SizedBox(height: 6),
                Text(c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.text, fontWeight: FontWeight.w700, fontSize: 13)),
                Text(top == null ? 'Audius charts' : '${top.length} tracks',
                    maxLines: 1, style: TextStyle(color: pal.muted, fontSize: 11.5)),
              ]),
            ),
          );
        },
      ),
    );
  }
}

/// The big "New & Hot" banner at the top of Explore.
class NewAndHotBanner extends ConsumerWidget {
  const NewAndHotBanner({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chart = musicCharts[1];
    final list = ref.watch(audiusTrendingProvider(chart.key)).valueOrNull ?? const <Track>[];
    if (list.isEmpty) return const SizedBox.shrink();
    final player = ref.watch(musicPlayerProvider);
    final mine = list.any((t) => t.id == player.current?.id);
    return FeatureBanner(
      labels: ['New & Hot', '${list.length} tracks'],
      title: list.first.title,
      subtitle: list.first.artist,
      seed: chart.seed,
      art: Artwork(track: list.first, radius: 0),
      playing: mine && player.playing,
      onPlay: () => mine ? player.toggle() : player.playTracks(list),
      onTap: () => openMusicChart(context, chart),
    );
  }
}

/// A chart page: full-bleed #1 artwork with label boxes, then the list.
class MusicChartScreen extends ConsumerWidget {
  const MusicChartScreen({required this.chart, super.key});
  final MusicChart chart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = ref.watch(retroPaletteProvider);
    final data = ref.watch(audiusTrendingProvider(chart.key));
    final player = ref.watch(musicPlayerProvider);
    final tracks = data.valueOrNull ?? const <Track>[];
    final first = tracks.isEmpty ? null : tracks.first;
    final p = chartPaletteFor(chart.seed);
    final mine = tracks.any((t) => t.id == player.current?.id);
    return Theme(
      data: pal.theme(context),
      child: RetroPaletteScope(
        palette: pal,
        child: Scaffold(
          backgroundColor: pal.bg,
          body: CustomScrollView(slivers: [
            SliverAppBar(
              pinned: true,
              expandedHeight: 380,
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(chart.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              actions: [
                IconButton(
                  tooltip: 'Shuffle',
                  icon: const Icon(Icons.shuffle_rounded),
                  onPressed: tracks.isEmpty ? null : () => player.playTracks(tracks, shuffled: true),
                ),
              ],
              flexibleSpace: FlexibleSpaceBar(
                collapseMode: CollapseMode.parallax,
                background: Stack(fit: StackFit.expand, children: [
                  first != null
                      ? Artwork(track: first, radius: 0)
                      : CustomPaint(painter: StripePainter(p.frame, p.bg, step: 30)),
                  const ColoredBox(color: Color(0x59000000)),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 12,
                    child: CustomPaint(painter: CheckerWarpPainter(p.frame, Colors.black)),
                  ),
                  Positioned(
                    left: 16,
                    right: 92,
                    bottom: 30,
                    child: LabelStack([
                      LabelBox(chart.underground ? 'FRESH' : 'CHARTS', size: 11, weight: FontWeight.w900, letterSpacing: 1.6),
                      LabelBox(chart.title, size: 46, style: stageFont(size: 46, weight: FontWeight.w900)),
                      LabelBox(chart.tag, size: 15, weight: FontWeight.w700),
                      LabelBox(data.isLoading ? 'Loading…' : '${tracks.length} tracks · Audius',
                          size: 12, weight: FontWeight.w500),
                    ]),
                  ),
                  Positioned(
                    right: 16,
                    bottom: 30,
                    child: PlayRingButton(
                      playing: mine && player.playing,
                      size: 62,
                      onTap: () {
                        if (tracks.isEmpty) return;
                        HapticFeedback.selectionClick();
                        mine ? player.toggle() : player.playTracks(tracks);
                      },
                    ),
                  ),
                ]),
              ),
            ),
            ...data.when<List<Widget>>(
              loading: () => const [
                SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))),
              ],
              error: (_, __) => [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(children: [
                      Text('Could not reach Audius. Check your connection.',
                          textAlign: TextAlign.center, style: TextStyle(color: pal.muted)),
                      TextButton(onPressed: () => ref.invalidate(audiusTrendingProvider(chart.key)), child: const Text('Retry')),
                    ]),
                  ),
                ),
              ],
              data: (list) => [
                const SliverToBoxAdapter(child: SizedBox(height: 8)),
                SliverList.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) => SongTile(track: list[i], index: i + 1, onTap: () => player.playTracks(list, start: i)),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
                    child: Text('Chart from Audius, the open music platform.',
                        style: TextStyle(color: pal.muted, fontSize: 11.5)),
                  ),
                ),
              ],
            ),
          ]),
          bottomNavigationBar: const SafeArea(top: false, child: MiniPlayer()),
        ),
      ),
    );
  }
}
