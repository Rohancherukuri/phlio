import '../../../../shared/media/smart_filter_editor.dart';
import '../../../../shared/media/smart_filters.dart';
import 'snap_decorations.dart';
import '../../../../shared/moments/stickers/sticker_model.dart';
import 'dart:convert';
import 'snap_audience.dart';
import '../../../../shared/content/memory_photo.dart';
import '../../../../shared/content/content_surface.dart';
import 'snap_camera_screen.dart';
import 'snap_archive.dart';
import 'snap_send_view.dart';
import 'package:video_player/video_player.dart';
import '../../../../shared/media/phlio_look_data.dart';
import '../../../../shared/media/phlio_look_view.dart';
import 'dart:async';
import '../../../rooms/data/datasources/messaging_api.dart';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../design_system/widgets/phlio_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../authentication/presentation/controllers/auth_controller.dart';

final memoriesProvider = FutureProvider.autoDispose<List<Map>>((ref) async {
  ref.watch(authControllerProvider.select((value) => value.valueOrNull?.id));
  final timer = Timer(const Duration(seconds: 30), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return ((await getIt<ApiClient>().dio.get('/social/memories')).data as List)
      .cast<Map>();
});

class MemoriesScreen extends ConsumerStatefulWidget {
  const MemoriesScreen({
    super.key,
    this.openCamera = false,
    this.kind = 'snap',
  });
  final bool openCamera;
  final String kind;
  @override
  ConsumerState<MemoriesScreen> createState() => _MemoriesState();
}

class _MemoriesState extends ConsumerState<MemoriesScreen> {
  SnapAudience audience = const SnapAudience();
  XFile? snap;

  /// The captured snap is a video (hold-to-record) and its filter.
  bool snapVideo = false;
  String snapFilter = 'normal';
  // Snapchat-style info filters on this snap (kept as data, editable later).
  FilterSpec snapSmart = FilterSpec();
  bool grid = false;
  int selected = 0;

  /// The camera opens by itself once, after you've watched every friend's
  /// snap (or straight away when there are none). Backing out of it leaves
  /// you on the "all caught up" page instead of reopening it.
  bool autoCamera = false;
  void openCameraOnce() {
    if (autoCamera || widget.openCamera || snap != null || busy) return;
    autoCamera = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) capture();
    });
  }
  String? burst;
  final seen = <String>{};
  final reply = TextEditingController();
  final pager = PageController();
  Future<void> viewMemory(Map item) async {
    final id = item['id'] as String;
    if (item['unread'] != true || !seen.add(id)) return;
    try {
      await getIt<ApiClient>().dio.put('/social/memories/$id/seen');
      ref.invalidate(memoriesProvider);
    } catch (_) {
      seen.remove(id);
    }
  }

  Future<void> react(Map item, String emoji) async {
    try {
      await getIt<ApiClient>().dio.put(
        '/social/memories/${item['id']}/reaction',
        data: {'emoji': emoji},
      );
      if (!mounted) return;
      setState(() => burst = emoji);
      ref.invalidate(memoriesProvider);
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      if (mounted) setState(() => burst = null);
    } catch (_) {
      if (mounted) message('Could not send reaction. Try again.');
    }
  }

  Future<void> sendReply(Map item) async {
    if (reply.text.trim().isEmpty || busy) return;
    setState(() => busy = true);
    try {
      await ref.read(messagingApiProvider).send(
            item['author']['username'] as String,
            'Reply to your memory: ${reply.text.trim()}',
          );
      reply.clear();
      if (mounted) message('Reply sent in messages.');
    } catch (_) {
      if (mounted) message('Could not send reply. Try again.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  final caption = TextEditingController();
  final decorations = <MomentSticker>[];

  Future<void> decorate() async {
    if (decorations.length >= 20) {
      message("You can add up to 20 decorations.");
      return;
    }
    final item = await pickSnapDecoration(context);
    if (!mounted || item == null) return;
    setState(() {
      if (item.type == StickerType.music)
        decorations.removeWhere((s) => s.type == StickerType.music);
      decorations.add(item);
    });
  }

  bool busy = false, picking = false;
  @override
  void initState() {
    super.initState();
    if (widget.openCamera) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) capture();
      });
    }
  }

  @override
  void dispose() {
    caption.dispose();
    reply.dispose();
    pager.dispose();
    super.dispose();
  }

  void message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> capture() async {
    if (picking || busy) return;
    picking = true;
    try {
      final result = await Navigator.of(context).push<Object>(
        MaterialPageRoute(
          builder: (_) => SnapCameraScreen(audience: audience),
        ),
      );
      if (!mounted) return;
      if (result == true) {
        // The camera's grid button: your saved snaps.
        openArchive();
        return;
      }
      final capture = result is SnapCapture ? result : null;
      if (capture != null) audience = capture.audience;
      if (mounted && capture != null) {
        setState(() {
          snap = capture.photo;
          snapVideo = capture.video;
          snapFilter = capture.filter;
          snapSmart = FilterSpec();
          decorations.clear();
          caption.clear();
        });
      }
    } catch (_) {
      if (mounted) {
        message(
          'Camera could not open. Allow camera access in phone settings and try again.',
        );
      }
    } finally {
      picking = false;
    }
  }

  /// "Your snaps": every snap you've shared, by month, with reactions.
  void openArchive() => Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => SnapArchiveScreen(onCamera: capture)));

  Future<void> publish() async {
    if (busy || snap == null) return;
    setState(() => busy = true);
    try {
      await getIt<ApiClient>().dio.post(
            '/social/memories',
            data: FormData.fromMap({
              'caption': caption.text.trim(),
              'decorations':
                  jsonEncode(decorations.map((s) => s.toJson()).toList()),
              'audience': audience.mode,
              'recipients': jsonEncode(audience.recipients),
              'kind': widget.kind,
              // The filter travels as data and is drawn live everywhere.
              'filter': snapFilter,
              if (snapSmart.overlays.isNotEmpty)
                'filter_spec': jsonEncode(() {
                  final (look, effect) = splitMomentFilter(snapFilter);
                  return FilterSpec(
                          look: look,
                          effect: effect == 'none' ? null : effect,
                          overlays: snapSmart.overlays)
                      .toJson();
                }()),
              'file': await MultipartFile.fromFile(
                snap!.path,
                filename: snap!.name,
                contentType: snapVideo
                    ? DioMediaType('video', 'mp4')
                    : snap!.path.toLowerCase().endsWith('.png')
                        ? DioMediaType('image', 'png')
                        : DioMediaType('image', 'jpeg'),
              ),
            }),
          );
      if (!mounted) return;
      setState(() {
        snap = null;
        decorations.clear();
        caption.clear();
      });
      ref.invalidate(memoriesProvider);
      ref.invalidate(sharedStoriesProvider);
      message(
          '${widget.kind[0].toUpperCase()}${widget.kind.substring(1)} shared with ${audience.label}.');
    } catch (_) {
      if (mounted) {
        message(
          'Could not share your memory. Your photo is still here; try again.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove(Map memory) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete memory?'),
        content: const Text(
          'This removes the snap from your Memories and friends\' view.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await getIt<ApiClient>().dio.delete('/social/memories/${memory['id']}');
      ref.invalidate(memoriesProvider);
    } catch (_) {
      if (mounted) message('Could not delete. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(authControllerProvider).valueOrNull;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: snap != null
            ? null
            : AppBar(
                backgroundColor: Colors.black,
                title: Text(
                    widget.kind == 'snap' ? 'Memories' : 'New ${widget.kind}'),
                centerTitle: true,
                actions: [
                  if (snap == null) ...[
                    IconButton(
                      tooltip: 'Your snaps',
                      onPressed: openArchive,
                      icon: const Icon(Icons.grid_view_rounded),
                    ),
                    IconButton(
                      tooltip: 'Take a snap',
                      onPressed: capture,
                      icon: const Icon(Icons.photo_camera_outlined),
                    ),
                  ],
                ],
              ),
        body: snap != null
            // Locket-style "Send to…": preview, quick-add pill, send, people.
            ? SnapSendView(
                file: snap!,
                video: snapVideo,
                filter: snapFilter,
                decorations: decorations,
                caption: caption,
                audience: audience,
                busy: busy,
                media: Stack(fit: StackFit.expand, children: [
                  snapMediaPreview(
                    path: snap!.path,
                    video: snapVideo,
                    filter: snapFilter,
                    videoPlayer: SnapVideoPreview(
                        key: ValueKey(snap!.path),
                        path: snap!.path,
                        filter: snapFilter),
                  ),
                  SmartFilterLayer(spec: snapSmart),
                ]),
                onFilters: () async {
                  final edited = await openSmartFilterEditor(context,
                      aspectRatio: 1,
                      initial: snapSmart,
                      media: snapMediaPreview(
                        path: snap!.path,
                        video: snapVideo,
                        filter: snapFilter,
                        videoPlayer: SnapVideoPreview(
                            key: ValueKey('${snap!.path}-f'),
                            path: snap!.path,
                            filter: snapFilter),
                      ));
                  if (edited != null && mounted)
                    setState(() => snapSmart = edited);
                },
                onChanged: () => setState(() {}),
                onAudience: (value) => setState(() => audience = value),
                onDiscard: () => setState(() {
                  snap = null;
                  decorations.clear();
                  caption.clear();
                }),
                onSend: publish,
              )
            : RefreshIndicator(
                onRefresh: () => ref.refresh(memoriesProvider.future),
                child: ref.watch(memoriesProvider).when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (_, __) => Center(
                        child: TextButton(
                          onPressed: () => ref.invalidate(memoriesProvider),
                          child: const Text(
                            'Could not load Memories. Retry',
                          ),
                        ),
                      ),
                      data: memoryFeed,
                    ),
              ),
      ),
    );
  }

  Widget photo(Map item, {bool autoplay = false}) => ClipRRect(
        borderRadius: BorderRadius.circular(64),
        child: MemoryPhoto(item['image_url'] as String,
            decorations: (item['decorations'] as List?) ?? const [],
            isVideo: item['media_kind'] == 'video',
            filter: item['filter'] as String?,
            filterSpec: item['filter_spec'],
            autoplay: autoplay),
      );

  Widget memoryFeed(List<Map> items) {
    // Friends' snaps first (new ones before ones you've seen). Your own snaps
    // live in "Your snaps" (the grid button), so watching ends at the camera.
    final me = ref.read(authControllerProvider).valueOrNull?.id;
    // Experiences (weekly dumps) live in their own screen.
    items = items
        .where((m) =>
            (m['kind'] ?? 'snap') != 'experience' && m['author']['id'] != me)
        .toList();
    items = [
      ...items.where((m) => m['unread'] == true),
      ...items.where((m) => m['unread'] != true),
    ];

    if (items.isEmpty) {
      // No friends' snaps to watch: straight to the camera.
      openCameraOnce();
      return caughtUp(0);
    }
    if (grid) {
      return GridView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: items.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: .8,
        ),
        itemBuilder: (_, i) => GestureDetector(
          onTap: () {
            setState(() {
              selected = i;
              grid = false;
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && pager.hasClients) pager.jumpToPage(i);
            });
          },
          child: photo(items[i]),
        ),
      );
    }
    // One page per snap, then a last "all caught up" page that opens the camera.
    selected = selected.clamp(0, items.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !grid && selected < items.length) {
        viewMemory(items[selected]);
      }
    });
    return PageView.builder(
      controller: pager,
      itemCount: items.length + 1,
      onPageChanged: (i) {
        setState(() {
          selected = i;
          burst = null;
          reply.clear();
        });
        if (i < items.length) {
          viewMemory(items[i]);
        } else {
          openCameraOnce();
        }
      },
      itemBuilder: (context, index) {
        if (index == items.length) return caughtUp(items.length);
        final item = items[index];
        final mine = item['author']['id'] ==
            ref.watch(authControllerProvider).valueOrNull?.id;
        return LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
            child: Column(
              children: [
                SizedBox(
                  height: (constraints.maxHeight * .52).clamp(230.0, 480.0),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      for (var depth = 2; depth >= 1; depth--)
                        if (index + depth < items.length)
                          Positioned.fill(
                            left: 20,
                            right: 20,
                            bottom: 28,
                            child: Transform.translate(
                              offset: Offset(depth * 5, -depth * 9),
                              child: Transform.rotate(
                                angle: depth == 2 ? .12 : -.10,
                                child: photo(items[index + depth]),
                              ),
                            ),
                          ),
                      Positioned.fill(
                        top: 14,
                        bottom: 0,
                        child: photo(item, autoplay: true),
                      ),
                      if (burst != null)
                        Center(
                          child: Text(
                            burst!,
                            key: ValueKey(burst),
                            style: const TextStyle(fontSize: 86),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '@${item['author']['username']}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if ((item['caption'] as String).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      item['caption'] as String,
                      textAlign: TextAlign.center,
                    ),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    for (final emoji in [
                      '\u{1F602}',
                      '\u{2764}\u{FE0F}',
                      '\u{1F338}',
                      '\u{1F44F}',
                    ])
                      InkWell(
                        borderRadius: BorderRadius.circular(32),
                        onTap: () => react(item, emoji),
                        child: Container(
                          width: 52,
                          height: 52,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            color: Color(0xff202020),
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 24),
                          ),
                        ),
                      ),
                    IconButton.filledTonal(
                      tooltip: 'Take a snap',
                      onPressed: capture,
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                if ((item['reactions'] as List? ?? []).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      // Your own snap: see who reacted, and when.
                      onTap: mine
                          ? () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => SnapDetailScreen(item: item)))
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(
                          (item['reactions'] as List)
                                  .map((r) => r['emoji'])
                                  .join(' ') +
                              (mine ? '  ·  See reactions' : ''),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                if (!mine)
                  TextField(
                    controller: reply,
                    maxLength: 1000,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => sendReply(item),
                    decoration: InputDecoration(
                      hintText: 'Reply to ${item['author']['username']}...',
                      counterText: '',
                      suffixIcon: IconButton(
                        tooltip: 'Send reply',
                        onPressed: busy ? null : () => sendReply(item),
                        icon: const PhlioSendIcon(),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(32),
                      ),
                    ),
                  ),
                if (mine)
                  TextButton.icon(
                    onPressed: () => remove(item),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete memory'),
                  ),
                Text(
                  index + 1 == items.length
                      ? '${index + 1} / ${items.length} · swipe for the camera'
                      : '${index + 1} / ${items.length}',
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The page after the last friend's snap: you're all caught up.
  Widget caughtUp(int watched) => ListView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 72),
        children: [
          const Icon(Icons.photo_camera_rounded,
              color: Color(0xffffb18d), size: 64),
          const SizedBox(height: 24),
          Text(
            watched == 0 ? 'No new snaps from friends' : "You're all caught up",
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          Text(
            watched == 0
                ? 'Take a snap and share it with your friends.'
                : 'You watched every snap. Now share yours.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 28),
          Center(
            child: FilledButton.icon(
              onPressed: capture,
              icon: const Icon(Icons.photo_camera_outlined),
              label: const Text('Take a snap'),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              onPressed: openArchive,
              icon: const Icon(Icons.grid_view_rounded),
              label: const Text('Your snaps'),
            ),
          ),
        ],
      );
}

class MemoryCameraButton extends ConsumerWidget {
  const MemoryCameraButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref
            .watch(memoriesProvider)
            .valueOrNull
            ?.where((m) => m['unread'] == true)
            .length ??
        0;
    return IconButton(
      tooltip: 'Memories',
      onPressed: () => Navigator.of(context, rootNavigator: true)
          .push(MaterialPageRoute(builder: (_) => const MemoriesScreen())),
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text(count > 99 ? '99+' : '$count'),
        child: const Icon(Icons.photo_camera_outlined),
      ),
    );
  }
}

/// The recorded snap video, looping with its filter, before sharing.
class SnapVideoPreview extends StatefulWidget {
  const SnapVideoPreview({required this.path, required this.filter, super.key});
  final String path;
  final String filter;
  @override
  State<SnapVideoPreview> createState() => _SnapVideoPreviewState();
}

class _SnapVideoPreviewState extends State<SnapVideoPreview> {
  late final VideoPlayerController player =
      VideoPlayerController.file(File(widget.path));

  @override
  void initState() {
    super.initState();
    player.initialize().then((_) async {
      await player.setLooping(true);
      await player.play();
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!player.value.isInitialized)
      return const Center(child: CircularProgressIndicator());
    final (look, effect) = splitMomentFilter(widget.filter);
    return PhlioLook(
      look: look,
      effect: effect,
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
            width: player.value.size.width,
            height: player.value.size.height,
            child: VideoPlayer(player)),
      ),
    );
  }
}
