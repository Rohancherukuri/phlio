// Phlio Stream · Music — song info: everything open sources know about a
// song, over its full-bleed artwork.
//
// For Audius tracks the Phlio backend merges, in one call
// (`GET /music/audius/details/{id}`):
//  * Audius — genre, mood, tags, description, release date, BPM, key, ISRC,
//    licence, plays / likes / reposts / comments and the artist profile;
//  * LRCLIB — synced (LRC) and plain lyrics;
//  * MusicBrainz — album, label, first release, ISRCs and community tags.
// Lyrics found here are saved to the song so Now playing shows them too.
// Library and device songs show their own tags, with an LRCLIB lyrics search.

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/di/service_locator.dart';
import '../../../core/network/api_client.dart';
import '../../../shared/content/stream_art.dart';
import 'music_library.dart' show formatDuration;
import 'music_lyrics.dart';
import 'music_models.dart';
import 'music_player.dart';
import 'music_ui.dart';
import 'open_music_api.dart' show compactCount, openAudiusArtist;

/// Song details for an Audius track id (kept for the session once loaded).
final songDetailsProvider = FutureProvider.family<Map<String, dynamic>?, String>((ref, id) async {
  final res = await getIt<ApiClient>().dio.get<dynamic>('/music/audius/details/$id');
  final d = res.data;
  return d is Map ? Map<String, dynamic>.from(d) : null;
});

/// Opens song info for [t].
Future<void> openSongDetails(BuildContext context, Track t) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SongDetailsScreen(track: t)));

/// Song info over the song's artwork, in black label boxes.
class SongDetailsScreen extends ConsumerStatefulWidget {
  const SongDetailsScreen({required this.track, super.key});
  final Track track;
  @override
  ConsumerState<SongDetailsScreen> createState() => _SongDetailsScreenState();
}

class _SongDetailsScreenState extends ConsumerState<SongDetailsScreen> {
  bool _finding = false;
  String? _lyricsNote;

  Track get t => widget.track;
  bool get _online => t.isAudius && (t.ref ?? '').isNotEmpty;

  Future<void> _findLyrics() async {
    setState(() {
      _finding = true;
      _lyricsNote = null;
    });
    try {
      final text = await downloadLyrics(t);
      if (!mounted) return;
      if (text == null || text.trim().isEmpty) {
        setState(() => _lyricsNote = 'No lyrics found for this song.');
      } else {
        ref.read(musicStoreProvider).setLyrics(t.id, text);
      }
    } catch (_) {
      if (mounted) setState(() => _lyricsNote = 'Could not reach the lyrics service.');
    } finally {
      if (mounted) setState(() => _finding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(musicPlayerProvider);
    final store = ref.watch(musicStoreProvider);
    final details = _online ? ref.watch(songDetailsProvider(t.ref!)) : const AsyncValue<Map<String, dynamic>?>.data(null);
    final d = details.valueOrNull;
    // Lyrics from the details call are saved with the song (once).
    final fetched = d?['lyrics'];
    if (fetched is Map && store.lyrics[t.id] == null) {
      final text = ((fetched['synced'] as String?)?.trim().isNotEmpty == true ? fetched['synced'] : fetched['plain']) as String?;
      if (text != null && text.trim().isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ref.read(musicStoreProvider).setLyrics(t.id, text);
        });
      }
    }
    final raw = store.lyrics[t.id];
    final lines = raw == null ? const <LyricLine>[] : parseLyrics(raw);
    final synced = lines.isNotEmpty && lines.first.at != null;
    final current = player.current?.id == t.id;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(fit: StackFit.expand, children: [
          Artwork(track: t, radius: 0),
          const ColoredBox(color: Color(0x99000000)),
          SafeArea(
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
              Row(children: [
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
                const Spacer(),
                const LabelBox('SONG INFO', size: 11, weight: FontWeight.w900, letterSpacing: 1.6),
              ]),
              const SizedBox(height: 90),
              LabelStack([
                LabelBox(t.title, size: 26, weight: FontWeight.w800, maxLines: 2),
                LabelBox(t.artist, size: 16, weight: FontWeight.w600),
                if ((d?['recording'] as Map?)?['album'] != null)
                  LabelBox('${(d!['recording'] as Map)['album']}', size: 13, weight: FontWeight.w500),
              ]),
              const SizedBox(height: 18),
              _playRow(player, current),
              if (details.isLoading)
                const Padding(
                  padding: EdgeInsets.only(top: 14),
                  child: Align(alignment: Alignment.centerLeft, child: LabelBox('Looking up song info…', size: 12)),
                ),
              if (details.hasError)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: GestureDetector(
                      onTap: () => ref.invalidate(songDetailsProvider(t.ref!)),
                      child: const LabelBox('Song info is unavailable right now · Retry', size: 12),
                    ),
                  ),
                ),
              if (_text(d?['description']) != null) ...[
                const SizedBox(height: 18),
                _Panel(title: 'Behind this track', child: Text(_text(d!['description'])!, style: _body)),
              ],
              const SizedBox(height: 18),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final (k, v) in _facts(d, store)) _Fact(k, v)]),
              if (_tags(d).isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final tag in _tags(d)) LabelBox('#$tag', size: 12, background: Colors.white, color: Colors.black),
                ]),
              ],
              if (d?['artist'] is Map) ...[
                const SizedBox(height: 18),
                _artist(d!['artist'] as Map),
              ],
              const SizedBox(height: 18),
              _Panel(
                title: 'Lyrics',
                trailing: synced ? const LabelBox('SYNCED', size: 10, weight: FontWeight.w900, background: Colors.white, color: Colors.black) : null,
                child: lines.isNotEmpty
                    ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(lines.map((l) => l.text).join('\n'), style: _body.copyWith(height: 1.55, fontSize: 15)),
                        const SizedBox(height: 10),
                        Text(
                          (d?['lyrics'] as Map?)?['source'] == 'LRCLIB' ? 'Lyrics from LRCLIB' : 'Saved with this song',
                          style: _small,
                        ),
                      ])
                    : (d?['lyrics'] as Map?)?['instrumental'] == true
                        ? const Text('Instrumental', style: _body)
                        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(_lyricsNote ?? (details.isLoading ? 'Looking for lyrics…' : 'No lyrics yet.'), style: _body),
                            if (!details.isLoading)
                              TextButton.icon(
                                style: TextButton.styleFrom(foregroundColor: Colors.white, padding: EdgeInsets.zero),
                                onPressed: _finding ? null : _findLyrics,
                                icon: _finding
                                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                    : const Icon(Icons.search_rounded),
                                label: const Text('Search LRCLIB'),
                              ),
                          ]),
              ),
              if (d?['recording'] is Map) ...[
                const SizedBox(height: 18),
                _recording(d!['recording'] as Map),
              ],
              const SizedBox(height: 18),
              Text(
                _online
                    ? 'Song data from Audius, lyrics from LRCLIB, release data from MusicBrainz (CC0).'
                    : 'Details from your library tags. Lyrics from LRCLIB.',
                style: _small,
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _playRow(MusicPlayer player, bool current) => Row(children: [
        PlayRingButton(
          playing: current && player.playing,
          size: 58,
          onTap: () {
            HapticFeedback.selectionClick();
            current ? player.toggle() : player.playTracks([t]);
          },
        ),
        const SizedBox(width: 12),
        Expanded(
          child: StreamBuilder<Duration>(
            stream: current ? player.positionStream : const Stream<Duration>.empty(),
            builder: (_, snap) {
              final total = current ? player.duration : t.duration;
              final pos = current ? (snap.data ?? Duration.zero) : Duration.zero;
              final f = total.inMilliseconds <= 0 ? 0.0 : (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                StreamWaveform(
                  seed: t.id,
                  progress: f,
                  height: 52,
                  onSeek: current ? (v) => player.seek(total * v) : null,
                ),
                const SizedBox(height: 4),
                LabelBox('${formatDuration(pos)} / ${formatDuration(total)}', size: 11, weight: FontWeight.w600),
              ]);
            },
          ),
        ),
      ]);

  Widget _artist(Map a) {
    final pic = a['picture'] as String?;
    final followers = a['followers'] as num?;
    return GestureDetector(
      onTap: (a['id'] as String?)?.isNotEmpty == true ? () => openAudiusArtist(context, a['id'] as String) : null,
      child: ColoredBox(
        color: Colors.black,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            ClipOval(
              child: SizedBox(
                width: 52,
                height: 52,
                child: pic == null
                    ? const ColoredBox(color: Color(0xFF202A3A), child: Icon(Icons.person_rounded, color: Colors.white54))
                    : Image.network(pic, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF202A3A))),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text('${a['name'] ?? t.artist}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
                  ),
                  if (a['verified'] == true) const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.verified_rounded, size: 16, color: Colors.white),
                  ),
                ]),
                Text(
                  [
                    if (a['handle'] != null) '@${a['handle']}',
                    if (followers != null) '${compactCount(followers.toInt())} followers',
                    if (a['location'] != null) '${a['location']}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _small,
                ),
                if (_text(a['bio']) != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_text(a['bio'])!, maxLines: 3, overflow: TextOverflow.ellipsis, style: _body.copyWith(fontSize: 13)),
                  ),
              ]),
            ),
            if ((a['id'] as String?)?.isNotEmpty == true) const Icon(Icons.chevron_right_rounded, color: Colors.white70),
          ]),
        ),
      ),
    );
  }

  Widget _recording(Map r) => _Panel(
        title: 'Release',
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (k, v) in [
            ('Album', r['album']),
            ('Type', r['album_type']),
            ('First released', r['first_release']),
            ('Label', r['label']),
            ('Country', r['country']),
            ('ISRC', (r['isrcs'] as List?)?.join(', ')),
          ])
            if (_text(v) != null) _Fact(k, _text(v)!, light: true),
          if ((r['tags'] as List?)?.isNotEmpty == true)
            _Fact('MusicBrainz tags', (r['tags'] as List).take(6).join(', '), light: true),
        ]),
      );

  List<(String, String)> _facts(Map<String, dynamic>? d, MusicStore store) {
    final stats = (d?['stats'] as Map?) ?? const {};
    String? n(Object? v) => v is num ? compactCount(v.toInt()) : null;
    final bpm = d?['bpm'];
    return [
      for (final (k, v) in [
        ('Genre', _text(d?['genre']) ?? (t.genre.isEmpty ? null : t.genre)),
        ('Album', _text(t.album)),
        ('Mood', _text(d?['mood'])),
        ('BPM', bpm is num ? bpm.round().toString() : null),
        ('Key', _text(d?['key'])),
        ('Length', t.durationMs > 0 ? formatDuration(t.duration) : null),
        ('Released', _date(_text(d?['release_date'])) ?? t.year?.toString()),
        ('Plays', n(stats['play']) ?? (t.plays == null ? null : compactCount(t.plays!))),
        ('Likes', n(stats['favorite'])),
        ('Reposts', n(stats['repost'])),
        ('Comments', n(stats['comment'])),
        ('ISRC', _text(d?['isrc'])),
        ('Licence', _text(d?['license'])),
        ('Your plays', '${store.playCounts[t.id] ?? 0}'),
        ('Source', t.isDevice ? 'This device' : t.isAudius ? 'Audius' : 'Phlio Stream'),
        ('Location', _text(t.isDevice ? t.uri : t.folder)),
      ])
        if (v != null && v.isNotEmpty) (k, v),
    ];
  }

  List<String> _tags(Map<String, dynamic>? d) => [
        for (final x in (d?['tags'] as List?) ?? const []) if ('$x'.trim().isNotEmpty) '$x'.trim(),
      ];
}

String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

/// "2021-05-01T…" → "1 May 2021".
String? _date(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  if (d == null) return iso;
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

const _body = TextStyle(color: Colors.white, fontSize: 14, height: 1.4);
const _small = TextStyle(color: Colors.white60, fontSize: 11.5);

/// A black panel with a heading.
class _Panel extends StatelessWidget {
  const _Panel({required this.title, required this.child, this.trailing});
  final String title;
  final Widget child;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Colors.black,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
              ),
              if (trailing != null) trailing!,
            ]),
            const SizedBox(height: 8),
            child,
          ]),
        ),
      );
}

/// One fact: small caps label over the value, in a box.
class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, {this.light = false});
  final String label, value;
  final bool light;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: light ? const Color(0xFF181818) : Colors.black,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label.toUpperCase(),
                style: const TextStyle(color: Colors.white54, fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
            const SizedBox(height: 2),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Text(value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      );
}
