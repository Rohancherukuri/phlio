// New moment editor, laid out like Instagram's story editor: the photo or
// video fills a rounded 9:16 canvas, a column of labelled tools runs down
// the right (Text, Stickers, Music, Restyle, Label AI, Effects, Save,
// Mention, Draw, Save, Partnership, More), "Add a caption…" sits at the
// bottom, and the bottom bar shares to Your moment or Close Friends.
//
// Photos are flattened with their text/stickers/filter into one PNG before
// upload; videos upload as-is with their layers and filter as data.
// Interactive stickers (poll, question, slider, countdown, add yours, like,
// link, music) are never flattened: they go up as overlays so viewers can
// use them. Templates (also behind Create in the camera) design a photo
// moment from a layout; see shared/moments/templates/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../design_system/colors.dart';
import '../../../../design_system/typography.dart';
import '../../../../design_system/widgets/foxy_stickers.dart';
import '../../../../design_system/widgets/phlio_fox.dart';
import '../../../../shared/media/phlio_look_data.dart';
import '../../../../shared/media/phlio_look_view.dart';
import '../../../../shared/media/smart_filter_editor.dart';
import '../../../../shared/media/smart_filters.dart';
import '../../../../shared/media/story_fx_catalog.dart';
import '../../../../shared/media/story_fx_view.dart';
import '../../../../shared/content/mentions.dart' show MentionTextEditingController;
import '../../../../shared/moments/moments.dart';
import '../../../../shared/moments/moment_features.dart'
    show maybeShowMomentTour, momentDefaultHours, showMomentDurationPicker;
import '../../../../shared/moments/editor/draw_layer.dart';
import '../../../../shared/moments/editor/music_editor.dart';
import '../../../../shared/moments/editor/text_editor.dart';
import '../../../../shared/moments/stickers/sticker_model.dart';
import '../../../../shared/moments/stickers/sticker_tray.dart';
import '../../../../shared/moments/stickers/sticker_views.dart';
import '../../../../shared/moments/templates/template_editor.dart';
import '../../../../shared/moments/templates/template_media.dart';
import '../../../authentication/presentation/controllers/auth_controller.dart';
import '../../../profile/presentation/controllers/avatar_controller.dart';
import '../../../profile/presentation/widgets/snap_audience.dart';
import 'moment_camera.dart';

/// Opens the composer. [addYoursPrompt] starts it with that "Add yours"
/// sticker already placed (answering someone else's prompt).
Future<void> openMomentComposer(BuildContext context, {String? addYoursPrompt}) =>
    Navigator.of(context, rootNavigator: true).push<void>(MaterialPageRoute(
        fullscreenDialog: true, builder: (_) => MomentComposerScreen(addYoursPrompt: addYoursPrompt)));

class _Layer {
  _Layer.text(this.text, this.color, {this.type = 'text'})
      : sticker = null,
        item = null;
  _Layer.sticker(this.sticker)
      : type = 'sticker',
        text = '',
        color = Colors.white,
        item = null;

  /// A tray sticker (poll, location, music…); position / scale live on the layer.
  _Layer.item(MomentSticker this.item)
      : type = 'item',
        text = '',
        color = Colors.white,
        sticker = null;

  final String type; // text | mention | sticker
  String text;
  Color color;
  final String? sticker;
  final MomentSticker? item;
  Offset position = const Offset(.5, .42);
  double scale = 1;
  double rotation = 0;

  bool get interactive => item?.interactive ?? false;

  Map<String, dynamic> toJson() => item != null
      ? (item!
            ..x = position.dx
            ..y = position.dy
            ..scale = scale
            ..rotation = rotation)
          .toJson()
      : {
        'type': type,
        'text': text,
        if (sticker != null) 'sticker': sticker,
        'x': position.dx,
        'y': position.dy,
        'size': 26 * scale,
        'color':
            '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
        if (type == 'mention') 'style': 'pill',
      };
}

/// The moment editor for a post photo: the same tools (text, stickers,
/// draw, filters, effects, templates…) on a 4:5 canvas. Returns the edited
/// photo's path, or null when closed without "Done".
Future<String?> openPostPhotoEditor(BuildContext context, String path) =>
    Navigator.of(context, rootNavigator: true).push<String>(MaterialPageRoute(
        fullscreenDialog: true, builder: (_) => MomentComposerScreen(initialPath: path, forPost: true)));

class MomentComposerScreen extends ConsumerStatefulWidget {
  const MomentComposerScreen(
      {super.key, this.initialPath, this.initialVideo = false, this.addYoursPrompt, this.forPost = false});
  final String? initialPath;
  final bool initialVideo;

  /// Editing a photo for a post (see [openPostPhotoEditor]): 4:5 canvas,
  /// moment-only tools hidden, "Done" returns the flattened photo.
  final bool forPost;

  /// Answering someone's "Add yours": the prompt sticker starts on the canvas.
  final String? addYoursPrompt;
  @override
  ConsumerState<MomentComposerScreen> createState() =>
      _MomentComposerScreenState();
}

class _MomentComposerScreenState extends ConsumerState<MomentComposerScreen> {
  static const _gradients = [
    [Color(0xFF8D78FF), Color(0xFFE795D7)],
    [Color(0xFFE795D7), Color(0xFFFFB58F)],
    [Color(0xFF72A7FF), Color(0xFF8D78FF)],
    [Color(0xFF111925), Color(0xFF3A2A5C)],
    [Color(0xFF68D7CD), Color(0xFF72A7FF)],
  ];
  static const _textColors = [
    Colors.white,
    Colors.black,
    Color(0xFFFFB58F),
    Color(0xFFE795D7),
    Color(0xFF8D78FF),
    Color(0xFF68D7CD),
    Color(0xFFF6D365),
    Color(0xFFF5636B),
  ];

  final _canvasKey = GlobalKey();
  final caption = MentionTextEditingController();
  final layers = <_Layer>[];
  String? mediaPath;
  bool isVideo = false, createMode = false;
  int gradient = 0;
  String filter = 'normal'; // look id (shared/media/phlio_look_data.dart)
  String effect = 'none'; // GPU effect id
  // Story effects catalogue (shared/media/story_fx_catalog.dart): drawn
  // live as data; video time effects (boomerang…) are rendered on upload.
  String? fx;
  double fxAmount = 1;
  String? motion;
  // Snapchat-style info filters (time, weather, place…), kept as data.
  FilterSpec smart = FilterSpec();
  bool _capturing = false; // flattening a photo: bake the look, keep the effect live
  double lookStrength = 1;
  bool commentsOff = false, saveToHighlights = false, aiLabel = false;
  bool busy = false;

  /// How long the moment stays up: 12, 24 (default) or 48 hours. Starts at
  /// your default from Moment settings.
  int hours = 24;
  double volume = .8;
  String? flash; // transient label (filter name)
  VideoPlayerController? video;
  Offset _scaleStartPosition = Offset.zero;
  double _scaleStartValue = 1;
  double _rotationStart = 0;

  /// Song for the moment ({title, artist, url, cover_url}); played in the viewer.
  Map<String, dynamic>? _music;

  /// Draw mode and its strokes (saved as one `drawing` sticker).
  bool drawing = false;
  final List<DrawStroke> _strokes = [];

  /// The right tool rail: labels and every tool, or just the main icons.
  bool _railOpen = true;

  /// The photo / video as picked (before any template), so another template
  /// can be tried on the original.
  TemplateMedia? _source;

  /// A template on a video: the overlay PNG (with a hole) and where the
  /// video plays (shared/moments/templates/template_media.dart).
  ({String overlay, TemplateVideoSlot slot})? _frame;

  /// The template design behind the current media, for "Edit template".
  TemplateDesign? _design;

  /// Pinch-to-crop on the photo: zoom (1-5x) and pan, baked when sharing.
  double _mediaScale = 1, _mediaScaleStart = 1;
  Offset _mediaOffset = Offset.zero;

  @override
  void initState() {
    super.initState();
    if (widget.addYoursPrompt != null) {
      layers.add(_Layer.item(MomentSticker(StickerType.addyours, {'prompt': widget.addYoursPrompt}))
        ..position = const Offset(.5, .72));
    }
    if (widget.initialPath != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setMedia(widget.initialPath!, widget.initialVideo);
      });
    } else {
      // New moment: go straight to the gallery (Camera is in the tools).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) pickGallery();
      });
    }
    if (!widget.forPost) {
      momentDefaultHours().then((h) {
        if (mounted) setState(() => hours = h);
      });
    }
  }

  Future<void> pickLength() async {
    final picked = await showMomentDurationPicker(context, current: hours);
    if (picked != null && mounted) {
      setState(() => hours = picked);
      _say('Your moment will last $picked hours');
    }
  }

  @override
  void dispose() {
    caption.dispose();
    video?.dispose();
    super.dispose();
  }

  void _say(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  bool get hasContent => mediaPath != null || createMode;

  Future<void> _setMedia(String path, bool asVideo, {bool fromTemplate = false}) async {
    final old = video;
    video = null;
    await old?.dispose();
    setState(() {
      mediaPath = path;
      isVideo = asVideo;
      createMode = false;
      _frame = null;
      _mediaScale = 1;
      _mediaOffset = Offset.zero;
      if (!fromTemplate) {
        _source = TemplateMedia(path, video: asVideo);
        _design = null;
      }
    });
    if (asVideo) {
      final controller = VideoPlayerController.file(File(path));
      video = controller;
      try {
        await controller.initialize();
        await controller.setLooping(true);
        await controller.setVolume(volume);
        await controller.play();
      } catch (_) {
        _say('Could not play this video.');
      }
      if (mounted) setState(() {});
    }
  }

  Future<void> pickGallery() async {
    try {
      final picked = await ImagePicker().pickMedia();
      if (picked == null) return;
      final lower = picked.path.toLowerCase();
      await _setMedia(
          picked.path,
          ['.mp4', '.mov', '.m4v', '.webm', '.3gp']
              .any((ext) => lower.endsWith(ext)));
    } catch (_) {
      _say('Could not open your gallery.');
    }
  }

  Future<void> openCamera() async {
    final result = await openMomentCamera(context);
    if (result == null || !mounted) return;
    if (result.create) {
      await templates();
      return;
    }
    if (result.path != null) await _setMedia(result.path!, result.video);
  }

  // -- Tools ----------------------------------------------------------------

  /// Templates (portraits, collages, creator, trending, quotes): the
  /// finished design comes back as a photo; "Start blank" is the classic
  /// text-on-gradient moment.
  Future<void> templates() async {
    // Like Instagram's "Use template": with a photo / video already picked,
    // every design shows it and the editor starts with it in place.
    final out = await openMomentTemplates(context, media: hasContent && !createMode ? _source : null);
    if (out == null || !mounted) return;
    await _applyTemplate(out);
  }

  /// "Edit template": reopens the design with every frame, crop and text.
  Future<void> editTemplate() async {
    final design = _design;
    if (design == null) return;
    final out = await editMomentTemplate(context, design, media: _source);
    if (out == null || !mounted) return;
    await _applyTemplate(out);
  }

  Future<void> _applyTemplate(TemplateOutcome out) async {
    if (out.videoSlot != null) {
      // The video stays as it is; the design goes over it with a hole.
      final source = _source!;
      if (mediaPath != source.path || !isVideo) await _setMedia(source.path, true);
      setState(() {
        _frame = (overlay: out.path!, slot: out.videoSlot!);
        _design = out.design;
      });
      _addToCaption([...out.tags, ...out.mentions]);
      _say('Template applied · add effects, stickers or music, then share');
      return;
    }
    if (out.blank) {
      await video?.dispose();
      setState(() {
        video = null;
        mediaPath = null;
        isVideo = false;
        createMode = true;
      });
      await addText();
      return;
    }
    if (out.prompt != null) {
      // Joining a trending "Add yours": the prompt sticker, then a photo.
      setState(() => layers.add(_Layer.item(MomentSticker(StickerType.addyours, {'prompt': out.prompt}))
        ..position = const Offset(.5, .72)));
      if (mediaPath == null && !createMode) await pickGallery();
      return;
    }
    await _setMedia(out.path!, false, fromTemplate: true);
    setState(() => _design = out.design);
    _addToCaption([...out.tags, ...out.mentions]);
    _say('Template applied · add effects, stickers or music, then share');
  }

  void _addToCaption(List<String> words) {
    final extra = words.where((t) => t.isNotEmpty && !caption.text.contains(t)).join(' ');
    if (extra.isNotEmpty) {
      caption.text = caption.text.trim().isEmpty ? extra : '${caption.text.trim()} $extra';
    }
  }

  /// The sticker tray (Location, Mention, Music, Poll, Questions…).
  Future<void> stickers() async {
    final me = ref.read(authControllerProvider).valueOrNull;
    final pick = await showStickerTray(context, userName: me?.fullName ?? 'You');
    if (pick == null || !mounted) return;
    if (pick.templates) return templates();
    var s = pick.sticker!;
    if (s.type == StickerType.music) {
      // Music from the tray goes through the music editor too.
      final song = await openMusicEditor(context, Map<String, dynamic>.from(s.data));
      if (song == null || !mounted) return;
      layers.removeWhere((l) => l.item?.type == StickerType.music);
      s = MomentSticker(StickerType.music, song, x: .5, y: .72);
      _music = song;
    }
    setState(() => layers.add(_Layer.item(s)..position = Offset(s.x, s.y)));
  }

  /// Music: pick a song (Phlio Stream or Audius); adds its sticker.
  Future<void> music() async {
    final picked = await pickMomentSong(context);
    if (picked == null || !mounted) return;
    final song = await openMusicEditor(context, picked);
    if (song == null || !mounted) return;
    setState(() {
      layers.removeWhere((l) => l.item?.type == StickerType.music);
      _music = song;
      layers.add(_Layer.item(MomentSticker(StickerType.music, song))..position = const Offset(.5, .72));
    });
  }

  /// Re-open the music editor for the song already on the moment.
  Future<void> editMusic(MomentSticker item) async {
    final song = await openMusicEditor(context, Map<String, dynamic>.from(item.data));
    if (song == null || !mounted) return;
    setState(() {
      item.data = song;
      _music = song;
    });
  }

  /// Draw mode: strokes become (or update) one drawing sticker on Done.
  void startDrawing() {
    final existing = layers.where((l) => l.item?.type == StickerType.drawing).firstOrNull;
    _strokes
      ..clear()
      ..addAll(strokesFrom(existing?.item?.data['strokes']));
    setState(() => drawing = true);
  }

  void finishDrawing() {
    setState(() {
      drawing = false;
      layers.removeWhere((l) => l.item?.type == StickerType.drawing);
      if (_strokes.isNotEmpty) {
        // Drawn first so stickers and text stay on top of it.
        layers.insert(
            0,
            _Layer.item(MomentSticker(StickerType.drawing, {'strokes': [for (final s in _strokes) s.toJson()]}))
              ..position = const Offset(.5, .5));
      }
    });
  }

  Future<({String text, Color color})?> _textDialog(
      {String initial = '',
      Color color = Colors.white,
      String hint = 'Type something…'}) {
    final controller = TextEditingController(text: initial);
    var selected = color;
    return showDialog<({String text, Color color})>(
      context: context,
      barrierColor: Colors.black87,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setInner) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: controller,
              autofocus: true,
              maxLines: null,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: selected, fontSize: 28, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: const TextStyle(color: Colors.white38),
                  border: InputBorder.none),
            ),
            const SizedBox(height: 18),
            Wrap(spacing: 10, children: [
              for (final c in _textColors)
                GestureDetector(
                  onTap: () => setInner(() => selected = c),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: selected == c ? Colors.white : Colors.white38,
                          width: selected == c ? 3 : 1),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: () => Navigator.pop(
                  dialog, (text: controller.text.trim(), color: selected)),
              child: const Text('Done'),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> addText({String? startWith}) async {
    final data = await openMomentTextEditor(context, startWith: startWith);
    if (data == null || data.isEmpty || !mounted) return;
    setState(() => layers.add(_Layer.item(MomentSticker(StickerType.word, data))..position = const Offset(.5, .4)));
  }

  /// Edit a text layer (old plain text layers become styled text).
  Future<void> editText(_Layer layer) async {
    final item = layer.item;
    final data = await openMomentTextEditor(context,
        initial: item != null
            ? Map<String, dynamic>.from(item.data)
            : {'word': layer.text, 'color': richToHex(layer.color), 'bg': layer.type == 'mention' ? 2 : 0});
    if (data == null || !mounted) return;
    setState(() {
      if (data.isEmpty) {
        layers.remove(layer);
      } else if (item != null) {
        item.data = data;
      } else {
        final i = layers.indexOf(layer);
        layers[i] = _Layer.item(MomentSticker(StickerType.word, data))
          ..position = layer.position
          ..scale = layer.scale
          ..rotation = layer.rotation;
      }
    });
  }

  Future<void> addMention() => addText(startWith: '@');

  Future<void> addSticker() async {
    final id = await showFoxyStickerSheet(context,
        includeGiphy: false, includeFaces: false);
    if (id != null) setState(() => layers.add(_Layer.sticker(id)));
  }

  void restyle() {
    final next = momentFilters[
        (momentFilters.indexOf(filter) + 1) % momentFilters.length];
    _setFilter(next);
  }

  void _setFilter(String next) {
    setState(() {
      filter = next;
      lookStrength = 1;
      flash = phlioLookNames[next] ?? next;
    });
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => flash = null);
    });
  }

  /// Instagram-style sheet: Filters (looks with a strength slider) and
  /// Effects, both previewed live on your photo/video with the GPU shader.
  /// Snapchat-style smart filters: info overlays drawn live, saved as data.
  Future<void> smartFilters() async {
    if (!hasContent) {
      _say('Add a photo or video first.');
      return;
    }
    final edited = await openSmartFilterEditor(context,
        media: _background(), initial: smart);
    if (edited != null && mounted) setState(() => smart = edited);
  }

  Future<void> effects() async {
    final thumb = SizedBox.expand(
      child: mediaPath != null && !isVideo
          ? Image.file(File(mediaPath!), fit: BoxFit.cover, cacheWidth: 200)
          : DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(colors: _gradients[gradient]))),
    );
    var tab = 0;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: const Color(0xF0101722),
      barrierColor: Colors.black12,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) => SafeArea(
          child: SizedBox(
            height: 210,
            child: Column(children: [
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (final (i, label) in [(0, 'Filters'), (1, 'Effects')])
                  TextButton(
                    onPressed: () => setSheet(() => tab = i),
                    child: Text(label,
                        style: TextStyle(
                            color: tab == i ? Colors.white : Colors.white54,
                            fontWeight: tab == i ? FontWeight.w800 : FontWeight.w500)),
                  ),
              ]),
              if (tab == 0 && filter != 'normal' && !isVideo)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Slider(
                    value: lookStrength,
                    onChanged: (v) {
                      setState(() => lookStrength = v);
                      setSheet(() {});
                    },
                  ),
                ),
              Expanded(
                child: PhlioLookStrip(
                  effect: tab == 1,
                  selected: tab == 1 ? effect : filter,
                  thumb: thumb,
                  onPick: (id) {
                    if (tab == 1) {
                      setState(() => effect = id);
                    } else {
                      _setFilter(id);
                    }
                    setSheet(() {});
                  },
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  /// The full effects catalogue (Classic, Vintage, Lens, Light, Art,
  /// Animated, Motion…). AR and AI effects say "coming soon".
  Future<void> storyEffects() async {
    if (!hasContent) {
      _say('Add a photo or video first.');
      return;
    }
    final thumb = SizedBox.expand(
      child: mediaPath != null && !isVideo
          ? Image.file(File(mediaPath!), fit: BoxFit.cover, cacheWidth: 220)
          : DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: _gradients[gradient]))),
    );
    await openStoryFxSheet(
      context,
      thumb: thumb,
      isVideo: isVideo,
      current: StoryFxChoice(fx: fx, motion: motion, amount: fxAmount),
      onChanged: (choice) {
        final named = choice.fx != fx;
        setState(() {
          fx = choice.fx;
          motion = choice.motion;
          fxAmount = choice.amount;
          if (named && choice.fx != null) flash = storyFxById[choice.fx]?.name;
        });
        if (named) {
          Future<void>.delayed(const Duration(milliseconds: 900), () {
            if (mounted) setState(() => flash = null);
          });
        }
      },
    );
  }

  Future<void> saveToDevice() async {
    if (!hasContent) return _say('Add a photo or video first.');
    try {
      final permission = await PhotoManager.requestPermissionExtend();
      if (!permission.hasAccess) return _say('Allow photo access to save.');
      if (isVideo) {
        await PhotoManager.editor.saveVideo(File(mediaPath!),
            title: 'phlio_moment_${DateTime.now().millisecondsSinceEpoch}');
      } else {
        final file = await _flatten();
        await PhotoManager.editor.saveImageWithPath(file.path,
            title: 'phlio_moment_${DateTime.now().millisecondsSinceEpoch}');
      }
      _say('Saved to your gallery');
    } catch (_) {
      _say('Could not save to your gallery.');
    }
  }

  Future<void> more() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setInner) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(
              secondary: const Icon(Icons.comments_disabled_outlined),
              title: const Text('Turn off commenting'),
              subtitle:
                  const Text('People won\'t be able to reply to this moment'),
              value: commentsOff,
              onChanged: (value) {
                setInner(() {});
                setState(() => commentsOff = value);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () {
                Navigator.pop(sheet);
                pickGallery();
              },
            ),
            if (hasContent)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded,
                    color: PhlioColors.danger),
                title: const Text('Discard',
                    style: TextStyle(color: PhlioColors.danger)),
                onTap: () {
                  Navigator.pop(sheet);
                  video?.dispose();
                  setState(() {
                    video = null;
                    mediaPath = null;
                    createMode = false;
                    layers.clear();
                    filter = 'normal';
                    effect = 'none';
                    fx = null;
                    motion = null;
                    lookStrength = 1;
                  });
                },
              ),
          ]),
        ),
      ),
    );
  }

  void comingSoon(String feature) =>
      _say('$feature for moments is coming soon.');

  // -- Publishing -------------------------------------------------------------

  Future<File> _flatten() async {
    // Animated effects (glitch, VHS, light leaks…) stay live in the viewer,
    // so they're left out of the flattened PNG and sent as data instead.
    // Interactive stickers are left out too (they stay live as overlays).
    if (effect != 'none' || fx != null || layers.any((l) => l.interactive)) {
      setState(() => _capturing = true);
      await WidgetsBinding.instance.endOfFrame;
    }
    try {
      return await _capture();
    } finally {
      if (mounted && _capturing) setState(() => _capturing = false);
    }
  }

  Future<File> _capture() async {
    final boundary =
        _canvasKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final ratio = 1080 / boundary.size.width;
    final image = await boundary.toImage(pixelRatio: ratio.clamp(1.0, 4.0));
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = await getTemporaryDirectory();
    final file =
        File('${dir.path}/moment_${DateTime.now().millisecondsSinceEpoch}.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    return file;
  }

  /// Post mode: bake everything (filters, stickers, text, drawing, smart
  /// filters) into one photo and hand it back to the post composer.
  Future<void> finishForPost() async {
    if (busy || !hasContent) return;
    setState(() => busy = true);
    try {
      final file = await _capture();
      if (mounted) Navigator.of(context).pop(file.path);
    } catch (_) {
      if (mounted) _say('Could not save the edit. Try again.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> publish({bool closeFriends = false}) async {
    if (busy) return;
    if (!hasContent) {
      _say('Add a photo or video first.');
      return;
    }
    var audience = const SnapAudience(mode: 'everyone');
    if (closeFriends) {
      final picked = await pickSnapAudience(
          context, const SnapAudience(mode: 'close_friends'));
      if (picked == null || !mounted) return;
      audience = picked;
    }
    setState(() => busy = true);
    try {
      final MultipartFile upload;
      Map<String, dynamic>? templateOverlay;
      final frame = _frame;
      if (isVideo && frame != null) {
        // Upload the design overlay first; the viewer draws it over the video.
        final res = await getIt<ApiClient>().dio.post('/social/composer/upload',
            data: FormData.fromMap({
              'file': await MultipartFile.fromFile(frame.overlay,
                  filename: 'template.png', contentType: DioMediaType('image', 'png')),
            }));
        templateOverlay = {
          'type': 'template',
          'data': {'url': (res.data as Map)['url'], 'slot': frame.slot.toJson()},
        };
      }
      if (isVideo) {
        upload = await MultipartFile.fromFile(mediaPath!,
            filename: mediaPath!.split(Platform.pathSeparator).last,
            contentType: DioMediaType('video', 'mp4'));
      } else {
        final flat = await _flatten();
        upload = await MultipartFile.fromFile(flat.path,
            filename: 'moment.png', contentType: DioMediaType('image', 'png'));
      }
      await getIt<ApiClient>().dio.post(
            '/social/moments',
            data: FormData.fromMap({
              'file': upload,
              'caption': caption.text.trim(),
              'audience': audience.mode,
              'recipients': jsonEncode(audience.recipients),
              'duration_hours': '$hours',
              'allow_comments': (!commentsOff).toString(),
              'overlays': jsonEncode([
                if (templateOverlay != null) templateOverlay,
                for (final l in layers)
                  if (isVideo || l.interactive) l.toJson()
              ]),
              if (_music != null) 'music': jsonEncode(_music),
              // Photos: the look is baked into the PNG; the effect plays live.
              'filter': isVideo ? joinMomentFilter(filter, effect) : joinMomentFilter('normal', effect),
              if (smart.overlays.isNotEmpty || fx != null || filter != 'normal' || effect != 'none')
                'filter_spec': jsonEncode((FilterSpec(
                  look: isVideo ? filter : 'normal',
                  effect: effect == 'none' ? null : effect,
                  strength: lookStrength.clamp(0.0, 1.0),
                  overlays: smart.overlays,
                  fx: fx,
                  fxAmount: fxAmount,
                  // Photos bake the filter in; keep its name for the viewer.
                  appliedLook: isVideo ? null : filter,
                )).toJson()),
              // Who's tagged (mention layers are flattened into photos), so
              // the viewer can show "@a, @b" under your name.
              'mentions': jsonEncode([
                for (final l in layers)
                  if (l.type == 'mention' && l.text.trim().isNotEmpty)
                    l.text.trim().replaceFirst('@', '')
                  else if (l.item?.type == StickerType.mention)
                    '${l.item!.data['text'] ?? ''}'.replaceFirst('@', '')
              ].where((u) => u.isNotEmpty).toList()),
              // Boomerang, slow motion… rendered into the clip by the server.
              if (isVideo && motion != null) 'edits': jsonEncode({'motion': motion}),
              'highlight': saveToHighlights ? 'Highlights' : '',
              'ai_label': aiLabel.toString(),
            }),
            options: Options(
                sendTimeout: const Duration(minutes: 3),
                receiveTimeout: const Duration(minutes: 3)),
          );
      refreshMoments(ref);
      ref.invalidate(momentHighlightsProvider);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final root = Navigator.of(context, rootNavigator: true);
      Navigator.pop(context);
      // After your first moment: a short tour of what's new (once).
      unawaited(Future<void>.delayed(const Duration(milliseconds: 600), () async {
        if (root.mounted) await maybeShowMomentTour(root.context);
      }));
      messenger.showSnackBar(SnackBar(
          content: Text(closeFriends
              ? 'Shared with ${audience.listName ?? 'your close friends'} for $hours hours'
              : 'Your moment is live for $hours hours')));
    } catch (_) {
      if (mounted) _say('Could not share your moment. Try again.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // -- UI -----------------------------------------------------------------------

  // The story effect stays live (sent as data), so it's left out of the
  // flattened photo like the animated effects.
  Widget _filtered(String name, Widget child) => StoryFxLayer(
      fx: _capturing ? null : fx,
      amount: fxAmount,
      child: PhlioLook(
          look: name,
          strength: lookStrength,
          effect: _capturing ? 'none' : effect,
          child: child));

  Widget _background() {
    if (createMode) {
      return GestureDetector(
        onTap: () =>
            setState(() => gradient = (gradient + 1) % _gradients.length),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: _gradients[gradient]),
          ),
        ),
      );
    }
    if (mediaPath == null) {
      // Nothing picked yet: everything lives in the right-hand tools; a tap
      // on the empty canvas reopens the gallery.
      return GestureDetector(
        onTap: pickGallery,
        child: Container(
          color: const Color(0xFF15181E),
          padding: const EdgeInsets.only(right: 120),
          alignment: Alignment.center,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.auto_awesome_motion_rounded,
                color: Colors.white38, size: 48),
            const SizedBox(height: 12),
            Text('Share a moment\nfor 24 hours',
                textAlign: TextAlign.center,
                style: PhlioTypography.bodyLarge.copyWith(color: Colors.white70)),
          ]),
        ),
      );
    }
    if (isVideo) {
      final controller = video;
      if (controller == null || !controller.value.isInitialized) {
        return const ColoredBox(
            color: Colors.black,
            child: Center(child: CircularProgressIndicator()));
      }
      final player = FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
            width: controller.value.size.width,
            height: controller.value.size.height,
            child: VideoPlayer(controller)),
      );
      final frame = _frame;
      if (frame != null) {
        // Template on a video: the video plays inside its frame.
        return TemplateVideoFrame(
          slot: frame.slot,
          overlay: FileImage(File(frame.overlay)),
          media: SizedBox(
              width: controller.value.size.width,
              height: controller.value.size.height,
              child: _filtered(filter, player)),
        );
      }
      return _filtered(filter, player);
    }
    // Photo: pinch and drag with your fingers to crop; double-tap resets.
    return LayoutBuilder(builder: (_, constraints) => GestureDetector(
      onScaleStart: (_) => _mediaScaleStart = _mediaScale,
      onScaleUpdate: (d) => setState(() {
        _mediaScale = (_mediaScaleStart * d.scale).clamp(1.0, 5.0);
        final box = constraints.biggest;
        final maxX = (_mediaScale - 1) * box.width / 2, maxY = (_mediaScale - 1) * box.height / 2;
        final o = _mediaOffset + d.focalPointDelta;
        _mediaOffset = Offset(o.dx.clamp(-maxX, maxX), o.dy.clamp(-maxY, maxY));
      }),
      onDoubleTap: () => setState(() {
        _mediaScale = 1;
        _mediaOffset = Offset.zero;
      }),
      child: ClipRect(
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..translate(_mediaOffset.dx, _mediaOffset.dy)
            ..scale(_mediaScale),
          child: _filtered(filter, Image.file(File(mediaPath!), fit: BoxFit.cover)),
        ),
      ),
    ));
  }

  /// Tapping a tray sticker in the composer cycles its look (pills, music,
  /// Phlio type stickers), like Instagram.
  void _restyleItem(MomentSticker item) {
    const styled = {StickerType.location, StickerType.mention, StickerType.hashtag, StickerType.link, StickerType.music};
    if (styled.contains(item.type)) {
      setState(() => item.data['style'] = ((item.data['style'] as num? ?? 0).toInt() + 1) % 3);
    } else if (item.type == StickerType.word) {
      const styles = ['bubble', 'chrome', 'burst', 'tv', 'holo', 'neon', 'tag'];
      setState(() => item.data['style'] = styles[(styles.indexOf('${item.data['style']}') + 1) % styles.length]);
    }
  }

  Widget _layer(_Layer layer, Size canvas) {
    if (_capturing && layer.interactive) return const SizedBox.shrink();
    final item = layer.item;
    // The drawing covers the canvas and isn't dragged (and hides while
    // you're drawing, since the draw overlay shows the live strokes).
    if (item?.type == StickerType.drawing) {
      if (drawing) return const SizedBox.shrink();
      return IgnorePointer(
        child: Center(child: Transform.scale(scale: canvas.width / 360, child: MomentStickerView(item!))),
      );
    }
    final content = item != null
        ? Transform.scale(scale: canvas.width / 360 * layer.scale, child: MomentStickerView(item))
        : layer.type == 'sticker'
        ? PhlioStickerView(
            stickerId: layer.sticker!,
            size: 110 * layer.scale,
            interactive: false)
        : Container(
            constraints: BoxConstraints(maxWidth: canvas.width * .86),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: layer.type == 'mention'
                  ? Colors.black.withValues(alpha: .45)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(layer.text,
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: layer.color,
                    fontSize: 26 * layer.scale,
                    fontWeight: FontWeight.w700,
                    shadows: const [
                      Shadow(color: Colors.black54, blurRadius: 6)
                    ])),
          );
    return Align(
      alignment:
          Alignment(layer.position.dx * 2 - 1, layer.position.dy * 2 - 1),
      child: GestureDetector(
        onTap: item != null
            ? () => item.type == StickerType.music
                ? editMusic(item)
                : item.type == StickerType.word && item.data['style'] == 'rich'
                    ? editText(layer)
                    : _restyleItem(item)
            : layer.type == 'sticker'
                ? null
                : () => editText(layer),
        onLongPress: () => setState(() {
          layers.remove(layer);
          if (item?.type == StickerType.music) _music = null;
        }),
        onScaleStart: (_) {
          _scaleStartPosition = layer.position;
          _scaleStartValue = layer.scale;
          _rotationStart = layer.rotation;
        },
        onScaleUpdate: (details) => setState(() {
          _scaleStartPosition += Offset(
              details.focalPointDelta.dx / canvas.width,
              details.focalPointDelta.dy / canvas.height);
          layer.position = Offset(_scaleStartPosition.dx.clamp(.05, .95),
              _scaleStartPosition.dy.clamp(.05, .95));
          layer.scale = (_scaleStartValue * details.scale).clamp(item != null ? .3 : .5, 3.0);
          if (details.pointerCount > 1) layer.rotation = _rotationStart + details.rotation;
        }),
        child: Transform.rotate(angle: layer.rotation, child: content),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(authControllerProvider).valueOrNull;
    final allTools = <({String label, Widget icon, VoidCallback onTap, bool on})>[
      (
        label: 'Text',
        icon: const Text('Aa',
            style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                color: Colors.white)),
        onTap: addText,
        on: false
      ),
      (
        label: 'Stickers',
        icon: const Icon(Icons.sticky_note_2_outlined),
        onTap: stickers,
        on: false
      ),
      (
        label: 'Audio',
        icon: const Icon(Icons.music_note_outlined),
        onTap: music,
        on: _music != null
      ),
      (
        label: 'Restyle',
        icon: const Icon(Icons.brush_outlined),
        onTap: restyle,
        on: filter != 'normal'
      ),
      (
        label: 'Mention',
        icon: const Icon(Icons.alternate_email_rounded),
        onTap: addMention,
        on: false
      ),
      (
        label: 'Effects',
        icon: const Icon(Icons.auto_fix_high_outlined),
        onTap: effects,
        on: false
      ),
      (
        label: 'Draw',
        icon: const Icon(Icons.gesture_rounded),
        onTap: startDrawing,
        on: false
      ),
      (
        label: 'Templates',
        icon: const Icon(Icons.dashboard_customize_outlined),
        onTap: templates,
        on: false
      ),
      (
        label: 'Filters',
        icon: const Icon(Icons.filter_vintage_outlined),
        onTap: smartFilters,
        on: smart.overlays.isNotEmpty
      ),
      (
        label: 'Story FX',
        icon: const Icon(Icons.auto_awesome_motion_outlined),
        onTap: storyEffects,
        on: fx != null || motion != null
      ),
      (
        label: 'Length · ${hours}h',
        icon: const Icon(Icons.timelapse_rounded),
        onTap: pickLength,
        on: hours != 24
      ),
      (
        label: 'Label AI',
        icon: const Icon(Icons.auto_awesome_outlined),
        onTap: () {
          setState(() => aiLabel = !aiLabel);
          _say(aiLabel ? 'Labelled as made with AI' : 'AI label removed');
        },
        on: aiLabel
      ),
      (
        label: 'Camera',
        icon: const Icon(Icons.photo_camera_outlined),
        onTap: openCamera,
        on: false
      ),
      (
        label: 'Bookmark',
        icon: Icon(saveToHighlights
            ? Icons.bookmark_rounded
            : Icons.bookmark_border_rounded),
        onTap: () {
          setState(() => saveToHighlights = !saveToHighlights);
          _say(saveToHighlights
              ? 'Will also be saved to your highlights'
              : 'Won\'t be added to highlights');
        },
        on: saveToHighlights
      ),
      (
        label: 'Save to device',
        icon: const Icon(Icons.download_rounded),
        onTap: saveToDevice,
        on: false
      ),
      (
        label: 'Partnership',
        icon: const Icon(Icons.handshake_outlined),
        onTap: () => comingSoon('Partnerships'),
        on: false
      ),
      (
        label: 'More',
        icon: const Icon(Icons.more_horiz_rounded),
        onTap: more,
        on: commentsOff
      ),
    ];
    // Posts keep the editing tools; moment-only ones (length, highlights,
    // live effects, audio, commenting…) are hidden.
    const momentOnly = ['Length', 'Label AI', 'Bookmark', 'Partnership', 'Audio', 'Story FX', 'More', 'Camera'];
    final tools = widget.forPost
        ? [for (final t in allTools) if (!momentOnly.any(t.label.startsWith)) t]
        : allTools;

    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: widget.forPost ? 4 / 5 : 9 / 16,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(22),
                    child: LayoutBuilder(builder: (context, box) {
                      final canvas = Size(box.maxWidth, box.maxHeight);
                      return Stack(fit: StackFit.expand, children: [
                        RepaintBoundary(
                          key: _canvasKey,
                          child: Stack(fit: StackFit.expand, children: [
                            _background(),
                            if (aiLabel && hasContent)
                              const Positioned(
                                left: 14,
                                bottom: 70,
                                child: _AiChip(),
                              ),
                            for (final layer in layers) _layer(layer, canvas),
                            // A post photo bakes its smart filters in.
                            if (widget.forPost) SmartFilterLayer(spec: smart),
                          ]),
                        ),
                        // Smart filters stay data (editable after posting),
                        // so they're drawn over the canvas, not baked in.
                        if (!widget.forPost) SmartFilterLayer(spec: smart),
                        if (flash != null)
                          IgnorePointer(
                            child: Center(
                              child: Text(flash!,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 30,
                                      fontWeight: FontWeight.w700,
                                      shadows: [
                                        Shadow(
                                            color: Colors.black54,
                                            blurRadius: 12)
                                      ])),
                            ),
                          ),
                        Positioned(
                          left: 10,
                          top: 10,
                          child: Material(
                            color: Colors.black38,
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Back',
                              onPressed: busy
                                  ? null
                                  : () => Navigator.maybePop(context),
                              icon: const Icon(Icons.arrow_back_rounded,
                                  color: Colors.white),
                            ),
                          ),
                        ),
                        if (_design != null)
                          Positioned(
                            left: 62,
                            top: 14,
                            child: Material(
                              color: Colors.black45,
                              borderRadius: BorderRadius.circular(20),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(20),
                                onTap: busy ? null : editTemplate,
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.dashboard_customize_outlined, color: Colors.white, size: 18),
                                    SizedBox(width: 6),
                                    Text('Edit template',
                                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                                  ]),
                                ),
                              ),
                            ),
                          ),
                        // Right tool rail: open shows every tool with its
                        // label; closed keeps the main four icons.
                        if (!drawing)
                          Positioned(
                            right: 8,
                            top: 8,
                            bottom: 64,
                            child: SingleChildScrollView(
                              child: AnimatedSize(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.topRight,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    for (final tool in _railOpen ? tools : tools.take(4))
                                      _ToolButton(
                                        label: tool.label,
                                        icon: tool.icon,
                                        on: tool.on,
                                        showLabel: _railOpen,
                                        onTap: busy ? () {} : tool.onTap,
                                      ),
                                    GestureDetector(
                                      onTap: () => setState(() => _railOpen = !_railOpen),
                                      child: Container(
                                        width: 46,
                                        height: 30,
                                        margin: const EdgeInsets.only(top: 4),
                                        decoration: BoxDecoration(color: const Color(0xCC1B1F27), borderRadius: BorderRadius.circular(15)),
                                        child: Icon(_railOpen ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                                            color: Colors.white),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (drawing)
                          Positioned.fill(
                            child: DrawOverlay(
                              strokes: _strokes,
                              onChanged: () {},
                              onDone: finishDrawing,
                            ),
                          ),
                        if (isVideo && video != null)
                          Positioned(
                            left: 14,
                            top: canvas.height * .32,
                            child: _VolumeSlider(
                              value: volume,
                              onChanged: (v) {
                                setState(() => volume = v);
                                video?.setVolume(v);
                              },
                            ),
                          ),
                        Positioned(
                          left: 14,
                          right: 90,
                          bottom: 14,
                          child: TextField(
                            controller: caption,
                            maxLength: 500,
                            style: const TextStyle(color: Colors.white),
                            decoration: const InputDecoration(
                              counterText: '',
                              hintText: 'Add a caption…',
                              hintStyle: TextStyle(color: Colors.white70),
                              border: InputBorder.none,
                            ),
                          ),
                        ),
                        if (busy)
                          const ColoredBox(
                              color: Colors.black45,
                              child:
                                  Center(child: CircularProgressIndicator())),
                      ]);
                    }),
                  ),
                ),
              ),
            ),
            // Share bar (post mode: one "Done").
            if (widget.forPost)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        backgroundColor: PhlioColors.brandViolet,
                        foregroundColor: Colors.white,
                        shape: const StadiumBorder()),
                    onPressed: busy || !hasContent ? null : finishForPost,
                    icon: busy
                        ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.check_rounded),
                    label: const Text('Done', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                  ),
                ),
              )
            else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Row(children: [
                Expanded(
                  child: _SharePill(
                    onTap: () => publish(),
                    leading: SizedBox(
                        width: 28,
                        height: 28,
                        child: MeAvatar(name: me?.fullName ?? 'You', size: 28)),
                    label: 'Your moment',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _SharePill(
                    onTap: () => publish(closeFriends: true),
                    leading: Container(
                      width: 28,
                      height: 28,
                      decoration: const BoxDecoration(
                          color: Color(0xFF2BC25B), shape: BoxShape.circle),
                      child: const Icon(Icons.star_rounded,
                          color: Colors.white, size: 18),
                    ),
                    label: 'Close Friends',
                  ),
                ),
                const SizedBox(width: 10),
                Material(
                  color: PhlioColors.brandViolet,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: busy ? null : () => publish(),
                    child: const SizedBox(
                      width: 54,
                      height: 54,
                      child: Icon(Icons.arrow_forward_ios_rounded,
                          color: Colors.white, size: 22),
                    ),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton(
      {required this.label,
      required this.icon,
      required this.onTap,
      this.on = false,
      this.showLabel = true});
  final String label;
  final Widget icon;
  final VoidCallback onTap;
  final bool on, showLabel;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (showLabel) Text(label,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    shadows: [Shadow(color: Colors.black87, blurRadius: 8)])),
            const SizedBox(width: 10),
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on
                    ? PhlioColors.brandViolet.withValues(alpha: .85)
                    : const Color(0xCC1B1F27),
              ),
              alignment: Alignment.center,
              child: IconTheme(
                  data: const IconThemeData(color: Colors.white, size: 22),
                  child: icon),
            ),
          ]),
        ),
      );
}

class _SharePill extends StatelessWidget {
  const _SharePill(
      {required this.onTap, required this.leading, required this.label});
  final VoidCallback onTap;
  final Widget leading;
  final String label;

  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0xFF1E2229),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(children: [
              leading,
              const SizedBox(width: 10),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PhlioTypography.bodyStrong
                        .copyWith(color: Colors.white)),
              ),
            ]),
          ),
        ),
      );
}

class _VolumeSlider extends StatelessWidget {
  const _VolumeSlider({required this.value, required this.onChanged});
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Container(
        width: 46,
        height: 190,
        decoration: BoxDecoration(
            color: Colors.white, borderRadius: BorderRadius.circular(24)),
        child: Column(children: [
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 6,
                  thumbShape: SliderComponentShape.noThumb,
                  overlayShape: SliderComponentShape.noOverlay,
                  activeTrackColor: Colors.black87,
                  inactiveTrackColor: Colors.black12,
                ),
                child: Slider(value: value, onChanged: onChanged),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Icon(
                value == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                color: Colors.black87),
          ),
        ]),
      );
}

class _AiChip extends StatelessWidget {
  const _AiChip();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: Colors.black45, borderRadius: BorderRadius.circular(12)),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.auto_awesome, size: 14, color: Colors.white),
          SizedBox(width: 6),
          Text('AI info', style: TextStyle(color: Colors.white, fontSize: 12)),
        ]),
      );
}
