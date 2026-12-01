import 'package:phlio/shared/widgets/notifications_button.dart';
import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/config/app_config.dart';
import '../../features/social/presentation/controllers/video_library.dart';
import '../../features/social/presentation/controllers/video_playback_controller.dart';
import 'content_surface.dart';
import 'playlists_screen.dart' show showPlaylists;
import 'stream_similar.dart' show StorySearchResults;
import '../../features/stream/anime/anime_screens.dart';
import '../../features/stream/music/music_explore.dart';
import '../../features/stream/music/music_home.dart';
import '../../features/stream/music/music_library.dart' show trackFromStreamItem;
import '../../features/stream/music/music_player.dart';
import '../../features/stream/music/now_playing.dart' show openNowPlaying;
import 'package:phlio/core/network/media_cache.dart';

String streamCategory(Map item) {
  final kind = '${item['kind'] ?? ''} ${item['category'] ?? ''}'.toLowerCase();
  if (kind.contains('podcast')) return 'Podcasts';
  if (kind.contains('music') ||
      kind.contains('song') ||
      kind.trim() == 'audio') {
    return 'Music';
  }
  if (kind.contains('anime')) return 'Anime';
  if (kind.contains('reality')) return 'Reality Shows';
  if (kind.contains('series') ||
      kind.contains('episode') ||
      kind.trim() == 'tv') {
    return 'TV Series';
  }
  return 'Movies';
}

// Shared by Home and Explore so the chosen experience follows navigation.
final streamAudioModeProvider = StateProvider<bool>((ref) => false);

class StreamScreen extends ConsumerStatefulWidget {
  const StreamScreen({super.key, this.explore = false, this.initialItem});
  final bool explore;
  final Map? initialItem;
  @override
  ConsumerState<StreamScreen> createState() => _StreamScreenState();
}

class _StreamScreenState extends ConsumerState<StreamScreen> {
  AudioPlayer? _player;
  AudioPlayer get player {
    if (_player == null) {
      _player = AudioPlayer();
      listenToPlayer();
    }
    return _player!;
  }

  final search = TextEditingController();
  final subscriptions = <StreamSubscription<dynamic>>[];
  String category = 'All';
  Map? playing;
  bool paused = true, loading = false;
  Duration position = Duration.zero, duration = Duration.zero;
  int request = 0;
  bool get audioMode => ref.read(streamAudioModeProvider);
  List<String> get categories => audioMode
      ? const ['All', 'Music', 'Podcasts']
      : const ['All', 'Movies', 'TV Series', 'Anime', 'Reality Shows'];
  @override
  void initState() {
    super.initState();
    if (widget.initialItem != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(streamAudioModeProvider.notifier).state = true;
        open(widget.initialItem!);
      });
    }
  }

  void listenToPlayer() {
    subscriptions.add(
      player.onPlayerStateChanged.listen((state) {
        if (mounted) setState(() => paused = state != PlayerState.playing);
      }),
    );
    subscriptions.add(
      player.onPositionChanged.listen((value) {
        if (mounted) setState(() => position = value);
      }),
    );
    subscriptions.add(
      player.onDurationChanged.listen((value) {
        if (mounted) setState(() => duration = value);
      }),
    );
  }

  @override
  void dispose() {
    request++;
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    _player?.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> open(Map item) async {
    if (!['Music', 'Podcasts'].contains(streamCategory(item))) {
      await _player?.pause();
      if (!mounted) return;
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ContentDetailScreen(path: 'stream/${item['ref']}')));
      return;
    }
    trackContentView(context, 'stream/${item['ref']}');
    final url = item['media_url'] as String?;
    if (url == null || url.isEmpty) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ContentDetailScreen(path: 'stream/${item['ref']}'),
        ),
      );
      return;
    }
    final audio = ['Music', 'Podcasts'].contains(streamCategory(item));
    if (!audio) {
      await _player?.pause();
      if (!mounted) return;
      ref.read(videoPlaybackProvider).open(
            PlayableVideo(
              id: item['ref'] as String,
              title: item['title'] as String,
              creator: item['publisher'] as String? ?? '',
              url: url,
              platform: 'stream',
              thumbnailUrl: item['image_url'] as String?,
            ),
          );
      return;
    }
    // Music & podcasts play in Phlio Stream's music player (Retro-style),
    // with lock-screen controls and the full queue.
    ref.read(videoPlaybackProvider).close();
    await _player?.pause();
    await ref.read(musicPlayerProvider).playTracks([trackFromStreamItem(item)]);
    if (mounted) unawaited(openNowPlaying(context));
    return;
    // ignore: dead_code
    if (loading) return;
    final current = ++request;
    setState(() {
      playing = item;
      loading = true;
      position = Duration.zero;
      duration = Duration.zero;
    });
    try {
      await player.play(UrlSource(AppConfig.mediaUrl(url)));
    } catch (_) {
      if (mounted && current == request) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Audio could not be played. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted && current == request) setState(() => loading = false);
    }
  }

  Widget artwork(Map item, {double? width, double? height}) => ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: phlioNetworkImage(
          AppConfig.mediaUrl(item['image_url'] as String? ?? ''),
          width: width,
          height: height,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => SizedBox(
            width: width,
            height: height,
            child: const ColoredBox(
              color: Color(0xff252630),
              child: Icon(Icons.broken_image_outlined),
            ),
          ),
        ),
      );
  Widget shelf(String title, List<Map> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    final audio = ['Music', 'Podcasts'].contains(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: Text(
            title,
            style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
          ),
        ),
        SizedBox(
          height: audio ? 335 : 400,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, index) {
              final item = items[index];
              return SizedBox(
                width: audio ? 156 : 145,
                child: InkWell(
                  onTap: () => open(item),
                  onLongPress: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ContentDetailScreen(
                        path: 'stream/${item['ref']}',
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      artwork(
                        item,
                        width: audio ? 156 : 145,
                        height: audio ? 156 : 215,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        item['title'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (!audio)
                        Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                                (item['media_url'] as String?)?.isNotEmpty ==
                                        true
                                    ? 'Watch free'
                                    : 'Details & viewing links',
                                style: const TextStyle(
                                    fontSize: 11, color: Colors.white70))),
                      EngagementRow(
                          path: 'stream/${item['ref']}', compact: true),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioMode = ref.watch(streamAudioModeProvider);
    ref.listen<bool>(streamAudioModeProvider, (_, audio) {
      if (!audio) _player?.pause();
    });
    if (!categories.contains(category)) category = 'All';
    if (audioMode) {
      // Music mode: Home shows your library (Retro-style), Explore shows
      // search, the Phlio Code scanner and the Audius charts.
      void toVideo() {
        FocusScope.of(context).unfocus();
        search.clear();
        category = 'All';
        ref.read(streamAudioModeProvider.notifier).state = false;
      }

      return widget.explore
          ? MusicExploreScreen(onSwitchToVideo: toVideo)
          : RetroMusicHome(onSwitchToVideo: toVideo);
    }
    return Scaffold(
      backgroundColor: audioMode ? const Color(0xff121212) : Colors.black,
      appBar: AppBar(
        // Saved movies, shows and their playlists.
        leading: IconButton(
          tooltip: audioMode ? 'Saved music and podcasts' : 'Saved movies and shows',
          icon: const Icon(Icons.bookmarks_outlined),
          onPressed: () => showPlaylists(context, 'stream', mediaMode: audioMode ? 'audio' : 'video', browseOnly: true),
        ),
        actions: [
          const PhlioNotificationsButton(),
          IconButton(
            tooltip: audioMode
                ? 'Switch to movies and shows'
                : 'Switch to music and podcasts',
            icon: Icon(
                audioMode ? Icons.movie_outlined : Icons.headphones_outlined),
            onPressed: () {
              FocusScope.of(context).unfocus();
              search.clear();
              category = 'All';
              ref.read(streamAudioModeProvider.notifier).state = !audioMode;
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: audioMode
                    ? 'Songs, artists and podcasts'
                    : 'Movies, TV series and anime',
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          search.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.close),
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
              ),
            ),
          ),
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: categories.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, index) => ChoiceChip(
                label: Text(categories[index]),
                selected: category == categories[index],
                onSelected: (_) => setState(() => category = categories[index]),
              ),
            ),
          ),
          Expanded(
            // Anime comes from AniList (genres, charts, search, details with
            // official trailers and where-to-watch links).
            child: !audioMode && category == 'Anime'
                ? AnimeBrowser(query: search.text)
                : ref.watch(catalogProvider('stream')).when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, __) => Center(
                    child: TextButton(
                      onPressed: () =>
                          ref.invalidate(catalogProvider('stream')),
                      child: const Text('Could not load Stream. Retry'),
                    ),
                  ),
                  data: (rows) {
                    final items = rows
                        .cast<Map>()
                        .where(
                          (item) =>
                              (['Music', 'Podcasts']
                                      .contains(streamCategory(item)) ==
                                  audioMode) &&
                              (category == 'All' ||
                                  streamCategory(item) == category) &&
                              '${item['title']} ${item['publisher'] ?? ''}'
                                  .toLowerCase()
                                  .contains(search.text.trim().toLowerCase()),
                        )
                        .toList();
                    return RefreshIndicator(
                      onRefresh: () async {
                        ref.invalidate(catalogProvider('stream'));
                        await ref.read(catalogProvider('stream').future);
                      },
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.only(bottom: 24),
                        children: [
                          // Titles whose story matches the words typed
                          // (similarity over synopses, not just titles).
                          if (!audioMode && search.text.trim().length >= 3)
                            StorySearchResults(query: search.text.trim()),
                          if (items.isEmpty && search.text.trim().length < 3)
                            const Padding(
                              padding: EdgeInsets.all(32),
                              child: Text(
                                'No titles available in this category yet.',
                              ),
                            ),
                          if (widget.explore || search.text.trim().isNotEmpty)
                            for (final item in items)
                              Column(children: [
                                ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 8,
                                  ),
                                  leading: artwork(
                                    item,
                                    width: 88,
                                    height: 60,
                                  ),
                                  title: Text(item['title'] as String),
                                  subtitle: Text(
                                      '${streamCategory(item)} · ${audioMode ? 'Listen' : (item['media_url'] as String?)?.isNotEmpty == true ? 'Watch free' : 'Details & viewing links'}'),
                                  trailing: const Icon(
                                    Icons.info_outline,
                                  ),
                                  onTap: () => open(item),
                                ),
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 20),
                                    child: EngagementRow(
                                        path: 'stream/${item['ref']}',
                                        compact: true))
                              ])
                          else ...[
                            if (items.isNotEmpty && !audioMode)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  20,
                                  20,
                                  0,
                                ),
                                child: Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      AspectRatio(
                                        aspectRatio: 16 / 9,
                                        child: artwork(items.first),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.all(
                                          16,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              items.first['title'] as String,
                                              style: const TextStyle(
                                                fontSize: 24,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            const SizedBox(
                                              height: 8,
                                            ),
                                            Text(
                                              items.first['description']
                                                      as String? ??
                                                  '',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(
                                              height: 12,
                                            ),
                                            FilledButton.icon(
                                              onPressed: () => open(
                                                items.first,
                                              ),
                                              icon: const Icon(
                                                Icons.play_arrow,
                                              ),
                                              label: Text(
                                                (items.first['media_url']
                                                                as String?)
                                                            ?.isNotEmpty ==
                                                        true
                                                    ? 'View film'
                                                    : 'View details',
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            EngagementRow(
                                                path:
                                                    'stream/${items.first['ref']}'),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            for (final name in categories.skip(1))
                              shelf(
                                name,
                                items
                                    .where(
                                      (item) => streamCategory(item) == name,
                                    )
                                    .toList(),
                              ),
                            if (!audioMode && category == 'All')
                              const AnimeShelf(
                                title: 'Anime · Trending on AniList',
                                list: 'trending',
                              ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
          ),
          if (playing != null && audioMode)
            Material(
              color: const Color(0xff302650),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: artwork(playing!, width: 44, height: 44),
                    title: Text(
                      playing!['title'] as String,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      playing!['publisher'] as String? ??
                          streamCategory(playing!),
                    ),
                    trailing: loading
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(),
                          )
                        : IconButton(
                            tooltip: paused ? 'Resume' : 'Pause',
                            icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                            onPressed: () async {
                              if (paused) {
                                await player.resume();
                              } else {
                                await player.pause();
                              }
                            },
                          ),
                  ),
                  EngagementRow(
                      path: 'stream/${playing!['ref']}', compact: true),
                  Slider(
                    value: position.inMilliseconds
                        .toDouble()
                        .clamp(0, duration.inMilliseconds.toDouble()),
                    max: duration.inMilliseconds > 0
                        ? duration.inMilliseconds.toDouble()
                        : 1,
                    onChanged: duration == Duration.zero
                        ? null
                        : (value) =>
                            player.seek(Duration(milliseconds: value.toInt())),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
