// Song picker, after Instagram's: search, For you / Trending / Saved /
// Original audio, a list with bookmarks, and a selection bar at the bottom
// on the song's own colour. Tapping a song plays it; the scissors open the
// trimmer, a waveform you drag under a fixed window (15, 30 or 60 s) to
// choose the part that plays. The tick returns the song with `clip_start`
// and `clip_length` (seconds).
//
// The catalogue is Audius through Phlio's backend (full tracks that play
// here). `source: 'spotify'` lists the person's Spotify instead (link-only,
// needs a connection), for the profile and notes that ask for Spotify.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/di/service_locator.dart';
import '../../core/network/api_client.dart';
import '../../features/authentication/presentation/controllers/auth_controller.dart';
import 'package:phlio/core/network/media_cache.dart';
import 'post_music.dart';

final musicApiProvider = Provider<Dio>((ref) => getIt<ApiClient>().dio);
final selectedSongProvider = FutureProvider.autoDispose.family<Map?, String>((ref, context) async {
  ref.watch(authControllerProvider.select((v) => v.valueOrNull?.id));
  return (await ref.watch(musicApiProvider).get('/music/selection', queryParameters: {'context': context})).data
      as Map?;
});

String musicError(Object e) {
  if (e is DioException && e.response?.data is Map) {
    final data = e.response!.data as Map;
    if (data['detail'] is String) return data['detail'] as String;
  }
  return 'Music could not be loaded. Please try again.';
}

const _sheet = Color(0xFF1E1F24);
const _field = Color(0xFF2C2D33);
const _trimYellow = Color(0xFFFFD43B);

/// Picks a song. Returns the song (with `clip_start` / `clip_length` for
/// songs that play here), `{'device_audio': true}` when [allowDeviceAudio]
/// and the person chose a file from their phone, or null.
Future<Map?> showSongPicker(BuildContext context, {String source = 'phlio', bool allowDeviceAudio = false}) =>
    showModalBottomSheet<Map>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: _sheet,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (_) => SongPicker(source: source, allowDeviceAudio: allowDeviceAudio),
    );

class SongPicker extends ConsumerStatefulWidget {
  const SongPicker({super.key, this.source = 'phlio', this.allowDeviceAudio = false});
  final String source;
  final bool allowDeviceAudio;
  @override
  ConsumerState<SongPicker> createState() => _SongPickerState();
}

class _SongPickerState extends ConsumerState<SongPicker> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final search = TextEditingController();
  Timer? debounce;
  final items = <Map>[];
  String tab = 'for_you';
  String? error;
  bool reconnectRequired = false;
  bool loading = true, connecting = false, connected = false, more = false;
  int generation = 0;
  final saving = <String>{};

  // Selection and preview.
  final player = AudioPlayer();
  late final AnimationController bars = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  Map? selected;
  bool playing = false, buffering = false, trimming = false;
  double clipStart = 0, clipLength = 30, position = 0;
  final _subs = <StreamSubscription>[];

  bool get spotify => widget.source == 'spotify';
  Dio get api => ref.read(musicApiProvider);
  double get songSeconds => ((selected?['duration_ms'] as num?)?.toDouble() ?? 0) / 1000;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subs
      ..add(player.onPlayerStateChanged.listen((s) {
        if (!mounted) return;
        final now = s == PlayerState.playing;
        if (now != playing) {
          setState(() => playing = now);
          now ? bars.repeat() : bars.stop();
        }
      }))
      ..add(player.onPositionChanged.listen((p) {
        if (!mounted) return;
        final secs = p.inMilliseconds / 1000;
        if (secs >= clipStart + clipLength - .05) {
          unawaited(player.seek(_ms(clipStart)));
        }
        setState(() => position = secs);
      }))
      ..add(player.onPlayerComplete.listen((_) => _playFrom(clipStart)));
    load();
  }

  @override
  void dispose() {
    generation++;
    debounce?.cancel();
    search.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    player.dispose();
    bars.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (spotify) load();
    } else if (playing) {
      player.pause();
    }
  }

  Duration _ms(double s) => Duration(milliseconds: (s * 1000).round());

  Future<void> load({bool next = false}) async {
    final request = ++generation;
    setState(() {
      loading = true;
      error = null;
      if (!next) items.clear();
    });
    try {
      if (spotify) {
        final status = (await api.get('/music/status')).data as Map;
        if (!mounted || request != generation) return;
        connected = status['connected'] == true;
        if (!connected && (search.text.isNotEmpty || tab == 'for_you')) {
          setState(() => loading = false);
          return;
        }
      }
      if (tab == 'original' && search.text.trim().isEmpty) {
        setState(() => loading = false);
        return;
      }
      final result = (await api.get('/music/tracks', queryParameters: {
        'q': search.text.trim(),
        'tab': tab,
        'offset': next ? items.length : 0,
        'source': widget.source,
      }))
          .data as Map;
      if (!mounted || request != generation) return;
      setState(() {
        items.addAll((result['items'] as List).cast<Map>());
        more = result['has_more'] == true;
        loading = false;
      });
    } catch (e) {
      if (mounted && request == generation) {
        setState(() {
          error = musicError(e);
          reconnectRequired = e is DioException && e.response?.statusCode == 409;
          loading = false;
        });
      }
    }
  }

  Future<void> connect() async {
    setState(() => connecting = true);
    try {
      final result = (await api.post('/music/connect')).data as Map;
      if (!await launchUrl(Uri.parse(result['url'] as String), mode: LaunchMode.externalApplication)) {
        throw StateError('Browser unavailable');
      }
    } catch (e) {
      if (mounted) setState(() => error = musicError(e));
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  Future<void> save(Map song) async {
    final id = song['id'] as String;
    if (!saving.add(id)) return;
    HapticFeedback.selectionClick();
    setState(() {});
    try {
      if (song['saved'] == true) {
        await api.delete('/music/saved/$id');
      } else {
        await api.put('/music/saved', data: {'id': id});
      }
      if (mounted) setState(() => song['saved'] = song['saved'] != true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(musicError(e))));
    } finally {
      saving.remove(id);
      if (mounted) setState(() {});
    }
  }

  // -- preview ---------------------------------------------------------------

  /// Tap a song: select it and play from a good starting point. Tap it
  /// again: pause or resume.
  Future<void> choose(Map song) async {
    HapticFeedback.selectionClick();
    if (identical(song, selected) || (selected != null && song['id'] == selected!['id'])) {
      return togglePlay();
    }
    final secs = ((song['duration_ms'] as num?)?.toDouble() ?? 0) / 1000;
    setState(() {
      selected = song;
      clipLength = secs <= 0 ? 30.0 : math.min(30.0, secs);
      // Like Instagram, start a little way in (where songs usually lift).
      clipStart = secs > clipLength + 20 ? (secs * .3).clamp(0.0, secs - clipLength).roundToDouble() : 0.0;
      position = clipStart;
      trimming = false;
    });
    await _playFrom(clipStart, fresh: true);
  }

  Future<void> _playFrom(double at, {bool fresh = false}) async {
    final song = selected;
    final url = song == null ? null : playableSongUrl(song);
    if (url == null) {
      await player.stop();
      return;
    }
    setState(() => buffering = fresh);
    try {
      if (fresh) await player.stop();
      await player.play(UrlSource(url), position: _ms(at));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('This song can\'t play right now. Try another one.')));
      }
    } finally {
      if (mounted) setState(() => buffering = false);
    }
  }

  Future<void> togglePlay() async {
    if (selected == null || playableSongUrl(selected!) == null) return;
    if (playing) {
      await player.pause();
    } else if (position < clipStart || position >= clipStart + clipLength) {
      await _playFrom(clipStart);
    } else {
      await player.resume();
    }
  }

  void done() {
    final song = selected;
    if (song == null) return;
    HapticFeedback.mediumImpact();
    Navigator.pop(context, {
      ...song,
      if (playableSongUrl(song) != null) ...{
        'clip_start': double.parse(clipStart.toStringAsFixed(2)),
        'clip_length': clipLength,
      },
    });
  }

  // -- layout -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final barSpace = selected == null ? 0.0 : (trimming ? 300.0 : 110.0);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .9,
      child: SafeArea(
        top: false,
        child: Stack(children: [
          Column(children: [
            const SizedBox(height: 10),
            Container(
                width: 40, height: 4, decoration: BoxDecoration(color: Colors.white30, borderRadius: BorderRadius.circular(8))),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
              child: TextField(
                controller: search,
                textInputAction: TextInputAction.search,
                onChanged: (_) {
                  debounce?.cancel();
                  debounce = Timer(const Duration(milliseconds: 350), () => load());
                },
                style: const TextStyle(color: Colors.white, fontSize: 17),
                decoration: InputDecoration(
                  hintText: 'Search…',
                  hintStyle: const TextStyle(color: Colors.white54, fontSize: 17),
                  prefixIcon: const Icon(Icons.search_rounded, color: Colors.white70, size: 26),
                  filled: true,
                  fillColor: _field,
                  contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
              ),
            ),
            SizedBox(
              height: 44,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
                for (final entry in const {
                  'for_you': 'For you',
                  'trending': 'Trending',
                  'saved': 'Saved',
                  'original': 'Original audio',
                }.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _TabChip(
                      label: entry.value,
                      on: tab == entry.key,
                      onTap: () {
                        if (tab == entry.key) return;
                        HapticFeedback.selectionClick();
                        tab = entry.key;
                        search.clear();
                        load();
                      },
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 8),
            Expanded(child: _body(barSpace)),
          ]),
          if (selected != null)
            Positioned(left: 12, right: 12, bottom: 10, child: _selectionBar(selected!)),
        ]),
      ),
    );
  }

  Widget _body(double barSpace) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            TextButton(onPressed: () => load(), child: const Text('Try again')),
            if (reconnectRequired)
              TextButton(onPressed: connecting ? null : connect, child: const Text('Connect Spotify')),
          ]),
        ),
      );
    }
    if (tab == 'original' && search.text.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(color: _field, shape: BoxShape.circle),
              child: const Icon(Icons.graphic_eq_rounded, color: Colors.white, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              widget.allowDeviceAudio
                  ? 'Use a sound from your phone: a voice note, a beat or your own song.'
                  : 'Original audio comes from the video or audio file you upload.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 15, height: 1.4),
            ),
            if (widget.allowDeviceAudio) ...[
              const SizedBox(height: 18),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
                onPressed: () => Navigator.pop(context, {'device_audio': true}),
                icon: const Icon(Icons.audio_file_rounded),
                label: const Text('Choose an audio file', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ]),
        ),
      );
    }
    if (spotify && !connected && (tab == 'for_you' || search.text.isNotEmpty)) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.library_music_outlined, size: 40, color: Colors.white70),
          const SizedBox(height: 16),
          const Text('Find your music on Spotify', style: TextStyle(color: Colors.white)),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: connecting ? null : connect,
              child: Text(connecting ? 'Opening Spotify…' : 'Connect Spotify')),
          TextButton(onPressed: () => load(), child: const Text('I have connected — refresh')),
        ]),
      );
    }
    if (loading && items.isEmpty) return const Center(child: CircularProgressIndicator());
    if (items.isEmpty) {
      return Center(
        child: Text(tab == 'saved' ? 'Songs you bookmark show up here.' : 'No songs here yet. Try searching for an artist.',
            style: const TextStyle(color: Colors.white60)),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.only(bottom: barSpace + 16),
      itemCount: items.length + (more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == items.length) {
          if (!loading) WidgetsBinding.instance.addPostFrameCallback((_) => load(next: true));
          return const Padding(
              padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final song = items[index];
        final on = selected != null && selected!['id'] == song['id'];
        return _SongRow(
          song: song,
          selected: on,
          bars: on && playing ? bars : null,
          saving: saving.contains(song['id']),
          onTap: () => choose(song),
          onSave: () => save(song),
        );
      },
    );
  }

  Widget _selectionBar(Map song) {
    final tint = Color.lerp(songTint(song), Colors.black, .12)!;
    final image = song['image_url'] as String?;
    final canPlay = playableSongUrl(song) != null;
    return Material(
      color: tint,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      elevation: 12,
      shadowColor: Colors.black,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              GestureDetector(
                onTap: canPlay ? togglePlay : null,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 56,
                    height: 56,
                    child: Stack(fit: StackFit.expand, children: [
                      if (image != null)
                        phlioNetworkImage(image, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox())
                      else
                        const ColoredBox(color: Colors.black26),
                      if (canPlay) ...[
                        const ColoredBox(color: Color(0x55000000)),
                        Center(
                          child: buffering
                              ? const SizedBox(
                                  width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                              : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                  color: Colors.white, size: 34, semanticLabel: playing ? 'Pause' : 'Play'),
                        ),
                      ],
                    ]),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Flexible(
                      child: Text('${song['title']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600)),
                    ),
                    if (song['explicit'] == true) ...[const SizedBox(width: 7), const ExplicitBadge()],
                  ]),
                  const SizedBox(height: 6),
                  if (trimming)
                    _Overview(
                      total: songSeconds,
                      start: clipStart,
                      length: clipLength,
                      playhead: position,
                      onSeek: (s) {
                        setState(() => clipStart = s);
                        _playFrom(s);
                      },
                    )
                  else
                    Text(canPlay ? '${song['artist']}' : '${song['artist']} · opens on Spotify',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white.withValues(alpha: .75), fontSize: 15)),
                ]),
              ),
              const SizedBox(width: 8),
              if (canPlay)
                _BarButton(
                  tooltip: trimming ? 'Done trimming' : 'Trim the song',
                  on: trimming,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => trimming = !trimming);
                    if (trimming && !playing) _playFrom(clipStart);
                  },
                  child: const _ScissorsIcon(),
                ),
              _BarButton(
                tooltip: 'Use this song',
                onTap: done,
                child: const Icon(Icons.check_rounded, color: Colors.white, size: 34),
              ),
            ]),
            if (trimming) ...[
              const SizedBox(height: 14),
              Row(children: [
                Text('${songClock(clipStart)} – ${songClock(clipStart + clipLength)}',
                    style: TextStyle(
                        color: Colors.white.withValues(alpha: .85),
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()])),
                const Spacer(),
                for (final s in const [15.0, 30.0, 60.0])
                  if (s <= math.max(15, songSeconds))
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: _LengthChip(
                        label: '${s.round()}s',
                        on: clipLength == s,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            clipLength = math.min(s, songSeconds > 0 ? songSeconds : s);
                            clipStart = clipStart.clamp(0, math.max(0, songSeconds - clipLength)).toDouble();
                          });
                          _playFrom(clipStart);
                        },
                      ),
                    ),
              ]),
              const SizedBox(height: 10),
              SizedBox(
                height: 150,
                child: _Trimmer(
                  seed: '${song['id']}',
                  total: songSeconds,
                  start: clipStart,
                  length: clipLength,
                  playhead: position,
                  onDrag: (s) => setState(() => clipStart = s),
                  onDragEnd: () => _playFrom(clipStart),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

// -- pieces ------------------------------------------------------------------

class _TabChip extends StatelessWidget {
  const _TabChip({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: on ? Colors.white : _field,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Center(
              child: Text(label,
                  style: TextStyle(color: on ? Colors.black : Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );
}

class _SongRow extends StatelessWidget {
  const _SongRow({
    required this.song,
    required this.selected,
    required this.bars,
    required this.saving,
    required this.onTap,
    required this.onSave,
  });
  final Map song;
  final bool selected, saving;
  final Animation<double>? bars;
  final VoidCallback onTap, onSave;

  @override
  Widget build(BuildContext context) {
    final ms = (song['duration_ms'] as num?)?.toInt() ?? 0;
    final image = song['image_url'] as String?;
    const accent = Color(0xFF9CC7FF);
    return Material(
      color: selected ? Colors.white.withValues(alpha: .07) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 9, 6, 9),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 58,
                height: 58,
                child: image == null
                    ? ColoredBox(color: songTint(song), child: const Icon(Icons.music_note_rounded, color: Colors.white70))
                    : phlioNetworkImage(image,
                        fit: BoxFit.cover, errorBuilder: (_, __, ___) => ColoredBox(color: songTint(song))),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  if (bars != null) ...[SongBars(animation: bars!, size: 15, color: accent), const SizedBox(width: 7)],
                  Flexible(
                    child: Text('${song['title']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: selected ? accent : Colors.white, fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                  if (song['explicit'] == true) ...[const SizedBox(width: 7), const ExplicitBadge()],
                ]),
                const SizedBox(height: 4),
                Text(
                  ms > 0 ? '${song['artist']} • ${songClock(ms / 1000)}' : '${song['artist']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFA9ABB3), fontSize: 15),
                ),
              ]),
            ),
            IconButton(
              tooltip: song['saved'] == true ? 'Remove from saved' : 'Save song',
              onPressed: saving ? null : onSave,
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                child: Icon(
                  song['saved'] == true ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                  key: ValueKey(song['saved'] == true),
                  color: Colors.white,
                  size: 30,
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A round 48 px button on the selection bar; [on] draws it as a white tile.
class _BarButton extends StatelessWidget {
  const _BarButton({required this.child, required this.onTap, required this.tooltip, this.on = false});
  final Widget child;
  final VoidCallback onTap;
  final String tooltip;
  final bool on;
  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: InkResponse(
          onTap: onTap,
          radius: 26,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 48,
            height: 48,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(color: on ? Colors.white : Colors.transparent, borderRadius: BorderRadius.circular(12)),
            child: Center(
              child: IconTheme(data: IconThemeData(color: on ? Colors.black : Colors.white), child: child),
            ),
          ),
        ),
      );
}

/// Scissors, drawn so they follow the icon colour (two rings and blades).
class _ScissorsIcon extends StatelessWidget {
  const _ScissorsIcon();
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size.square(30), painter: _ScissorsPainter(IconTheme.of(context).color ?? Colors.white));
}

class _ScissorsPainter extends CustomPainter {
  _ScissorsPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.width * .09
      ..strokeCap = StrokeCap.round;
    final w = s.width;
    // finger rings
    canvas.drawCircle(Offset(w * .25, w * .3), w * .15, p);
    canvas.drawCircle(Offset(w * .25, w * .72), w * .15, p);
    // blades crossing at the pivot, opening to the right
    canvas.drawLine(Offset(w * .37, w * .38), Offset(w * .88, w * .74), p);
    canvas.drawLine(Offset(w * .37, w * .64), Offset(w * .88, w * .26), p);
    canvas.drawCircle(Offset(w * .6, w * .52), w * .035, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ScissorsPainter old) => old.color != color;
}

class _LengthChip extends StatelessWidget {
  const _LengthChip({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: on ? Colors.white : Colors.white.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(label,
              style: TextStyle(color: on ? Colors.black : Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800)),
        ),
      );
}

/// The whole song as a thin line: the chosen part in white between two
/// yellow knobs, and the playhead. Tap or drag to move the part.
class _Overview extends StatelessWidget {
  const _Overview({
    required this.total,
    required this.start,
    required this.length,
    required this.playhead,
    required this.onSeek,
  });
  final double total, start, length, playhead;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        double x(double s) => total <= 0 ? 0 : (s / total).clamp(0.0, 1.0) * w;
        void seek(double dx) {
          if (total <= 0) return;
          final s = (dx / w * total - length / 2).clamp(0.0, math.max(0.0, total - length));
          onSeek(s.roundToDouble());
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => seek(d.localPosition.dx),
          child: SizedBox(
            height: 18,
            child: Stack(clipBehavior: Clip.none, alignment: Alignment.centerLeft, children: [
              Container(height: 3, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
              Positioned(
                left: x(start),
                width: math.max(4.0, x(start + length) - x(start)),
                child: Container(height: 5, decoration: BoxDecoration(color: Colors.white70, borderRadius: BorderRadius.circular(3))),
              ),
              for (final s in [start, start + length])
                Positioned(left: x(s) - 6, child: const _Knob(color: _trimYellow, size: 12)),
              if (playhead > start && playhead < start + length)
                Positioned(left: x(playhead) - 4, child: const _Knob(color: Colors.white, size: 8)),
            ]),
          ),
        );
      });
}

class _Knob extends StatelessWidget {
  const _Knob({required this.color, required this.size});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) =>
      Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

/// Instagram's trimmer: the song's waveform scrolls under a fixed window
/// marked by two dotted yellow lines. Inside the window the bars are bright
/// (the played part fully white); outside they are dim.
class _Trimmer extends StatelessWidget {
  const _Trimmer({
    required this.seed,
    required this.total,
    required this.start,
    required this.length,
    required this.playhead,
    required this.onDrag,
    required this.onDragEnd,
  });
  final String seed;
  final double total, start, length, playhead;
  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        const inset = 46.0;
        final windowW = math.max(40.0, w - inset * 2);
        final pxPerSec = windowW / math.max(1, length);
        final maxStart = math.max(0.0, total - length);
        return Semantics(
          label: 'Song part from ${songClock(start)} to ${songClock(start + length)}',
          slider: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (d) {
              final next = (start - d.delta.dx / pxPerSec).clamp(0.0, maxStart);
              if (next != start) onDrag(next);
            },
            onHorizontalDragEnd: (_) {
              HapticFeedback.selectionClick();
              onDragEnd();
            },
            child: CustomPaint(
              size: Size(w, box.maxHeight),
              painter: _WavePainter(
                seed: seed.hashCode,
                total: total,
                start: start,
                length: length,
                playhead: playhead,
                inset: inset,
                pxPerSec: pxPerSec,
              ),
            ),
          ),
        );
      });
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.seed,
    required this.total,
    required this.start,
    required this.length,
    required this.playhead,
    required this.inset,
    required this.pxPerSec,
  });
  final int seed;
  final double total, start, length, playhead, inset, pxPerSec;

  /// A smooth, song-like loudness for bar [i] (repeatable per song).
  double _amp(int i) {
    double n(int k) {
      var x = (k * 374761393 + seed * 668265263) & 0x7fffffff;
      x = ((x ^ (x >> 13)) * 1274126177) & 0x7fffffff;
      return (x % 1000) / 1000;
    }

    final beat = .55 + .45 * math.sin(i * .9) * math.sin(i * .13 + seed % 7);
    return (.18 + .82 * (.55 * n(i) + .45 * beat.abs())).clamp(.12, 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const step = 11.0, barW = 5.0;
    final mid = size.height / 2;
    final maxH = size.height * .62;
    final left = inset, right = size.width - inset;
    final offset = start * pxPerSec;
    final first = math.max(0, ((offset - left) / step).floor());
    final last = total <= 0 ? 0 : ((offset + size.width) / step).ceil();
    final dim = Paint()..color = Colors.white.withValues(alpha: .2);
    final lit = Paint()..color = Colors.white.withValues(alpha: .55);
    final played = Paint()..color = Colors.white;
    final playX = left + (playhead - start) * pxPerSec;
    for (var i = first; i <= last; i++) {
      final x = left + i * step - offset;
      if (x < -barW || x > size.width) continue;
      if ((i * step) / pxPerSec > total) break;
      final h = maxH * _amp(i);
      final inWindow = x >= left - .5 && x + barW <= right + .5;
      final paint = !inWindow ? dim : (x + barW / 2 <= playX ? played : lit);
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x, mid - h / 2, barW, h), const Radius.circular(3)), paint);
    }
    // Dotted yellow window edges.
    final dot = Paint()..color = _trimYellow;
    for (final ex in [left - 6, right + 6]) {
      for (var y = mid - maxH / 2 - 14; y <= mid + maxH / 2 + 14; y += 7) {
        canvas.drawCircle(Offset(ex, y), 2.1, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.start != start || old.playhead != playhead || old.length != length || old.total != total || old.seed != seed;
}

// -- song on a post / note / profile --------------------------------------------

class SongSelectionField extends ConsumerWidget {
  const SongSelectionField({super.key, required this.contextName});
  final String contextName;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(selectedSongProvider(contextName));
    final song = selected.valueOrNull;
    return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.music_note),
        title: Text(song?['title'] as String? ?? 'Add a song'),
        subtitle: Text(song?['artist'] as String? ?? 'Choose a song'),
        trailing: song == null
            ? const Icon(Icons.chevron_right)
            : IconButton(
                tooltip: 'Remove song',
                icon: const Icon(Icons.close),
                onPressed: () async {
                  try {
                    await ref
                        .read(musicApiProvider)
                        .delete('/music/selection', queryParameters: {'context': contextName});
                    ref.invalidate(selectedSongProvider(contextName));
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(musicError(e))));
                    }
                  }
                }),
        onTap: () async {
          final chosen = await showSongPicker(context);
          if (chosen == null || chosen['id'] == null || !context.mounted) return;
          try {
            await ref.read(musicApiProvider).put('/music/selection', data: {
              'id': chosen['id'],
              'context': contextName,
              if (chosen['clip_start'] != null) 'clip_start': chosen['clip_start'],
              if (chosen['clip_length'] != null) 'clip_length': chosen['clip_length'],
            });
            ref.invalidate(selectedSongProvider(contextName));
          } catch (e) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(musicError(e))));
          }
        });
  }
}

Future<void> showMusicDraft(BuildContext context, String kind) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${kind[0].toUpperCase()}${kind.substring(1)} music', style: Theme.of(context).textTheme.headlineSmall),
          SongSelectionField(contextName: kind),
          const Text('Your song choice is saved as a draft. It is not published yet.'),
          const SizedBox(height: 16)
        ])));

final contentSongProvider = FutureProvider.autoDispose.family<Map?, String>((ref, path) async {
  ref.watch(authControllerProvider.select((v) => v.valueOrNull?.id));
  return (await ref.watch(musicApiProvider).get('/music/content/$path')).data as Map?;
});

/// The song on a post, video or clip: a card with artwork and a play button
/// (Spotify songs open in Spotify).
class ContentSongBadge extends ConsumerWidget {
  const ContentSongBadge({super.key, required this.kind, required this.target});
  final String kind, target;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = ref.watch(contentSongProvider('$kind/$target')).valueOrNull;
    if (song == null) return const SizedBox.shrink();
    if (kind == 'post') {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: PostMusicCard(song: song, playKey: '$kind/$target'),
      );
    }
    // Videos and clips: a slim line (the video has its own sound).
    final key = '$kind/$target';
    final player = PostMusicPlayer.instance;
    return AnimatedBuilder(
      animation: player,
      builder: (context, _) {
        final on = player.isOn(key) && player.playing;
        return InkWell(
          onTap: () => player.toggle(context, key, song),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              const Icon(Icons.music_note_rounded, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text('${song['title']} · ${song['artist']}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
              ),
              Icon(
                  playableSongUrl(song) == null
                      ? Icons.open_in_new_rounded
                      : on
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                  size: 16),
            ]),
          ),
        );
      },
    );
  }
}

/// An uploaded song with a play button (kept for older callers).
class LocalPostSong extends StatelessWidget {
  const LocalPostSong({super.key, required this.song});
  final Map song;
  @override
  Widget build(BuildContext context) =>
      PostMusicCard(song: {...song, 'artist': song['artist'] ?? 'Original audio'}, playKey: 'local/${song['id']}');
}

