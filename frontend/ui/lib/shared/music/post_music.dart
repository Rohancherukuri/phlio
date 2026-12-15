// Music on posts: the song card inside a post (artwork, title, artist and a
// play button) and the floating mini player that slides up over the feed
// while a post's song plays (spinning record, cover, title and artist on the
// song's own colour). One shared player, so starting a song on another post
// switches to it. A trimmed song (clip_start / clip_length, chosen with the
// picker's scissors) plays just that part, on a loop.

import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../app/config/app_config.dart';
import 'package:phlio/core/network/media_cache.dart';

/// The song's own colour (stable per song): deep enough for white text.
Color songTint(Map song) {
  var h = 0;
  for (final c in '${song['title']}·${song['artist']}'.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), .52, .27).toColor();
}

/// The song's cover. Audius covers come through Phlio's backend (their
/// content-node hosts change and some networks block them), also for songs
/// saved before the backend did this.
String? songArtUrl(Map song) {
  final id = '${song['id'] ?? ''}';
  if (id.startsWith('audius_')) return '${AppConfig.apiBaseUrl}/music/audius/art/${id.substring(7)}';
  final url = '${song['image_url'] ?? ''}';
  if (url.isEmpty) return null;
  return url.startsWith('http') ? url : AppConfig.mediaUrl(url);
}

/// A URL the app can play, or null for link-only songs (Spotify).
String? playableSongUrl(Map song) {
  final url = '${song['url'] ?? ''}';
  if (url.isEmpty || song['source'] == 'spotify' || url.contains('open.spotify.com')) return null;
  return AppConfig.mediaUrl(url);
}

String songClock(num seconds) {
  final s = seconds.round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// One player for every post song.
class PostMusicPlayer extends ChangeNotifier with WidgetsBindingObserver {
  PostMusicPlayer._() {
    WidgetsBinding.instance.addObserver(this);
    _player.onPlayerStateChanged.listen((s) {
      final now = s == PlayerState.playing;
      if (now != playing) {
        playing = now;
        notifyListeners();
      }
    });
    _player.onPositionChanged.listen((p) {
      position = p;
      final len = clipLength;
      if (len != null && p.inMilliseconds / 1000 >= clipStart + len) {
        unawaited(_player.seek(_startAt));
      }
    });
    _player.onPlayerComplete.listen((_) async {
      if (song == null) return;
      await _player.play(UrlSource(_url!), position: _startAt);
    });
  }

  static final instance = PostMusicPlayer._();

  final _player = AudioPlayer();
  Map? song;
  String? key;
  String? _url;
  bool playing = false, loading = false;
  Duration position = Duration.zero;

  double get clipStart => (song?['clip_start'] as num?)?.toDouble() ?? 0;
  double? get clipLength => (song?['clip_length'] as num?)?.toDouble();
  Duration get _startAt => Duration(milliseconds: (clipStart * 1000).round());

  bool isOn(String k) => key == k && song != null;

  /// Playing by itself under a photo post (Instagram-style): no mini player,
  /// no error pop-ups, and it stops when the post scrolls away.
  bool ambient = false;

  /// Starts [s] for a photo post that came on screen, unless the person is
  /// listening to something they chose.
  Future<void> autoplay(BuildContext context, String k, Map s) async {
    if (key == k) {
      if (ambient && !playing && !loading) await _player.resume();
      return;
    }
    if (song != null && !ambient) return;
    await toggle(context, k, s, ambient: true);
  }

  /// Stops a photo post's music when it leaves the screen.
  Future<void> pauseAmbient(String k) async {
    if (key == k && ambient) await stop();
  }

  Future<void> toggle(BuildContext context, String k, Map s, {bool ambient = false}) async {
    if (!ambient) HapticFeedback.selectionClick();
    final url = playableSongUrl(s);
    if (url == null) {
      final link = '${s['url'] ?? ''}';
      if (link.startsWith('http')) await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
      return;
    }
    if (key == k && song != null) {
      this.ambient = ambient;
      playing ? await _player.pause() : await _player.resume();
      notifyListeners();
      return;
    }
    song = s;
    key = k;
    this.ambient = ambient;
    _url = url;
    loading = true;
    position = _startAt;
    notifyListeners();
    try {
      await _player.stop();
      await _player.play(UrlSource(url), position: _startAt);
    } catch (_) {
      song = null;
      key = null;
      if (!ambient && context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('This song can\'t play right now.')));
      }
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Stops if [k] is what's playing (e.g. its post was deleted).
  Future<void> stopFor(String k) async {
    if (key == k) await stop();
  }

  Future<void> stop() async {
    if (song == null) return;
    song = null;
    key = null;
    playing = false;
    notifyListeners();
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && playing) unawaited(_player.pause());
  }
}

/// The song inside a post: artwork, title, artist and a round play button.
class PostMusicCard extends StatelessWidget {
  const PostMusicCard({required this.song, required this.playKey, super.key});

  final Map song;

  /// Which post this card belongs to (the same song can be on two posts).
  final String playKey;

  @override
  Widget build(BuildContext context) {
    final player = PostMusicPlayer.instance;
    final image = songArtUrl(song);
    return AnimatedBuilder(
      animation: player,
      builder: (context, _) {
        final on = player.isOn(playKey);
        final playing = on && player.playing;
        return Material(
          color: const Color(0xFF26272C),
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => player.toggle(context, playKey, song),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
              child: Row(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: image == null
                        ? ColoredBox(color: songTint(song), child: const Icon(Icons.music_note_rounded, color: Colors.white70))
                        : phlioNetworkImage(image,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => ColoredBox(color: songTint(song))),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      if (playing) ...[const _Bars(size: 13), const SizedBox(width: 6)],
                      Flexible(
                        child: Text('${song['title']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.w600)),
                      ),
                      if (song['explicit'] == true) ...[const SizedBox(width: 6), const ExplicitBadge()],
                    ]),
                    const SizedBox(height: 3),
                    Text('${song['artist']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFA9ABB3), fontSize: 14.5)),
                  ]),
                ),
                const SizedBox(width: 10),
                Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(color: Color(0xFF3A3B41), shape: BoxShape.circle),
                  child: on && player.loading
                      ? const Padding(
                          padding: EdgeInsets.all(13),
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Icon(
                          playableSongUrl(song) == null
                              ? Icons.open_in_new_rounded
                              : playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: playableSongUrl(song) == null ? 20 : 28,
                          semanticLabel: playing ? 'Pause ${song['title']}' : 'Play ${song['title']}'),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// The little "E" for explicit songs.
class ExplicitBadge extends StatelessWidget {
  const ExplicitBadge({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 17,
        height: 17,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(4)),
        child: const Text('E', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800, height: 1)),
      );
}

/// Floating mini player over the feed while a post's song plays. Swipe it
/// down (or sideways) to stop.
/// Sound on or off for music on photo posts (for the session, like Instagram).
final photoMusicMuted = ValueNotifier<bool>(false);

/// Music on a photo post, Instagram-style: the song chip on the photo, the
/// chosen section plays (looping) while the post is on screen, and a sound
/// button mutes it everywhere.
class PhotoMusicLayer extends StatefulWidget {
  const PhotoMusicLayer({required this.child, required this.playKey, this.song, super.key});
  final Widget child;
  final String playKey;
  final Map? song;
  @override
  State<PhotoMusicLayer> createState() => _PhotoMusicLayerState();
}

class _PhotoMusicLayerState extends State<PhotoMusicLayer> {
  double _visible = 0;

  @override
  void initState() {
    super.initState();
    photoMusicMuted.addListener(_sync);
  }

  @override
  void dispose() {
    photoMusicMuted.removeListener(_sync);
    PostMusicPlayer.instance.pauseAmbient(widget.playKey);
    super.dispose();
  }

  void _sync() {
    final s = widget.song;
    if (s == null || !mounted || playableSongUrl(s) == null) return;
    final player = PostMusicPlayer.instance;
    if (_visible >= .6 && !photoMusicMuted.value) {
      player.autoplay(context, widget.playKey, s);
    } else if (_visible < .3 || photoMusicMuted.value) {
      player.pauseAmbient(widget.playKey);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.song;
    if (s == null) return widget.child;
    final player = PostMusicPlayer.instance;
    return VisibilityDetector(
      key: ValueKey('photo-music-${widget.playKey}'),
      onVisibilityChanged: (info) {
        _visible = info.visibleFraction;
        _sync();
      },
      child: Stack(children: [
        widget.child,
        Positioned(
          left: 10,
          top: 10,
          child: AnimatedBuilder(
            animation: player,
            builder: (context, _) {
              final on = player.isOn(widget.playKey) && player.playing;
              return GestureDetector(
                onTap: () => player.toggle(context, widget.playKey, s, ambient: true),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 230),
                  padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
                  decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(on ? Icons.graphic_eq_rounded : Icons.music_note_rounded, size: 15, color: Colors.white),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        [s['title'], s['artist']].where((v) => '${v ?? ''}'.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
        Positioned(
          right: 10,
          bottom: 10,
          child: ValueListenableBuilder<bool>(
            valueListenable: photoMusicMuted,
            builder: (context, muted, _) => Semantics(
              button: true,
              label: muted ? 'Turn sound on' : 'Mute',
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  photoMusicMuted.value = !muted;
                },
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: const BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
                  child: Icon(muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, size: 16, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class PostMiniPlayer extends StatelessWidget {
  const PostMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = PostMusicPlayer.instance;
    return AnimatedBuilder(
      animation: player,
      builder: (context, _) {
        // Photo posts' own music plays without the mini player.
        final song = player.ambient ? null : player.song;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 320),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, a) => SlideTransition(
            position: Tween(begin: const Offset(0, 1.3), end: Offset.zero).animate(a),
            child: FadeTransition(opacity: a, child: child),
          ),
          child: song == null
              ? const SizedBox.shrink()
              : Dismissible(
                  key: ValueKey('mini-${player.key}'),
                  direction: DismissDirection.down,
                  onDismissed: (_) => player.stop(),
                  child: _MiniBar(song: song, player: player),
                ),
        );
      },
    );
  }
}

class _MiniBar extends StatelessWidget {
  const _MiniBar({required this.song, required this.player});
  final Map song;
  final PostMusicPlayer player;

  @override
  Widget build(BuildContext context) {
    final tint = songTint(song);
    final image = songArtUrl(song);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Material(
        color: tint,
        borderRadius: BorderRadius.circular(40),
        elevation: 10,
        shadowColor: Colors.black,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => player.toggle(context, player.key!, song),
          child: SizedBox(
            height: 80,
            child: Row(children: [
              const SizedBox(width: 8),
              _Vinyl(spinning: player.playing, size: 64, label: image),
              const SizedBox(width: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 62,
                  height: 62,
                  child: image == null
                      ? const ColoredBox(color: Colors.black26, child: Icon(Icons.music_note_rounded, color: Colors.white70))
                      : phlioNetworkImage(image, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const ColoredBox(color: Colors.black26)),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${song['title']}'.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: .3)),
                  const SizedBox(height: 3),
                  Text('${song['artist']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: .72), fontSize: 14.5, fontWeight: FontWeight.w600)),
                ]),
              ),
              IconButton(
                tooltip: player.playing ? 'Pause' : 'Play',
                onPressed: () => player.toggle(context, player.key!, song),
                icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 34),
              ),
              const SizedBox(width: 8),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A black record with fine grooves and the cover as its label; spins while
/// the song plays.
class _Vinyl extends StatefulWidget {
  const _Vinyl({required this.spinning, required this.size, this.label});
  final bool spinning;
  final double size;
  final String? label;
  @override
  State<_Vinyl> createState() => _VinylState();
}

class _VinylState extends State<_Vinyl> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(seconds: 4));

  @override
  void initState() {
    super.initState();
    if (widget.spinning) c.repeat();
  }

  @override
  void didUpdateWidget(_Vinyl old) {
    super.didUpdateWidget(old);
    if (widget.spinning && !c.isAnimating) c.repeat();
    if (!widget.spinning && c.isAnimating) c.stop();
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
        turns: c,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(alignment: Alignment.center, children: [
            CustomPaint(size: Size.square(widget.size), painter: _VinylPainter()),
            if (widget.label != null)
              ClipOval(
                child: SizedBox(
                  width: widget.size * .36,
                  height: widget.size * .36,
                  child: phlioNetworkImage(widget.label!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox()),
                ),
              ),
            Container(
              width: widget.size * .06,
              height: widget.size * .06,
              decoration: const BoxDecoration(color: Colors.black, shape: BoxShape.circle),
            ),
          ]),
        ),
      );
}

class _VinylPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF050505));
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .6
      ..color = Colors.white.withValues(alpha: .07);
    for (var k = r * .42; k < r * .96; k += 2.6) {
      canvas.drawCircle(c, k, groove);
    }
    // Light catching the grooves, and two specks so the spin shows.
    final shine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * .5
      ..color = Colors.white.withValues(alpha: .05);
    canvas.drawArc(Rect.fromCircle(center: c, radius: r * .7), -2.4, .7, false, shine);
    final speck = Paint()..color = Colors.white;
    canvas.drawCircle(c + Offset(-r * .62, -r * .12), r * .06, speck);
    canvas.drawCircle(c + Offset(r * .6, r * .24), r * .05, speck);
  }

  @override
  bool shouldRepaint(_VinylPainter old) => false;
}

/// Animated equaliser bars (the "now playing" mark).
class _Bars extends StatefulWidget {
  const _Bars({required this.size});
  final double size;
  @override
  State<_Bars> createState() => _BarsState();
}

class _BarsState extends State<_Bars> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SongBars(animation: c, size: widget.size, color: const Color(0xFF9CC7FF));
}

/// Three bars bouncing at different rates. Public so the picker can use it.
class SongBars extends AnimatedWidget {
  const SongBars({required Animation<double> animation, this.size = 14, this.color = Colors.white, super.key})
      : super(listenable: animation);
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final v = (listenable as Animation<double>).value;
    double h(double phase) => .3 + .7 * (0.5 + 0.5 * math.sin((v + phase) * math.pi * 2)).abs();
    return SizedBox(
      width: size,
      height: size,
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (final p in const [0.0, .37, .71])
          Container(
            width: size * .22,
            height: size * h(p),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(size)),
          ),
      ]),
    );
  }
}

