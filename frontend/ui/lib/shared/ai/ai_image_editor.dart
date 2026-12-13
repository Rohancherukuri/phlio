// Edit with AI: prompt-based photo editing with Step1X-Edit (StepFun).
//
// Opened by long-pressing a photo in a DM or a Room. Describe a change, and
// Phlio's backend (`POST /ai/image-edit`) returns the edited photo. Each
// result is shown for review: Back drops it, Keep saves it as a new version.
// Every kept version stays in the strip at the bottom, so you can go back to
// any of them (or the original). When you're happy: Send it to the chat,
// Save it to Photos, or Share / export it.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/config/app_config.dart';
import '../../core/di/service_locator.dart';
import '../../core/network/api_client.dart';

/// Opens the editor on the photo at [sourcePath]. [onSend] gets the path of
/// the edited JPEG/PNG; when null, the editor offers Save and Share only.
Future<void> openAiImageEditor(
  BuildContext context, {
  required String sourcePath,
  Future<void> Function(String path)? onSend,
  String sendLabel = 'Send',
}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => AiImageEditorScreen(sourcePath: sourcePath, onSend: onSend, sendLabel: sendLabel),
    ));

/// Downloads a chat photo ([url] as stored on the message) to a temp file
/// for the editor. Uses the signed-in API client, so private media works.
Future<String> downloadImageForEditing(String url) async {
  final dir = await Directory.systemTemp.createTemp('phlio_ai_src_');
  final path = '${dir.path}/source';
  await getIt<ApiClient>().dio.download(AppConfig.mediaUrl(url), path);
  return path;
}

/// Ideas shown as chips under the prompt.
const _ideas = [
  'Make it golden hour',
  'Remove the people in the background',
  'Turn it into a watercolor painting',
  'Make the sky dramatic and cloudy',
  'Give it a vintage film look',
  'Change the background to a beach',
  'Add soft falling snow',
  'Make it look like a studio portrait',
];

class AiImageEditorScreen extends StatefulWidget {
  const AiImageEditorScreen({required this.sourcePath, this.onSend, this.sendLabel = 'Send', super.key});
  final String sourcePath;
  final Future<void> Function(String path)? onSend;
  final String sendLabel;
  @override
  State<AiImageEditorScreen> createState() => _AiImageEditorScreenState();
}

class _Version {
  _Version(this.bytes, this.label);
  final Uint8List bytes;
  final String label; // "Original" or the prompt that made it
}

class _AiImageEditorScreenState extends State<AiImageEditorScreen> {
  final _prompt = TextEditingController();
  final _versions = <_Version>[];
  int _index = 0; // the version on screen
  Uint8List? _pending; // a fresh result waiting for Keep / Back
  String? _pendingPrompt;
  bool _working = false, _sending = false, _comparing = false;
  bool? _enabled; // from /ai/image-edit/status
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.sourcePath).readAsBytes();
      if (!mounted) return;
      setState(() => _versions.add(_Version(bytes, 'Original')));
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open this photo.');
    }
    try {
      final res = await getIt<ApiClient>().dio.get<dynamic>('/ai/image-edit/status');
      if (mounted) setState(() => _enabled = res.data is Map && (res.data as Map)['enabled'] == true);
    } catch (_) {
      if (mounted) setState(() => _enabled = false);
    }
  }

  Uint8List? get _shown => _comparing && _versions.isNotEmpty
      ? _versions.first.bytes
      : _pending ?? (_versions.isEmpty ? null : _versions[_index].bytes);

  bool get _edited => _versions.length > 1;

  Future<void> _generate([String? text]) async {
    final prompt = (text ?? _prompt.text).trim();
    if (prompt.length < 2 || _working || _versions.isEmpty) return;
    FocusScope.of(context).unfocus();
    HapticFeedback.selectionClick();
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final source = _pending ?? _versions[_index].bytes;
      final res = await getIt<ApiClient>().dio.post<List<int>>(
            '/ai/image-edit',
            data: FormData.fromMap({
              'image': MultipartFile.fromBytes(source, filename: 'photo.jpg'),
              'prompt': prompt,
            }),
            options: Options(
              responseType: ResponseType.bytes,
              sendTimeout: const Duration(seconds: 60),
              receiveTimeout: const Duration(minutes: 10),
            ),
          );
      final bytes = Uint8List.fromList(res.data ?? const []);
      if (bytes.length < 100) throw StateError('empty');
      if (!mounted) return;
      // Editing an unreviewed result keeps the chain: the earlier one is kept first.
      if (_pending != null) _keep();
      setState(() {
        _pending = bytes;
        _pendingPrompt = prompt;
      });
      HapticFeedback.mediumImpact();
    } on DioException catch (e) {
      if (mounted) setState(() => _error = _detail(e) ?? 'AI editing failed. Try again in a moment.');
    } catch (_) {
      if (mounted) setState(() => _error = 'AI editing failed. Try again in a moment.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String? _detail(DioException e) {
    final data = e.response?.data;
    try {
      final map = data is List<int> ? jsonDecode(utf8.decode(data)) : data;
      if (map is Map && map['detail'] is String) return map['detail'] as String;
    } catch (_) {}
    if (e.type == DioExceptionType.receiveTimeout) return 'The edit took too long. Try again.';
    return null;
  }

  /// Keep: the pending result becomes the newest version.
  void _keep() {
    final p = _pending;
    if (p == null) return;
    setState(() {
      // Keeping from an older version drops the versions after it (like undo history).
      _versions.removeRange(_index + 1, _versions.length);
      _versions.add(_Version(p, _pendingPrompt ?? 'Edit'));
      _index = _versions.length - 1;
      _pending = null;
      _pendingPrompt = null;
      _prompt.clear();
    });
  }

  /// Back: drop the pending result, or step back one version.
  void _back() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_pending != null) {
        _pending = null;
        _pendingPrompt = null;
      } else if (_index > 0) {
        _index--;
      }
    });
  }

  Future<bool> _confirmLeave() async {
    if (!_edited && _pending == null) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Discard AI edits?'),
        content: const Text("Your edited versions haven't been sent or saved."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep editing')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Discard')),
        ],
      ),
    );
    return leave == true;
  }

  Future<String> _writeCurrent() async {
    final bytes = _versions[_index].bytes;
    final png = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50;
    final dir = await Directory.systemTemp.createTemp('phlio_ai_edit_');
    final file = File('${dir.path}/phlio_ai_edit_${DateTime.now().millisecondsSinceEpoch}.${png ? 'png' : 'jpg'}');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<void> _send() async {
    final send = widget.onSend;
    if (send == null || _sending) return;
    if (_pending != null) _keep();
    setState(() => _sending = true);
    try {
      await send(await _writeCurrent());
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) _toast('Could not send the photo. Try again.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _saveToPhotos() async {
    if (_pending != null) _keep();
    try {
      if (!await Gal.hasAccess(toAlbum: true) && !await Gal.requestAccess(toAlbum: true)) {
        _toast('Allow Photos access to save.');
        return;
      }
      await Gal.putImage(await _writeCurrent(), album: 'Phlio');
      _toast('Saved to Photos');
    } on GalException catch (e) {
      _toast(e.type.message);
    } catch (_) {
      _toast('Could not save the photo.');
    }
  }

  Future<void> _share() async {
    if (_pending != null) _keep();
    try {
      await SharePlus.instance.share(ShareParams(files: [XFile(await _writeCurrent())]));
    } catch (_) {
      _toast('Could not share the photo.');
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          leading: IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close_rounded),
            onPressed: () async {
              if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
            },
          ),
          title: const Text('Edit with AI', style: TextStyle(fontWeight: FontWeight.w800)),
          actions: [
            IconButton(
              tooltip: 'Back',
              icon: const Icon(Icons.undo_rounded),
              onPressed: _working || (_pending == null && _index == 0) ? null : _back,
            ),
            IconButton(
              tooltip: 'Forward',
              icon: const Icon(Icons.redo_rounded),
              onPressed: _working || _pending != null || _index >= _versions.length - 1
                  ? null
                  : () => setState(() => _index++),
            ),
            PopupMenuButton<String>(
              tooltip: 'Export',
              icon: const Icon(Icons.ios_share_rounded),
              enabled: _versions.isNotEmpty && !_working,
              onSelected: (v) => v == 'save' ? _saveToPhotos() : _share(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'save', child: ListTile(leading: Icon(Icons.download_rounded), title: Text('Save to Photos'))),
                PopupMenuItem(value: 'share', child: ListTile(leading: Icon(Icons.share_outlined), title: Text('Share / export'))),
              ],
            ),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              if (shown != null)
                GestureDetector(
                  // Hold to compare with the original.
                  onLongPressStart: _edited || _pending != null ? (_) => setState(() => _comparing = true) : null,
                  onLongPressEnd: (_) => setState(() => _comparing = false),
                  child: InteractiveViewer(
                    maxScale: 5,
                    child: Center(child: Image.memory(shown, fit: BoxFit.contain, gaplessPlayback: true)),
                  ),
                )
              else if (_error == null)
                const Center(child: CircularProgressIndicator()),
              if (_comparing) const Positioned(top: 12, left: 12, child: _Tag('Original')),
              if (!_comparing && _pending != null) const Positioned(top: 12, left: 12, child: _Tag('New edit · hold to compare')),
              if (_working)
                const ColoredBox(
                  color: Color(0x99000000),
                  child: Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(width: 34, height: 34, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white)),
                      SizedBox(height: 14),
                      Text('Editing with Step1X-Edit…', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                      SizedBox(height: 4),
                      Text('This can take up to a minute.', style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                    ]),
                  ),
                ),
            ]),
          ),
          if (_pending != null) _reviewBar() else if (_versions.length > 1) _versionStrip(),
          _composer(),
        ]),
      ),
    );
  }

  Widget _reviewBar() => Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white38),
                minimumSize: const Size.fromHeight(46),
              ),
              onPressed: _working ? null : _back,
              icon: const Icon(Icons.undo_rounded),
              label: const Text('Back'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black,
                minimumSize: const Size.fromHeight(46),
              ),
              onPressed: _working ? null : _keep,
              icon: const Icon(Icons.check_rounded),
              label: const Text('Keep this edit'),
            ),
          ),
        ]),
      );

  Widget _versionStrip() => SizedBox(
        height: 78,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
          itemCount: _versions.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) => Tooltip(
            message: _versions[i].label,
            child: GestureDetector(
              onTap: _working ? null : () => setState(() => _index = i),
              child: Container(
                width: 58,
                decoration: BoxDecoration(
                  border: Border.all(color: i == _index ? Colors.white : Colors.white24, width: i == _index ? 2 : 1),
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(fit: StackFit.expand, children: [
                  Image.memory(_versions[i].bytes, fit: BoxFit.cover, cacheWidth: 160, gaplessPlayback: true),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ColoredBox(
                      color: const Color(0xB3000000),
                      child: Text(i == 0 ? 'Original' : 'Edit $i',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );

  Widget _composer() {
    final off = _enabled == false;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFF5636B), fontSize: 13)),
            ),
          if (off)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                "AI editing isn't set up on this Phlio server yet. You can still save or share the photo.",
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
          if (!off && _pending == null && !_working)
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _ideas.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) => ActionChip(
                  label: Text(_ideas[i], style: const TextStyle(fontSize: 12.5)),
                  onPressed: () {
                    _prompt.text = _ideas[i];
                    _generate(_ideas[i]);
                  },
                ),
              ),
            ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _prompt,
                enabled: !off && !_working,
                minLines: 1,
                maxLines: 3,
                maxLength: 500,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _generate(),
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: _pending != null ? 'Refine this edit…' : 'Describe the change…',
                  hintStyle: const TextStyle(color: Colors.white54),
                  filled: true,
                  fillColor: const Color(0xFF181818),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'Edit with AI',
              style: IconButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
              onPressed: off || _working ? null : () => _generate(),
              icon: const Icon(Icons.auto_fix_high_rounded),
            ),
          ]),
          if (widget.onSend != null) ...[
            const SizedBox(height: 10),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFFFB58F),
                foregroundColor: Colors.black,
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: _versions.isEmpty || _working || _sending ? null : _send,
              icon: _sending
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                  : const Icon(Icons.send_rounded),
              label: Text(_pending != null ? 'Keep & ${widget.sendLabel.toLowerCase()}' : widget.sendLabel),
            ),
          ],
        ]),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: const BoxDecoration(color: Colors.black),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      );
}
