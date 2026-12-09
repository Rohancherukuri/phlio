import '../../features/profile/presentation/widgets/memories_screen.dart';
import '../../shared/moments/moments.dart';
import '../../features/social/presentation/widgets/moment_composer.dart';
import '../../features/profile/presentation/widgets/invite_friends.dart';
import '../../shared/music/song_picker.dart';
import '../../shared/music/stream_song_picker.dart';
import '../config/app_config.dart';
import '../../shared/appearance/appearance.dart';
import 'package:phlio/shared/content/content_surface.dart'
    show ContentLibraryGrid, showProfileShare;
import '../../features/profile/presentation/widgets/profile_editor_screen.dart';
import 'package:url_launcher/url_launcher.dart';
// Profile — the user's own page, an Instagram/Discord hybrid in Phlio's
// language:
//
//   avatar (tap: camera/gallery → crop → filter) · name & handle · bio ·
//   interest tags · posts/followers/following · profile song (1-minute
//   ambient loop, play/pause) · dashboard button · Edit/Share actions ·
//   Moments (highlights) row · content tabs:
//   Posts (Articles/Videos/Pics) · Reposts · Schedule · Clips
//
// Posts load by author and filter text articles, pictures, and uploaded videos.
// Logout lives in the dashboard overflow for this stage.

import 'dart:async';
import '../../features/profile/presentation/widgets/profile_posts.dart';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../design_system/colors.dart';
import '../../../design_system/radii.dart';
import '../../../design_system/spacing.dart';
import '../../../design_system/typography.dart';
import '../../../design_system/widgets/phlio_card.dart';
import '../../../design_system/widgets/phlio_fox.dart';
import 'account_switcher.dart';
import 'package:phlio/shared/social/discover_people.dart';
import '../../features/profile/presentation/widgets/profile_connections.dart';
import '../../features/authentication/presentation/controllers/auth_controller.dart';
import '../../features/profile/presentation/controllers/avatar_controller.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen>
    with SingleTickerProviderStateMixin {
  bool _discover = false;
  late final TabController _tabController =
      TabController(length: _tabs.length, vsync: this);

  static const _tabs = [
    'Posts',
    'Reposts',
    'Schedule',
    'Clips'
  ];

  // Profile song playback (a bundled ambient loop, or the user's song).
  final AudioPlayer _songPlayer = AudioPlayer();
  StreamSubscription<Duration>? _songPositionSub;
  bool _songPlaying = false;

  // Posts sub-tab (X-style dropdown): Articles / Videos / Pics.
  ProfilePostType _postsSubTab = ProfilePostType.all;

  @override
  void dispose() {
    _songPositionSub?.cancel();
    _tabController.dispose();
    _songPlayer.dispose();
    super.dispose();
  }

  Future<void> _toggleSong() async {
    final spotify = ref.read(selectedSongProvider('profile')).valueOrNull;
    if (spotify != null) {
      await launchUrl(Uri.parse(spotify['url'] as String),
          mode: LaunchMode.externalApplication);
      return;
    }
    if (_songPlaying) {
      await _songPlayer.stop();
      if (mounted) setState(() => _songPlaying = false);
      return;
    }
    try {
      final song = ref.read(avatarProvider);
      final customPath = song.songPath;
      final stream = song.streamSong;
      if (stream != null) {
        // A Phlio Stream track: the first minute, looping.
        await _songPlayer
            .play(UrlSource(AppConfig.mediaUrl('${stream['url']}')));
        _songPositionSub?.cancel();
        _songPositionSub = _songPlayer.onPositionChanged.listen((position) {
          if (position.inSeconds >= 60) _songPlayer.seek(Duration.zero);
        });
      } else if (customPath != null) {
        await _songPlayer.play(DeviceFileSource(customPath));
        // Loop inside the selected section, Instagram-style.
        final start = song.songStart;
        final end = song.songEnd > start ? song.songEnd : start + 60;
        if (start > 0)
          await _songPlayer
              .seek(Duration(milliseconds: (start * 1000).round()));
        _songPositionSub?.cancel();
        _songPositionSub = _songPlayer.onPositionChanged.listen((position) {
          final pos = position.inMilliseconds / 1000;
          if (pos >= end) {
            _songPlayer.seek(Duration(milliseconds: (start * 1000).round()));
          }
        });
      } else {
        await _songPlayer.play(AssetSource('audio/profile_song.wav'));
      }
      await _songPlayer.setReleaseMode(ReleaseMode.loop);
      if (mounted) setState(() => _songPlaying = true);
      _songPlayer.onPlayerComplete.listen((_) {
        if (mounted) setState(() => _songPlaying = false);
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not play the profile song.')),
      );
    }
  }

  Future<void> _openAvatarEditor() async {
    final source = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined,
                  color: PhlioColors.brandOrange),
              title: const Text('Take a photo'),
              onTap: () => Navigator.of(sheetContext).pop('camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined,
                  color: PhlioColors.brandViolet),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.of(sheetContext).pop('gallery'),
            ),
            if (ref.read(avatarProvider).hasAvatar)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded,
                    color: PhlioColors.danger),
                title: const Text('Remove photo'),
                onTap: () => Navigator.of(sheetContext).pop('remove'),
              ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    if (source == 'remove') {
      await ref.read(avatarProvider.notifier).clear();
      return;
    }

    try {
      final staged = await ref
          .read(avatarProvider.notifier)
          .pickAndCrop(camera: source == 'camera');
      if (staged == null || !mounted) return;
      ref.read(avatarProvider.notifier).stage(staged);
      await _openFilterPicker();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _openFilterPicker() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final avatar = ref.watch(avatarProvider);
          if (!avatar.hasAvatar) return const SizedBox.shrink();
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 4),
                  child: Text('Pick a filter', style: PhlioTypography.headline),
                ),
                SizedBox(
                  height: 150,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding:
                        const EdgeInsets.symmetric(horizontal: PhlioSpacing.lg),
                    children: [
                      for (var i = 0; i < kAvatarFilters.length; i++)
                        GestureDetector(
                          onTap: () =>
                              ref.read(avatarProvider.notifier).setFilter(i),
                          child: Padding(
                            padding:
                                const EdgeInsets.only(right: PhlioSpacing.md),
                            child: Column(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(2.5),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: avatar.filterIndex == i
                                          ? PhlioColors.brandOrange
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                  child: ClipOval(
                                    child: ColorFiltered(
                                      colorFilter: kAvatarFilters[i].matrix,
                                      child: Image.file(
                                        File(avatar.filePath!),
                                        width: 72,
                                        height: 72,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: PhlioSpacing.xs),
                                Text(kAvatarFilters[i].name,
                                    style: PhlioTypography.caption),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: const Text('Done'),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  String get _songTitle {
    final spotify = ref.watch(selectedSongProvider('profile')).valueOrNull;
    if (spotify != null) return spotify['title'] as String;
    final stream = ref.read(avatarProvider).streamSong;
    if (stream != null) return '${stream['title']}';
    final custom = ref.read(avatarProvider).songPath;
    if (custom == null) return 'Ambient Sketch — Phlio Original';
    return custom.split('/').last;
  }

  /// The song title outside build (no watch).
  String _songTitleNow() {
    final spotify = ref.read(selectedSongProvider('profile')).valueOrNull;
    if (spotify != null) return spotify['title'] as String;
    final stream = ref.read(avatarProvider).streamSong;
    if (stream != null) return '${stream['title']}';
    final custom = ref.read(avatarProvider).songPath;
    if (custom == null) return 'Ambient Sketch — Phlio Original';
    return custom.split('/').last;
  }

  String get _songSubtitle {
    final spotify = ref.watch(selectedSongProvider('profile')).valueOrNull;
    if (spotify != null) return '${spotify['artist']} · Open in Spotify';
    final song = ref.read(avatarProvider);
    if (song.streamSong != null) {
      return '${song.streamSong!['artist']} · Phlio Stream';
    }
    if (song.songPath == null) return 'My song · 0:16 · loops';
    final length = song.songEnd > song.songStart
        ? (song.songEnd - song.songStart).round()
        : 60;
    return 'My song · from device · $length s selected';
  }

  Future<void> _openSongPicker() async {
    final source = await showSongSourceSheet(context);
    if (source == null || !mounted) return;
    await _applySongSource(source);
  }

  /// Runs one song source: 'device', 'stream', 'spotify' or 'default'.
  Future<void> _applySongSource(String source) async {
    if (!mounted) return;
    await _songPlayer.stop();
    if (mounted) setState(() => _songPlaying = false);

    Future<void> clearSpotify() async {
      try {
        await ref.read(musicApiProvider).delete('/music/selection',
            queryParameters: {'context': 'profile'});
      } catch (_) {}
      ref.invalidate(selectedSongProvider('profile'));
    }

    if (source == 'stream' || source == 'default') {
      final picked =
          source == 'stream' ? await showStreamSongPicker(context) : null;
      if (source == 'stream' && picked == null) return;
      final avatar = ref.read(avatarProvider.notifier);
      if (picked != null) {
        await avatar.setStreamSong(picked);
      } else {
        await avatar.resetSong();
      }
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile song updated.')));
      unawaited(clearSpotify()); // in the background; keeps the UI quick
      return;
    }
    await _applySongSourceRest(source);
  }

  Future<void> _applySongSourceRest(String source) async {
    if (source == 'spotify') {
      final selected = await showSongPicker(context, source: 'spotify');
      if (selected != null && mounted) {
        try {
          await ref.read(musicApiProvider).put('/music/selection',
              data: {'id': selected['id'], 'context': 'profile'});
          ref.invalidate(selectedSongProvider('profile'));
          await _songPlayer.stop();
          if (mounted) setState(() => _songPlaying = false);
        } catch (e) {
          if (mounted)
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(musicError(e))));
        }
      }
      return;
    }

    try {
      final path = await ref.read(avatarProvider.notifier).pickSong();
      if (path == null || !mounted) return;
      // Clear a Spotify pick in the background (no wait before the trim).
      unawaited(ref
          .read(musicApiProvider)
          .delete('/music/selection', queryParameters: {'context': 'profile'})
          .then((_) => ref.invalidate(selectedSongProvider('profile')))
          .catchError((_) {}));
      // If the previous song is playing, switch playback off for the trim.
      if (_songPlaying) {
        await _songPlayer.stop();
        setState(() => _songPlaying = false);
      }

      // Probe the file's duration for the trim sheet.
      final probe = AudioPlayer();
      final durationFuture = probe.onDurationChanged.first;
      await probe.setSource(DeviceFileSource(path));
      final duration = await durationFuture.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () => const Duration(seconds: 30),
      );
      await probe.stop();
      probe.dispose();

      if (!mounted) return;
      final section = await showModalBottomSheet<(double, double)>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        builder: (_) => _SongTrimSheet(filePath: path, duration: duration),
      );
      if (section == null || !mounted) {
        setState(() {}); // refresh title even if cancelled
        return;
      }
      await ref
          .read(avatarProvider.notifier)
          .setSongSection(section.$1, section.$2);
      setState(() {}); // refresh title/subtitle
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile song updated.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    if (user == null) return const SizedBox.shrink();

    final myPosts =
        ref.watch(profilePostsProvider(user.username)).valueOrNull ?? [];
    final profile = ref.watch(publicProfileProvider(user.username));
    // The profile's look (Edit profile → background, wallpaper, effects).
    final look =
        ref.watch(myAppearanceProvider).valueOrNull ?? Appearance.plain;
    final styled = !look.isPlain;

    return Scaffold(
      extendBodyBehindAppBar: styled,
      backgroundColor: PhlioColors.background,
      appBar: AppBar(
        backgroundColor: styled ? Colors.transparent : null,
        surfaceTintColor: styled ? Colors.transparent : null,
        flexibleSpace: styled
            ? const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x99000000), Color(0x00000000)],
                  ),
                ),
              )
            : null,
        centerTitle: true,
        leading: Row(children: [
          IconButton(
              tooltip: 'Invite friends',
              icon: const Icon(Icons.person_add_alt_1_rounded),
              onPressed: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(
                      builder: (_) => const InviteFriendsScreen()))),
          const MemoryCameraButton(),
        ]),
        leadingWidth: 96,
        titleSpacing: 0,
        title: Semantics(
            button: true,
            label: 'Switch Phlio account',
            child: InkWell(
                onTap: () => showAccountSwitcher(context),
                borderRadius: BorderRadius.circular(12),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Lock = private account (no lock = public).
                  if (ref.watch(accountPrivateProvider).valueOrNull == true)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Tooltip(
                        message: 'Private account',
                        child: Icon(Icons.lock_rounded, size: 16),
                      ),
                    ),
                  Flexible(
                      child: Text(user.username,
                          style: PhlioTypography.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis)),
                  const Icon(Icons.keyboard_arrow_down, size: 20),
                ]))),
        actions: [
          IconButton(
              tooltip: 'Messages',
              icon: const Icon(Icons.chat_bubble_outline),
              onPressed: () => context.push('/chats')),
          IconButton(
            icon: const Icon(Icons.menu),
            tooltip: 'Settings and activity',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: AppearanceBackdrop(
        appearance: look,
        child: ListView(
        padding: EdgeInsets.fromLTRB(
          PhlioSpacing.lg,
          PhlioSpacing.sm +
              (styled
                  ? MediaQuery.paddingOf(context).top + kToolbarHeight
                  : 0),
          PhlioSpacing.lg,
          PhlioSpacing.xxl,
        ),
        children: [
          // -- Identity row: avatar + stats --------------------------------
          Row(
            children: [
              GestureDetector(
                onTap: _openAvatarEditor,
                child: Stack(
                  children: [
                    MomentRingAvatar(
                      userId: user.id,
                      size: 88,
                      plain: MeAvatar(name: user.fullName, size: 88),
                      ringed: (inner) =>
                          MeAvatar(name: user.fullName, size: inner),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: const BoxDecoration(
                          gradient: PhlioColors.sunsetGradient,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.photo_camera_rounded,
                            size: 15, color: PhlioColors.textOnBrand),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: PhlioSpacing.xl),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    // Articles, pics, videos and clips all count.
                    _stat('${profileContentCount(ref, user.username)}', 'posts'),
                    InkWell(
                        onTap: () =>
                            showProfileConnections(context, 'followers'),
                        child: _stat(
                            profile.valueOrNull?['followers']?.toString() ??
                                '—',
                            'followers')),
                    InkWell(
                        onTap: () =>
                            showProfileConnections(context, 'following'),
                        child: _stat(
                            profile.valueOrNull?['following']?.toString() ??
                                '—',
                            'following')),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: PhlioSpacing.lg),

          // -- Name, bio, interests ------------------------------------------
          Row(
            children: [
              Flexible(
                child: Text(user.fullName,
                    style: PhlioTypography.headline,
                    overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.verified_rounded,
                  size: 16, color: PhlioColors.brandViolet),
            ],
          ),
          const SizedBox(height: PhlioSpacing.xs),
          Text(
            user.bio.isEmpty ? 'No bio yet — tap edit to add one.' : user.bio,
            style: user.bio.isEmpty ? PhlioTypography.body : bioTextStyle(look.bioFont, PhlioTypography.body),
          ),
          if (user.interests.isNotEmpty) ...[
            const SizedBox(height: PhlioSpacing.sm),
            Wrap(
              spacing: PhlioSpacing.xs,
              runSpacing: PhlioSpacing.xs,
              children: [
                for (final interest in user.interests)
                  Chip(
                    label: Text('#$interest', style: PhlioTypography.caption),
                    backgroundColor: PhlioColors.surfaceElevated,
                    side: BorderSide.none,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
          const SizedBox(height: PhlioSpacing.lg),

          // -- Profile song ----------------------------------------------------
          PhlioCard(
            padding: const EdgeInsets.symmetric(
                horizontal: PhlioSpacing.md, vertical: 10),
            child: Row(
              children: [
                GestureDetector(
                  onTap: _toggleSong,
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: const BoxDecoration(
                      gradient: PhlioColors.sunsetGradient,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _songPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 20,
                      color: PhlioColors.textOnBrand,
                    ),
                  ),
                ),
                const SizedBox(width: PhlioSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_songTitle, style: PhlioTypography.bodyStrong),
                      Text(
                        _songSubtitle,
                        style: PhlioTypography.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                // Song source picker: local files, or Spotify later.
                IconButton(
                  icon: const Icon(Icons.library_music_rounded,
                      color: PhlioColors.brandOrange, size: 20),
                  tooltip: 'Change song',
                  onPressed: _openSongPicker,
                ),
              ],
            ),
          ),
          const SizedBox(height: PhlioSpacing.md),

          // -- Dashboard button --------------------------------------------------
          GestureDetector(
            onTap: () =>
                context.push('/profile-dashboard', extra: myPosts.length),
            child: Container(
              padding: const EdgeInsets.all(PhlioSpacing.lg),
              decoration: BoxDecoration(
                color: PhlioColors.surfaceElevated,
                borderRadius: PhlioRadii.xlRadius,
                border: Border.all(color: PhlioColors.borderSubtle),
              ),
              child: Row(
                children: [
                  const Icon(Icons.insights_rounded,
                      color: PhlioColors.brandOrange),
                  const SizedBox(width: PhlioSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Your dashboard',
                            style: PhlioTypography.bodyStrong),
                        Text(
                          'Views, likes and how your content is doing.',
                          style: PhlioTypography.caption,
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded,
                      color: PhlioColors.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(height: PhlioSpacing.md),

          // -- Edit / Share ------------------------------------------------------
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => openProfileEditor(
                    context,
                    songTitle: _songTitle,
                    onPickSong: (source) async {
                      await _applySongSource(source);
                      if (!mounted) return null;
                      if (source == 'spotify') {
                        try {
                          await ref
                              .read(selectedSongProvider('profile').future);
                        } catch (_) {}
                      }
                      return mounted ? _songTitleNow() : null;
                    },
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: PhlioColors.border),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: PhlioRadii.mdRadius),
                  ),
                  child:
                      Text('Edit profile', style: PhlioTypography.bodyStrong),
                ),
              ),
              const SizedBox(width: PhlioSpacing.md),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => showProfileShare(context, user.username),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: PhlioColors.border),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: PhlioRadii.mdRadius),
                  ),
                  child:
                      Text('Share profile', style: PhlioTypography.bodyStrong),
                ),
              ),
              const SizedBox(width: PhlioSpacing.sm),
              // Discover people (globe): suggestion cards open below.
              DiscoverToggleButton(
                open: _discover,
                height: 46,
                onTap: () => setState(() => _discover = !_discover),
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _discover
                ? const DiscoverPeoplePanel()
                : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: PhlioSpacing.xl),

          // -- Moments (saved highlights) -------------------------------------------
          Text('Moments', style: PhlioTypography.headline),
          const SizedBox(height: PhlioSpacing.md),
          MomentHighlightsRow(
              user: user.id, onNew: () => openMomentComposer(context)),
          const SizedBox(height: PhlioSpacing.lg),

          // -- Content tabs ----------------------------------------------------------
          _tabRow(),
          SizedBox(
            height: 420,
            child: TabBarView(
              controller: _tabController,
              children: [
                ProfilePosts(author: user.username, type: _postsSubTab),
                // Same list as Settings → Reposts.
                const ContentLibraryGrid(verb: 'reposted'),
                _emptyContent(
                  icon: Icons.schedule_rounded,
                  message: 'Nothing scheduled',
                  hint: 'Scheduling arrives with Phlio Stream.',
                ),
                ProfileClips(author: user.username),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Column(
      children: [
        Text(value, style: PhlioTypography.headline),
        Text(label, style: PhlioTypography.caption),
      ],
    );
  }

  Widget _momentNew(VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(right: PhlioSpacing.md),
        child: Column(
          children: [
            Container(
              width: 63,
              height: 63,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: PhlioColors.border, width: 1.5),
              ),
              child: const Icon(Icons.add_rounded,
                  color: PhlioColors.textSecondary),
            ),
            const SizedBox(height: PhlioSpacing.xs),
            Text('New', style: PhlioTypography.caption),
          ],
        ),
      ),
    );
  }

  Widget _tabRow() {
    return TabBar(
      controller: _tabController,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      dividerColor: PhlioColors.borderSubtle,
      indicatorColor: PhlioColors.brandOrange,
      indicatorSize: TabBarIndicatorSize.tab,
      labelColor: PhlioColors.textPrimary,
      unselectedLabelColor: PhlioColors.textMuted,
      labelStyle: PhlioTypography.label.copyWith(fontWeight: FontWeight.w700),
      unselectedLabelStyle: PhlioTypography.label,
      tabs: [
        Tab(
            height: MediaQuery.textScalerOf(context).scale(18) + 28,
            child: ProfilePostsMenu(
                selected: _postsSubTab,
                onOpened: () => _tabController.animateTo(0),
                onSelected: (value) => setState(() {
                      _postsSubTab = value;
                      _tabController.animateTo(0);
                    }))),
        for (final tab in _tabs.skip(1)) Tab(text: tab),
      ],
    );
  }

  Widget _emptyContent({
    required IconData icon,
    required String message,
    required String hint,
  }) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          PhlioFox(size: 90, pose: PhlioFoxPose.coffee),
          const SizedBox(height: PhlioSpacing.md),
          Text(message, style: PhlioTypography.title),
          const SizedBox(height: PhlioSpacing.xs),
          Text(hint, style: PhlioTypography.body, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}

/// Instagram-style song trim sheet: full-song waveform strip with a
/// draggable 60-second selection window, times, and preview playback.
class _SongTrimSheet extends StatefulWidget {
  const _SongTrimSheet({required this.filePath, required this.duration});

  final String filePath;
  final Duration duration;

  @override
  State<_SongTrimSheet> createState() => _SongTrimSheetState();
}

class _SongTrimSheetState extends State<_SongTrimSheet> {
  static const _maxSection = 60.0;

  late double _duration = widget.duration.inMilliseconds / 1000;
  double _offsetFraction = 0; // where the selection window starts (0..1)
  double _windowFraction = 1; // window length as a fraction of the song

  late double _sectionLength =
      _duration < _maxSection ? _duration : _maxSection;
  final AudioPlayer _previewPlayer = AudioPlayer();
  bool _previewing = false;

  @override
  void initState() {
    super.initState();
    _windowFraction = (_sectionLength / _duration).clamp(0.0, 1.0);
  }

  double get _start => _offsetFraction * _duration;
  double get _end => _start + _windowFraction * _duration;

  String _clock(double seconds) {
    final s = seconds.round();
    return '${(s ~/ 60)}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Future<void> _togglePreview() async {
    if (_previewing) {
      await _previewPlayer.stop();
      if (mounted) setState(() => _previewing = false);
      return;
    }
    try {
      await _previewPlayer.play(DeviceFileSource(widget.filePath));
      await _previewPlayer
          .seek(Duration(milliseconds: (_start * 1000).round()));
      if (mounted) setState(() => _previewing = true);
      _previewPlayer.onPositionChanged.listen((position) {
        final pos = position.inMilliseconds / 1000;
        if (pos >= _end) {
          _previewPlayer.stop();
          if (mounted) setState(() => _previewing = false);
        }
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Preview unavailable for this file.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bars = List<double>.generate(
      72,
      (i) =>
          0.25 +
          0.6 *
              (0.5 + 0.5 * _pseudoWave(i + widget.filePath.hashCode.abs() % 7)),
    );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header: "New song" + Done.
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
              child: Row(
                children: [
                  Text('New song', style: PhlioTypography.headline),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop((_start, _end)),
                    child: Text('Done',
                        style: PhlioTypography.bodyStrong
                            .copyWith(color: PhlioColors.brandOrange)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: PhlioSpacing.lg),
            // Cover + file name.
            Center(
              child: Column(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: PhlioColors.surfaceElevated,
                      borderRadius: PhlioRadii.mdRadius,
                      border: Border.all(color: PhlioColors.border),
                    ),
                    child: const Icon(Icons.music_note_rounded,
                        color: PhlioColors.brandOrange, size: 30),
                  ),
                  const SizedBox(height: PhlioSpacing.sm),
                  SizedBox(
                    width: 220,
                    child: Text(
                      widget.filePath.split('/').last,
                      textAlign: TextAlign.center,
                      style: PhlioTypography.bodyStrong,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: PhlioSpacing.xl),
            // Section length badge + times + preview.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: PhlioSpacing.lg),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: PhlioColors.border),
                    ),
                    child: Text('${_sectionLength.round()}',
                        style: PhlioTypography.caption),
                  ),
                  const Spacer(),
                  Text(
                    '${_clock(_start)} - ${_clock(_end)}',
                    style: PhlioTypography.bodyStrong,
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: _togglePreview,
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                        gradient: PhlioColors.sunsetGradient,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _previewing
                            ? Icons.stop_rounded
                            : Icons.play_arrow_rounded,
                        color: PhlioColors.textOnBrand,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: PhlioSpacing.lg),
            // Waveform with the draggable selection window.
            LayoutBuilder(
              builder: (context, constraints) {
                final trackWidth = constraints.maxWidth - 48;
                final windowWidth = trackWidth * _windowFraction;
                final dimBars = [
                  for (var i = 0; i < 72; i++)
                    0.25 + 0.6 * (0.5 + 0.5 * _pseudoWave(i + i * 137 % 97)),
                ];
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: SizedBox(
                    height: 110,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        // Full waveform (dim).
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (final h in dimBars)
                              Container(
                                width: 3,
                                height: 70 * h,
                                decoration: BoxDecoration(
                                  color: PhlioColors.textMuted
                                      .withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                          ],
                        ),
                        // Selection window (draggable).
                        Positioned(
                          left: _offsetFraction * trackWidth,
                          width: windowWidth,
                          child: GestureDetector(
                            onHorizontalDragUpdate: (details) {
                              setState(() {
                                _offsetFraction = (_offsetFraction +
                                        details.delta.dx / trackWidth)
                                    .clamp(0.0, 1.0 - _windowFraction);
                              });
                            },
                            child: Container(
                              height: 96,
                              decoration: BoxDecoration(
                                gradient: PhlioColors.sunsetGradient,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  for (final h in dimBars)
                                    Expanded(
                                      child: Center(
                                        child: Container(
                                          width: 2,
                                          height: 56 * h,
                                          color: Colors.white
                                              .withValues(alpha: 0.85),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: PhlioSpacing.lg),
          ],
        ),
      ),
    );
  }

  double _pseudoWave(int i) {
    // Deterministic pseudo-random bar heights so the waveform is stable.
    var x = (i * 137 + 41) % 97;
    return x / 97;
  }
}
