import 'video_seek_gesture.dart';
import 'social_watch_view.dart';
import 'video_settings_panel.dart';
import '../../../../shared/content/social_comments_sheet.dart';
import '../../../../app/router/app_router.dart';
import '../../../../shared/content/content_surface.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../design_system/widgets/phlio_icons.dart';
import '../../../../design_system/colors.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';
import '../controllers/video_playback_controller.dart';
import 'creator_follow_button.dart';
import 'floating_video_window.dart';
import 'video_overlay_controls.dart';

class SocialVideoPlayer extends ConsumerStatefulWidget {
  const SocialVideoPlayer({super.key});
  @override
  ConsumerState<SocialVideoPlayer> createState() => _SocialVideoPlayerState();
}

class _SocialVideoPlayerState extends ConsumerState<SocialVideoPlayer>
    with WidgetsBindingObserver {
  Offset offset = Offset.zero;
  bool settings = false, locked = false, audioOnly = false;
  String? lastId;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      ref.read(videoPlaybackProvider).player?.pause();
    }
  }

  String time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  @override
  Widget build(BuildContext context) {
    final c = ref.watch(videoPlaybackProvider);
    if (c.mode == SocialPlayerMode.hidden || c.video == null) {
      return const SizedBox.shrink();
    }
    if (lastId != c.video!.id) {
      lastId = c.video!.id;
      settings = false;
      locked = false;
      audioOnly = false;
    }
    // Turning the phone sideways while watching goes fullscreen; turning it
    // back returns to the normal player (only for that auto fullscreen).
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (landscape && c.mode == SocialPlayerMode.expanded && !c.rotationSuppressed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (c.mode == SocialPlayerMode.expanded) c.setMode(SocialPlayerMode.fullscreen, auto: true);
      });
    } else if (!landscape && c.mode == SocialPlayerMode.fullscreen && c.autoFullscreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (c.mode == SocialPlayerMode.fullscreen && c.autoFullscreen) c.setMode(SocialPlayerMode.expanded, auto: true);
      });
    }
    final mini = c.mode == SocialPlayerMode.floating;
    final full = c.mode == SocialPlayerMode.fullscreen;
    final p = c.player;
    final ready = p?.value.isInitialized == true && c.error == null;
    Widget button(IconData icon, String label, VoidCallback action) =>
        IconButton(tooltip: label, onPressed: action, icon: PhlioIcon(icon));
    Future<void> shareVideo() async {
      final source = c.video!;
      final navigatorContext =
          ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (navigatorContext == null || source.localPath != null) return;
      final wasPlaying = p?.value.isPlaying == true;
      await p?.pause();
      c.setMode(SocialPlayerMode.hidden);
      if (navigatorContext.mounted)
        await showContentShare(navigatorContext,
            '${source.platform}/${source.contentId ?? source.id}');
      if (mounted && c.video == source) {
        c.setMode(SocialPlayerMode.floating);
        if (wasPlaying) await p?.play();
      }
    }

    Future<void> commentsVideo() async {
      final source = c.video!;
      final navigatorContext =
          ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (navigatorContext == null || source.localPath != null) return;
      final previousMode = c.mode;
      final wasPlaying = p?.value.isPlaying == true;
      await p?.pause();
      c.setMode(SocialPlayerMode.hidden);
      if (navigatorContext.mounted)
        await showSocialComments(
            navigatorContext, source.contentId ?? source.id);
      if (mounted && c.video == source) {
        c.setMode(previousMode);
        if (wasPlaying) await p?.play();
      }
    }

    final rawPicture = audioOnly
        ? const ColoredBox(
            color: Colors.black,
            child: Center(child: Icon(Icons.headphones, size: 64)))
        : ColoredBox(
            color: Colors.black,
            child: Center(
              child: c.error != null
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(c.error!, textAlign: TextAlign.center),
                          TextButton(
                            onPressed: () => c.open(c.video!),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : !ready
                      ? const CircularProgressIndicator()
                      : ClipRect(
                          child: SizedBox.expand(
                            child: FittedBox(
                              fit: c.fill ? BoxFit.cover : BoxFit.contain,
                              child: SizedBox(
                                width: p!.value.size.width,
                                height: p.value.size.height,
                                child: VideoPlayer(p),
                              ),
                            ),
                          ),
                        ),
            ),
          );
    final picture = VideoSeekGesture(
      key: ValueKey(c.video!.id),
      enabled: ready && !mini && !locked && c.video!.platform == 'social',
      onSeek: (delta) => c.seek((p?.value.position ?? Duration.zero) + delta),
      child: rawPicture,
    );
    final controls = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!mini)
          button(
            Icons.replay_10,
            'Back 10 seconds',
            () => c.seek(
              (p?.value.position ?? Duration.zero) -
                  const Duration(seconds: 10),
            ),
          ),
        button(
          p?.value.isPlaying == true ? Icons.pause : Icons.play_arrow,
          'Play or pause',
          c.toggle,
        ),
        if (!mini)
          button(
            Icons.forward_10,
            'Forward 10 seconds',
            () => c.seek(
              (p?.value.position ?? Duration.zero) +
                  const Duration(seconds: 10),
            ),
          ),
        if (!mini)
          button(
            c.volume == 0 ? Icons.volume_off : Icons.volume_up,
            'Mute or unmute',
            () => c.setVolume(c.volume == 0 ? 1 : 0),
          ),
        if (!mini &&
            c.video!.localPath == null &&
            c.video!.platform == 'social')
          button(Icons.chat_bubble_outline, 'Comments', commentsVideo),
        if (!mini && c.video!.localPath == null)
          button(PhlioIcons.send, 'Share video', shareVideo),
        if (!mini)
          button(
            Icons.settings,
            'Playback settings',
            () => setState(() => settings = !settings),
          ),
        button(
          full ? Icons.fullscreen_exit : Icons.fullscreen,
          full ? 'Exit fullscreen' : 'Fullscreen',
          () => c.setMode(
            full ? SocialPlayerMode.expanded : SocialPlayerMode.fullscreen,
          ),
        ),
        button(mini ? Icons.open_in_full : Icons.picture_in_picture_alt,
            mini ? 'Expand player' : 'Floating player', () {
          settings = false;
          c.setMode(
            mini ? SocialPlayerMode.expanded : SocialPlayerMode.floating,
          );
        }),
        if (mini) button(Icons.close, 'Close player', c.close),
      ],
    );
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final width =
              mini ? (bounds.maxWidth - 24).clamp(0.0, 360.0) : bounds.maxWidth;
          final height = mini ? width * 9 / 16 + 96 : bounds.maxHeight;
          final content = full
              ? Material(
                  color: Colors.black,
                  child: SafeArea(
                    child: VideoOverlayControls(
                      controller: c,
                      picture: picture,
                      fullscreen: true,
                      title: c.video!.title,
                      live: c.video!.kind == 'live',
                      onShare: c.video!.localPath == null ? shareVideo : null,
                      onSettings: () => setState(() => settings = !settings),
                    ),
                  ))
              : Material(
                  color: PhlioColors.surface,
                  borderRadius: BorderRadius.circular(mini ? 16 : 0),
                  clipBehavior: Clip.antiAlias,
                  elevation: 16,
                  child: SafeArea(
                    top: !mini,
                    bottom: !mini,
                    child: Column(
                      children: [
                        if (!full)
                          GestureDetector(
                            onPanUpdate: mini
                                ? (d) => setState(() => offset += d.delta)
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 16),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      c.video!.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  if (!mini)
                                    button(
                                      Icons.keyboard_arrow_down,
                                      'Minimize player',
                                      () =>
                                          c.setMode(SocialPlayerMode.floating),
                                    ),
                                  if (!mini)
                                    button(
                                        Icons.close, 'Close player', c.close),
                                  if (mini)
                                    const Padding(
                                      padding: EdgeInsets.all(8),
                                      child: Icon(Icons.drag_handle),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        Expanded(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              GestureDetector(
                                  onLongPress: shareVideo, child: picture),
                              if (ready && p!.value.isBuffering)
                                const Center(
                                    child: CircularProgressIndicator()),
                            ],
                          ),
                        ),
                        if (!mini && ready)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Column(
                              children: [
                                VideoProgressIndicator(
                                  p!,
                                  allowScrubbing: true,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 12),
                                  colors: const VideoProgressColors(
                                    playedColor: PhlioColors.brandPurple,
                                  ),
                                ),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(time(p.value.position)),
                                    Text(time(p.value.duration)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        controls,
                        if (!mini && !full && c.video!.creator.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '@${c.video!.creator}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                CreatorFollowButton(creator: c.video!.creator),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                );
          if (!mini) {
            final watch = !full &&
                c.video!.platform == 'social' &&
                c.video!.localPath == null;
            final body = watch
                ? Material(
                    color: PhlioColors.background,
                    child: SafeArea(
                        bottom: false,
                        child: SocialWatchView(
                            video: c.video!,
                            picture: GestureDetector(
                                onLongPress: shareVideo, child: picture),
                            onSettings: () => setState(() => settings = true),
                            onShare: shareVideo,
                            onComments: commentsVideo,
                            onProfile: (id) {
                              c.setMode(SocialPlayerMode.floating);
                              ref
                                  .read(routerProvider)
                                  .push('/creator/${Uri.encodeComponent(id)}');
                            })))
                : content;
            // Everything the full-screen player shows (watch page, Stream
            // engagement bar, settings) shares one Navigator, so its sheets
            // and dialogs open on top of the video.
            return _PlayerNavigator(child: Stack(children: [
              Positioned.fill(
                  child: AbsorbPointer(absorbing: locked, child: body)),
              if (!full && c.video!.platform == 'stream')
                Positioned(left: 16, right: 16, bottom: 16,
                  child: SafeArea(top: false, child: Material(color: PhlioColors.background,
                    borderRadius: BorderRadius.circular(16), child: Padding(padding: const EdgeInsets.all(12),
                      child: EngagementRow(path: 'stream/${c.video!.contentId ?? c.video!.id}', compact: true))))),
              if (settings)
                Positioned.fill(
                    child: VideoSettingsPanel(
                        controller: c,
                        onClose: () => setState(() => settings = false),
                        audioOnly: audioOnly,
                        onAudioOnly: (value) =>
                            setState(() => audioOnly = value),
                        onLock: () {
                          setState(() {
                            settings = false;
                            locked = true;
                          });
                          c.setMode(SocialPlayerMode.fullscreen);
                        })),
              if (locked)
                Positioned(
                    right: 16,
                    top: MediaQuery.paddingOf(context).top + 12,
                    child: FilledButton.icon(
                        onPressed: () => setState(() => locked = false),
                        icon: const Icon(Icons.lock_open),
                        label: const Text('Unlock controls'))),
            ]));
          }
          // Minimised: a compact draggable window (floating_video_window.dart).
          return FloatingVideoWindow(
            controller: c,
            picture: picture,
            bounds: bounds,
            onExpand: () => c.setMode(SocialPlayerMode.expanded),
          );
        },
      ),
    );
  }
}

/// The full-screen player lives above the app's Navigator (MaterialApp
/// builder), so sheets and dialogs opened from it — holding a comment,
/// share, repost, bookmark, playlists, the comment box's pickers — had no
/// Navigator to open in (or opened underneath the player). This gives the
/// watch / full-screen player its own Navigator, ScaffoldMessenger and
/// Scaffold, so all of them open on top of the video like everywhere else.
class _PlayerNavigator extends StatefulWidget {
  const _PlayerNavigator({required this.child});
  final Widget child;
  @override
  State<_PlayerNavigator> createState() => _PlayerNavigatorState();
}

class _PlayerNavigatorState extends State<_PlayerNavigator> {
  late final ValueNotifier<Widget> _child = ValueNotifier(widget.child);
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void didUpdateWidget(_PlayerNavigator old) {
    super.didUpdateWidget(old);
    // The route below caches its page; feed it the latest player body.
    _child.value = widget.child;
  }

  @override
  void dispose() {
    _child.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Navigator(
          key: _navigator,
          onGenerateRoute: (_) => PageRouteBuilder<void>(
            opaque: false,
            transitionDuration: Duration.zero,
            pageBuilder: (_, __, ___) => ScaffoldMessenger(
              child: Scaffold(
                backgroundColor: Colors.transparent,
                // The comment box handles the keyboard itself, as before.
                resizeToAvoidBottomInset: false,
                body: ValueListenableBuilder<Widget>(
                  valueListenable: _child,
                  builder: (_, child, __) => child,
                ),
              ),
            ),
          ),
      );
}
