import '../../../../shared/giphy/giphy_picker.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'document_viewer.dart';
import 'package:video_player/video_player.dart';
import 'package:xml/xml.dart';

import '../../../../app/config/app_config.dart';
import '../../../../design_system/colors.dart';
import '../../../../design_system/widgets/foxy_pack.dart';
import '../../domain/entities/room_message_entity.dart';
import 'package:phlio/core/network/media_cache.dart';
import 'package:phlio/core/orientation/phlio_orientation.dart';

/// Preview budgets keep multi-GB uploads out of decoders and memory.
abstract final class AttachmentPreviewPolicy {
  static const largeFileBytes = 1024 * 1024 * 1024;
  static const autoLoadBytes = 20 * 1024 * 1024;
  static const documentReadBytes = 16 * 1024 * 1024;
  static bool canPreview(int bytes) => bytes < largeFileBytes;
  static bool canAutoLoad(int bytes) => bytes > 0 && bytes <= autoLoadBytes;
}

String attachmentSize(int bytes) {
  if (bytes <= 0) return 'File';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < AttachmentPreviewPolicy.largeFileBytes)
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / AttachmentPreviewPolicy.largeFileBytes).toStringAsFixed(1)} GB';
}

String attachmentKindForName(String name) {
  final extension = name.split('.').last.toLowerCase();
  if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic'].contains(extension))
    return 'image';
  if (['mp4', 'mov', 'mkv', 'webm', 'avi'].contains(extension)) return 'video';
  if (['mp3', 'wav', 'ogg', 'm4a', 'flac'].contains(extension)) return 'audio';
  return 'document';
}

/// Extracts a bounded text sample off the UI thread, without unpacking files to disk.
Future<String> documentSample(String path, String name) =>
    compute(_readSample, (path, name));

String _readSample((String, String) input) {
  final file = File(input.$1);
  if (file.lengthSync() > AttachmentPreviewPolicy.documentReadBytes) return '';
  return _extractSample((file.readAsBytesSync(), input.$2));
}

String _extractSample((List<int>, String) input) {
  final (bytes, name) = input;
  final ext = name.split('.').last.toLowerCase();
  if (['txt', 'md', 'json', 'csv', 'xml', 'yaml', 'log'].contains(ext)) {
    return utf8.decode(bytes.take(12000).toList(), allowMalformed: true);
  }
  if (!['docx', 'xlsx', 'pptx'].contains(ext)) return '';
  final archive = ZipDecoder().decodeBytes(bytes);
  final samples = <String>[];
  var total = 0;
  for (final entry in archive) {
    final selected = entry.name == 'word/document.xml' ||
        entry.name == 'xl/sharedStrings.xml' ||
        entry.name == 'xl/worksheets/sheet1.xml' ||
        entry.name == 'ppt/slides/slide1.xml';
    if (!selected || entry.size > 4 * 1024 * 1024 || total > 12000) continue;
    final document =
        XmlDocument.parse(utf8.decode(entry.content, allowMalformed: true));
    final values = document.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 't' || e.name.local == 'v')
        .map((e) => e.innerText)
        .take(200);
    final text = values.join(' ');
    total += text.length;
    samples.add(text);
  }
  return samples
      .join('\n')
      .substring(0, samples.join('\n').length.clamp(0, 12000));
}

class AttachmentPreview extends StatefulWidget {
  const AttachmentPreview(
      {required this.attachment,
      this.compact = false,
      this.mediaOnly = false,
      this.previewHeight,
      this.loadPrivateFile,
      super.key});
  final MessageAttachmentEntity attachment;
  final bool compact;
  final bool mediaOnly;
  final double? previewHeight;
  final Future<String> Function()? loadPrivateFile;
  @override
  State<AttachmentPreview> createState() => _AttachmentPreviewState();
}

class _AttachmentPreviewState extends State<AttachmentPreview> {
  String? _path;
  bool _loading = false;
  bool _unavailable = false;
  Future<String>? _sample;
  VideoPlayerController? _video;
  AudioPlayer? _audio;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    _path = widget.attachment.localPath;
    final a = widget.attachment;
    if (!AttachmentPreviewPolicy.canPreview(a.size)) return;
    if (_path != null) {
      _prepareDocument();
      if (a.kind == 'video') unawaited(_prepareVideo());
    } else if (widget.loadPrivateFile != null &&
        AttachmentPreviewPolicy.canAutoLoad(a.size) &&
        a.kind != 'video' &&
        a.kind != 'audio') {
      unawaited(_load());
    } else if (a.kind == 'document' &&
        AttachmentPreviewPolicy.canAutoLoad(a.size)) {
      unawaited(_load());
    }
  }

  void _prepareDocument() {
    if (_path != null &&
        widget.attachment.kind == 'document' &&
        !widget.attachment.name.toLowerCase().endsWith('.pdf')) {
      _sample = documentSample(_path!, widget.attachment.name);
    }
  }

  Future<void> _load() async {
    if (_loading || !AttachmentPreviewPolicy.canPreview(widget.attachment.size))
      return;
    setState(() {
      _loading = true;
      _unavailable = false;
    });
    try {
      if (widget.loadPrivateFile != null) {
        _path = await widget.loadPrivateFile!();
      } else if (widget.attachment.url.isNotEmpty) {
        final dir = await Directory.systemTemp.createTemp('phlio_preview_');
        _path = '${dir.path}/preview';
        await Dio().download(AppConfig.mediaUrl(widget.attachment.url), _path!);
      }
      if (!mounted) return;
      _prepareDocument();
    } catch (_) {
      if (mounted) _unavailable = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _prepareVideo() async {
    if (_video != null ||
        !AttachmentPreviewPolicy.canPreview(widget.attachment.size)) return;
    if (_path == null && widget.loadPrivateFile != null) await _load();
    if (!mounted || _unavailable) return;
    final controller = _path != null
        ? VideoPlayerController.file(File(_path!))
        : VideoPlayerController.networkUrl(
            Uri.parse(AppConfig.mediaUrl(widget.attachment.url)));
    _video = controller;
    try {
      await controller.initialize();
      if (!mounted) return;
      controller.addListener(_videoChanged);
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  void _videoChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _playAudio() async {
    try {
      if (_audio == null) {
        if (_path == null && widget.loadPrivateFile != null) await _load();
        if (!mounted || _unavailable) return;
        _audio = AudioPlayer();
        _subscriptions.add(_audio!.onDurationChanged.listen((v) {
          if (mounted) setState(() => _duration = v);
        }));
        _subscriptions.add(_audio!.onPositionChanged.listen((v) {
          if (mounted) setState(() => _position = v);
        }));
        _subscriptions.add(_audio!.onPlayerStateChanged.listen((v) {
          if (mounted) setState(() => _playing = v == PlayerState.playing);
        }));
      }
      if (_playing) {
        await _audio!.pause();
      } else {
        final source = _path == null
            ? UrlSource(AppConfig.mediaUrl(widget.attachment.url))
            : DeviceFileSource(_path!);
        await _audio!.play(source);
      }
    } catch (_) {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _video?.removeListener(_videoChanged);
    unawaited(_video?.dispose() ?? Future<void>.value());
    unawaited(_audio?.dispose() ?? Future<void>.value());
    super.dispose();
  }

  String _time(Duration time) =>
      '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';

  Widget _body() {
    final a = widget.attachment;
    if (!AttachmentPreviewPolicy.canPreview(a.size))
      return _placeholder(
          Icons.insert_drive_file_outlined, 'Large file · preview disabled');
    if (_unavailable)
      return _placeholder(Icons.broken_image_outlined, 'Preview unavailable');
    if (_loading)
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    if (a.value.startsWith('giphy:'))
      return GiphyReferenceView(reference: a.value);
    if (a.isSticker) {
      return LayoutBuilder(
        builder: (context, box) {
          final side = box.biggest.shortestSide;
          return Center(
            child: FoxyStickerView(
              id: a.value,
              size: side.isFinite ? side : 120,
              interactive: !widget.compact,
            ),
          );
        },
      );
    }
    if (a.isImage || (a.kind == 'gif' && a.url.isNotEmpty)) {
      if (_path != null)
        return Image.file(File(_path!),
            fit: BoxFit.cover,
            cacheWidth: widget.compact ? 320 : 800,
            errorBuilder: (_, __, ___) => _placeholder(
                Icons.image_not_supported_outlined, 'Preview unavailable'));
      if (widget.loadPrivateFile != null) return _loadButton();
      return phlioNetworkImage(AppConfig.mediaUrl(a.url),
          fit: BoxFit.cover,
          cacheWidth: 800,
          errorBuilder: (_, __, ___) => _placeholder(
              Icons.image_not_supported_outlined, 'Preview unavailable'));
    }
    if (a.kind == 'video') {
      final video = _video;
      if (video == null || !video.value.isInitialized)
        return Center(
            child: IconButton.filledTonal(
                tooltip: 'Preview video',
                icon: const Icon(Icons.play_arrow_rounded),
                onPressed: () async {
                  await _prepareVideo();
                  if (mounted && _video?.value.isInitialized == true)
                    await _video!.play();
                }));
      return Stack(alignment: Alignment.center, children: [
        Center(
            child: AspectRatio(
                aspectRatio: video.value.aspectRatio,
                child: VideoPlayer(video))),
        IconButton.filledTonal(
            tooltip: video.value.isPlaying ? 'Pause video' : 'Play video',
            onPressed: () =>
                video.value.isPlaying ? video.pause() : video.play(),
            icon: Icon(video.value.isPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded)),
        if (!widget.compact && !widget.mediaOnly)
          Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: VideoProgressIndicator(video, allowScrubbing: true)),
        if (!widget.compact)
          Positioned(
              top: 6,
              right: 6,
              child: IconButton.filledTonal(
                  tooltip: 'Full view',
                  icon: const Icon(Icons.fullscreen_rounded),
                  onPressed: () => Navigator.of(context, rootNavigator: true).push(
                      MaterialPageRoute<void>(
                          builder: (_) => RoomVideoFullView(controller: video, title: a.name))))),
      ]);
    }
    if (a.kind == 'audio')
      return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Row(children: [
          IconButton.filledTonal(
              tooltip: _playing ? 'Pause audio' : 'Play audio',
              onPressed: _playAudio,
              icon: Icon(
                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
          const SizedBox(width: 8),
          Expanded(
              child: Column(children: [
            const Icon(Icons.graphic_eq_rounded,
                color: PhlioColors.domainRooms, size: 32),
            Text('${_time(_position)} / ${_time(_duration)}',
                style: const TextStyle(fontSize: 11)),
          ])),
        ]),
        if (!widget.compact && _duration.inMilliseconds > 0)
          Slider(
              value: _position.inMilliseconds
                  .clamp(0, _duration.inMilliseconds)
                  .toDouble(),
              max: _duration.inMilliseconds.toDouble(),
              onChanged: (v) =>
                  _audio?.seek(Duration(milliseconds: v.toInt()))),
      ]);
    if (a.kind == 'document') {
      if (_path == null) return _loadButton();
      if (a.name.toLowerCase().endsWith('.pdf'))
        return PdfDocumentViewBuilder.file(_path!,
            errorBuilder: (_, __, ___) => _placeholder(
                Icons.picture_as_pdf_outlined, 'PDF preview unavailable'),
            builder: (context, document) => document == null
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : PdfPageView(document: document, pageNumber: 1));
      if (_sample != null)
        return FutureBuilder<String>(
            future: _sample,
            builder: (context, snapshot) {
              if (snapshot.hasError || snapshot.data?.isEmpty == true)
                return _placeholder(Icons.description_outlined, 'Document');
              return Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(snapshot.data ?? 'Loading preview…',
                      maxLines: widget.compact ? 3 : 8,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: PhlioColors.textSecondary)));
            });
    }
    return _placeholder(Icons.insert_drive_file_outlined, 'File');
  }

  Future<void> _openPreview() async {
    final a = widget.attachment;
    if (!AttachmentPreviewPolicy.canPreview(a.size)) return;
    if (_path == null &&
        (widget.loadPrivateFile != null || a.kind == 'document')) await _load();
    if (!mounted || _unavailable) return;
    // Documents open full screen, Discord-style.
    if (a.kind == 'document' && _path != null) {
      await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
          builder: (_) => DocumentViewerScreen(path: _path!, name: a.name, sizeLabel: attachmentSize(a.size))));
      return;
    }
    Widget content;
    if (a.kind == 'document' &&
        _path != null &&
        a.name.toLowerCase().endsWith('.pdf')) {
      content = PdfViewer.file(_path!);
    } else if (a.kind == 'document' && _sample != null) {
      content = FutureBuilder<String>(
          future: _sample,
          builder: (context, snapshot) => SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: SelectableText(
                snapshot.data?.isNotEmpty == true
                    ? snapshot.data!
                    : snapshot.hasError
                        ? 'Could not read this document.'
                        : snapshot.hasData
                            ? 'This file format does not have an in-app text preview.'
                            : 'Loading document…',
              )));
    } else if (a.isImage) {
      content = InteractiveViewer(
          maxScale: 5,
          child: Center(
              child: _path != null
                  ? Image.file(File(_path!), fit: BoxFit.contain)
                  : phlioNetworkImage(AppConfig.mediaUrl(a.url),
                      fit: BoxFit.contain)));
    } else {
      content = Center(child: Text('No readable preview for ${a.name}.'));
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(
              backgroundColor: PhlioColors.roomsChat,
              appBar: AppBar(
                  title: Text(a.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis)),
              body: SafeArea(child: content),
            )));
  }

  Widget _placeholder(IconData icon, String label) => Center(
      child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon,
                size: widget.compact ? 24 : 32,
                color: PhlioColors.textSecondary),
            const SizedBox(height: 6),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11)),
          ])));
  Widget _loadButton() => Center(
      child: TextButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.visibility_outlined),
          label: const Text('Load preview')));

  /// Discord's document card: file header, then the inline preview — tap
  /// either to open the document full screen.
  Widget _documentCard() {
    final a = widget.attachment;
    final viewable = docViewable(a.name) && AttachmentPreviewPolicy.canPreview(a.size);
    return Container(
      constraints: const BoxConstraints(maxWidth: 400),
      decoration: BoxDecoration(
        color: PhlioColors.roomsSidebar,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: PhlioColors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DocFileHeader(name: a.name, sizeLabel: attachmentSize(a.size), onOpen: viewable ? _openPreview : null),
        if (viewable)
          GestureDetector(
            onTap: _openPreview,
            child: Container(
              height: widget.compact ? 90 : 170,
              decoration: const BoxDecoration(
                color: PhlioColors.roomsInput,
                border: Border(top: BorderSide(color: PhlioColors.borderSubtle)),
              ),
              child: Stack(fit: StackFit.expand, children: [
                _body(),
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 46,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00182231), Color(0xF2182231)],
                      ),
                    ),
                  ),
                ),
                const Positioned(
                  right: 10,
                  bottom: 8,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.fullscreen_rounded, size: 16, color: PhlioColors.textSecondary),
                    SizedBox(width: 4),
                    Text('Tap to view', style: TextStyle(fontSize: 11.5, color: PhlioColors.textSecondary)),
                  ]),
                ),
              ]),
            ),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => widget.attachment.kind == 'document' && !widget.mediaOnly
      ? _documentCard()
      : Container(
        constraints: const BoxConstraints(maxWidth: 360),
        decoration: BoxDecoration(
            color: PhlioColors.roomsInput,
            borderRadius: BorderRadius.circular(14)),
        clipBehavior: Clip.antiAlias,
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                  onTap: widget.attachment.kind == 'document' ||
                          widget.attachment.isImage
                      ? _openPreview
                      : null,
                  child: SizedBox(
                      height: widget.previewHeight ??
                          (widget.compact
                              ? 74
                              : widget.attachment.kind == 'audio'
                                  ? 120
                                  : widget.mediaOnly
                                      ? 260
                                      : 190),
                      child: _body())),
              if (!widget.compact && !widget.mediaOnly)
                Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.attachment.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text(attachmentSize(widget.attachment.size),
                            style: const TextStyle(
                                fontSize: 11,
                                color: PhlioColors.textSecondary)),
                      ],
                    )),
            ]),
      );
}

/// Full view for a video shared in Rooms: plays the same controller as the
/// chat bubble, edge to edge, and lets the phone rotate to landscape.
class RoomVideoFullView extends StatefulWidget {
  const RoomVideoFullView({required this.controller, required this.title, super.key});

  final VideoPlayerController controller;
  final String title;

  @override
  State<RoomVideoFullView> createState() => _RoomVideoFullViewState();
}

class _RoomVideoFullViewState extends State<RoomVideoFullView> {
  bool _chrome = true;

  VideoPlayerController get _v => widget.controller;

  @override
  void initState() {
    super.initState();
    _v.addListener(_tick);
    if (!_v.value.isPlaying) _v.play();
  }

  @override
  void dispose() {
    _v.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final playing = _v.value.isPlaying;
    return LandscapeAllowed(
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _chrome = !_chrome),
          child: Stack(children: [
            Center(
              child: AspectRatio(
                aspectRatio: _v.value.aspectRatio == 0 ? 16 / 9 : _v.value.aspectRatio,
                child: VideoPlayer(_v),
              ),
            ),
            AnimatedOpacity(
              opacity: _chrome ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: IgnorePointer(
                ignoring: !_chrome,
                child: SafeArea(
                  child: Column(children: [
                    Row(children: [
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close_rounded, color: Colors.white),
                      ),
                      Expanded(
                        child: Text(widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                      ),
                    ]),
                    const Spacer(),
                    IconButton.filledTonal(
                      iconSize: 34,
                      tooltip: playing ? 'Pause video' : 'Play video',
                      onPressed: () => playing ? _v.pause() : _v.play(),
                      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: VideoProgressIndicator(_v,
                          allowScrubbing: true,
                          colors: const VideoProgressColors(
                            playedColor: PhlioColors.brandPeach,
                            bufferedColor: Color(0x55FFFFFF),
                            backgroundColor: Color(0x22FFFFFF),
                          )),
                    ),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
