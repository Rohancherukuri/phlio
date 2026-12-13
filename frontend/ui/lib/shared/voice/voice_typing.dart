// Voice typing everywhere (inspired by OpenWhispr, MIT): whenever the
// keyboard is up, a small mic button floats above it. Tap it, speak, tap
// again, and your words are typed into the field you were in, at the cursor.
//
// On phones the clip is transcribed on the device by Whisper (sherpa-onnx,
// int8, see on_device_whisper.dart), downloaded in the background after
// onboarding. Until it's ready (and on desktop) it goes to Phlio's backend
// (`POST /voice/transcribe`: Whisper running on the server, or an
// OpenAI-compatible API if one is configured). The button is placed once, in
// the app's root builder, so every TextField in the app gets it.
//
// Not shown for password fields, read-only fields, or when signed out.
// It's a floating button: drag it anywhere on screen (it stays above the
// keyboard). Long-press for the language and to hide it for this session.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:record/record.dart';

import '../../core/di/service_locator.dart';
import '../../core/network/api_client.dart';
import '../../features/authentication/presentation/controllers/auth_controller.dart';
import '../../features/onboarding/presentation/tutorial_screen.dart' show PhlioTour;
import 'on_device_whisper.dart';

/// Languages offered for voice typing (null = detect automatically).
const voiceTypingLanguages = <(String?, String)>[
  (null, 'Auto-detect'),
  ('en', 'English'),
  ('hi', 'Hindi'),
  ('te', 'Telugu'),
  ('ta', 'Tamil'),
  ('kn', 'Kannada'),
  ('ml', 'Malayalam'),
  ('mr', 'Marathi'),
  ('bn', 'Bengali'),
  ('es', 'Spanish'),
  ('fr', 'French'),
  ('de', 'German'),
  ('ja', 'Japanese'),
];

/// Voice typing state shared by the button.
class VoiceTypingSettings {
  VoiceTypingSettings({this.language, this.hidden = false});
  String? language;
  bool hidden;
  Offset? position; // top-left on screen once dragged; null = above the keyboard, right side
}

final voiceTypingSettingsProvider = Provider<VoiceTypingSettings>((ref) => VoiceTypingSettings());

enum _Phase { idle, recording, working }

/// The floating mic button. Put it once in the app's root Stack.
class VoiceTypingButton extends ConsumerStatefulWidget {
  const VoiceTypingButton({super.key});
  @override
  ConsumerState<VoiceTypingButton> createState() => _VoiceTypingButtonState();
}

class _VoiceTypingButtonState extends ConsumerState<VoiceTypingButton> {
  final _recorder = AudioRecorder();
  _Phase _phase = _Phase.idle;
  EditableTextState? _target;
  Timer? _ticker;
  StreamSubscription<Amplitude>? _levels;
  final _clock = Stopwatch();
  double _level = 0; // 0..1 loudness for the meter
  String? _path;
  bool _warmed = false; // asked the server to load the speech model
  bool _local = false; // this clip is transcribed on the phone
  String? _preparedFor; // account the model download was started for

  static const _maxSeconds = 120;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocus);
    OnDeviceWhisper.instance.addListener(_onFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocus);
    OnDeviceWhisper.instance.removeListener(_onFocus);
    _ticker?.cancel();
    _levels?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (mounted) setState(() {});
  }

  /// The text field that has focus, if it can take dictation.
  EditableTextState? _focusedField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return null;
    final state = ctx.findAncestorStateOfType<EditableTextState>();
    if (state == null || !state.mounted) return null;
    final w = state.widget;
    if (w.readOnly || w.obscureText) return null;
    return state;
  }

  Future<void> _start() async {
    final field = _focusedField();
    if (field == null) return;
    HapticFeedback.mediumImpact();
    try {
      if (!await _recorder.hasPermission()) {
        _say('Allow microphone access to use voice typing.');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('phlio_voice_');
      // On-device Whisper reads 16 kHz WAV; the server takes compact AAC.
      _local = OnDeviceWhisper.instance.ready;
      _path = '${dir.path}/dictation.${_local ? 'wav' : 'm4a'}';
      await _recorder.start(
        _local
            ? const RecordConfig(
                encoder: AudioEncoder.wav,
                sampleRate: 16000,
                numChannels: 1,
                noiseSuppress: true,
                echoCancel: true,
              )
            : const RecordConfig(
                encoder: AudioEncoder.aacLc,
                sampleRate: 16000,
                numChannels: 1,
                bitRate: 64000,
                noiseSuppress: true,
                echoCancel: true,
              ),
        path: _path!,
      );
    } catch (_) {
      _say('Could not start the microphone.');
      return;
    }
    _target = field;
    _clock
      ..reset()
      ..start();
    _levels = _recorder.onAmplitudeChanged(const Duration(milliseconds: 90)).listen((a) {
      // dBFS: about -60 (quiet) .. 0 (loud).
      final v = ((a.current + 60) / 60).clamp(0.0, 1.0);
      if (mounted) setState(() => _level = _level * .5 + v * .5);
    });
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      if (_clock.elapsed.inSeconds >= _maxSeconds) {
        _finish();
      } else {
        setState(() {});
      }
    });
    setState(() => _phase = _Phase.recording);
  }

  Future<void> _cancel() async {
    _stopMeters();
    try {
      await _recorder.cancel();
    } catch (_) {}
    if (mounted) setState(() => _phase = _Phase.idle);
  }

  void _stopMeters() {
    _ticker?.cancel();
    _ticker = null;
    _levels?.cancel();
    _levels = null;
    _clock.stop();
    _level = 0;
  }

  Future<void> _finish() async {
    if (_phase != _Phase.recording) return;
    HapticFeedback.lightImpact();
    _stopMeters();
    setState(() => _phase = _Phase.working);
    String? path;
    try {
      path = await _recorder.stop() ?? _path;
    } catch (_) {
      path = _path;
    }
    try {
      if (path == null || _clock.elapsedMilliseconds < 400) return;
      final language = ref.read(voiceTypingSettingsProvider).language;
      if (_local) {
        // On the phone: no network, nothing leaves the device.
        try {
          final text = _tidy(await OnDeviceWhisper.instance.transcribe(path, language: language));
          if (text.isEmpty) {
            _say("Didn't catch that. Try again a little closer to the mic.");
          } else {
            _insert(text);
          }
          return;
        } catch (e) {
          debugPrint('On-device Whisper failed: $e; using the server');
        }
      }
      final res = await getIt<ApiClient>().dio.post<dynamic>(
            '/voice/transcribe',
            data: FormData.fromMap({
              'audio': await MultipartFile.fromFile(path, filename: _local ? 'dictation.wav' : 'dictation.m4a'),
              if (language != null) 'language': language,
            }),
            options: Options(receiveTimeout: const Duration(seconds: 120), sendTimeout: const Duration(seconds: 60)),
          );
      final text = res.data is Map ? '${(res.data as Map)['text'] ?? ''}'.trim() : '';
      if (text.isEmpty) {
        _say("Didn't catch that. Try again a little closer to the mic.");
      } else {
        _insert(text);
      }
    } on DioException catch (e) {
      debugPrint('Voice typing failed: ${e.type} ${e.response?.statusCode} ${e.response?.data}');
      final code = e.response?.statusCode;
      final detail = e.response?.data is Map ? '${(e.response!.data as Map)['detail'] ?? ''}' : '';
      if (code == 404) {
        // An older backend without /voice/transcribe answers FastAPI's "Not Found".
        _sayFail('Voice typing needs the updated Phlio server. Restart the backend and try again.');
      } else if (detail.isNotEmpty) {
        _sayFail(detail);
      } else if (e.type == DioExceptionType.receiveTimeout || e.type == DioExceptionType.sendTimeout) {
        _sayFail('The server is still loading its speech model. Try again in a minute.');
      } else if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
        _sayFail("Can't reach the Phlio server.");
      } else {
        _sayFail('Voice typing failed${code == null ? '' : ' (server error $code)'}. Check the backend log.');
      }
    } catch (e) {
      debugPrint('Voice typing failed: $e');
      _say('Voice typing failed (${e.runtimeType}).');
    } finally {
      if (path != null) {
        try {
          await File(path).parent.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) setState(() => _phase = _Phase.idle);
    }
  }

  /// Types [text] into the field at its cursor (replacing a selection), with
  /// a space before it when needed. Goes through the field's formatters and
  /// onChanged, like typing.
  void _insert(String text) {
    final field = _target != null && _target!.mounted ? _target : _focusedField();
    if (field == null) {
      Clipboard.setData(ClipboardData(text: text));
      _say('The field closed, so the text was copied instead.');
      return;
    }
    final value = field.currentTextEditingValue;
    final sel = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final before = value.text.substring(0, sel.start);
    final needsSpace = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
    final insert = (needsSpace ? ' ' : '') + text;
    final next = value.text.replaceRange(sel.start, sel.end, insert);
    field.userUpdateTextEditingValue(
      TextEditingValue(text: next, selection: TextSelection.collapsed(offset: sel.start + insert.length)),
      SelectionChangedCause.keyboard,
    );
  }

  /// Whisper prints these on silence.
  String _tidy(String text) {
    final t = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    const noise = {'', 'you', 'thank you', 'thanks for watching', 'bye'};
    return noise.contains(t.toLowerCase().replaceAll(RegExp(r'[ .!]+$'), '')) ? '' : t;
  }

  void _sayFail(String message) {
    final p = OnDeviceWhisper.instance.progress;
    _say(p == null
        ? message
        : '$message The on-device model is downloading (${(p * 100).round()}%); then voice typing works offline.');
  }

  String _modelStatus(WhisperModelSize m) {
    final w = OnDeviceWhisper.instance;
    if (w.size != m) return 'Tap to switch';
    if (w.ready) return 'Ready · works offline';
    if (w.progress != null) return 'Downloading ${(w.progress! * 100).round()}%';
    return w.error ?? 'Downloads in the background';
  }

  void _say(String message) {
    if (!mounted) return;
    final target = _target;
    final messenger = ScaffoldMessenger.maybeOf(target != null && target.mounted ? target.context : context);
    messenger?.showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
  }

  Future<void> _options() async {
    final s = ref.read(voiceTypingSettingsProvider);
    // The sheet needs a Navigator, which sits below this button: use the field's.
    final field = _focusedField();
    if (field == null) return;
    final ctx = field.context;
    HapticFeedback.selectionClick();
    final choice = await showModalBottomSheet<String>(
      context: ctx,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Voice typing', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ),
          for (final (code, name) in voiceTypingLanguages)
            ListTile(
              dense: true,
              title: Text(name),
              trailing: s.language == code ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(sheet, 'lang:${code ?? ''}'),
            ),
          const Divider(),
          if (OnDeviceWhisper.supported)
            for (final m in WhisperModelSize.values)
              ListTile(
                dense: true,
                leading: const Icon(Icons.offline_bolt_outlined),
                title: Text('On-device ${m.label} · Whisper ${m.name} (~${m.megabytes} MB)'),
                subtitle: Text(_modelStatus(m)),
                trailing: OnDeviceWhisper.instance.size == m ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.pop(sheet, 'model:${m.name}'),
              ),
          if (OnDeviceWhisper.supported) const Divider(),
          ListTile(
            leading: const Icon(Icons.mic_off_outlined),
            title: const Text('Hide voice typing'),
            subtitle: const Text('Until you restart Phlio'),
            onTap: () => Navigator.pop(sheet, 'hide'),
          ),
        ]),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice.startsWith('model:')) {
      OnDeviceWhisper.instance.choose(WhisperModelSize.values.byName(choice.substring(6)));
      return;
    }
    setState(() {
      if (choice == 'hide') {
        s.hidden = true;
      } else if (choice.startsWith('lang:')) {
        final code = choice.substring(5);
        s.language = code.isEmpty ? null : code;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final userId = ref.watch(authControllerProvider.select((v) => v.valueOrNull?.id));
    final signedIn = userId != null;
    if (userId != null && _preparedFor != userId) {
      // After onboarding, fetch the on-device model in the background.
      _preparedFor = userId;
      PhlioTour.seen(userId).then((seen) {
        if (seen) OnDeviceWhisper.instance.prepare();
      });
    }
    final s = ref.watch(voiceTypingSettingsProvider);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final screen = MediaQuery.sizeOf(context);
    final top = MediaQuery.paddingOf(context).top + 8;
    final busy = _phase != _Phase.idle;
    final show = busy || (signedIn && !s.hidden && keyboard > 40 && _focusedField() != null);
    if (show && !_warmed) {
      // Lets the server load (or download) Whisper before the first dictation.
      _warmed = true;
      getIt<ApiClient>().dio.get<dynamic>('/voice/status').then((_) {}, onError: (_) {});
    }
    // Floating: anywhere on screen, kept clear of the keyboard and the edges.
    final recording = _phase == _Phase.recording;
    final w = recording ? 210.0 : 50.0, h = recording ? 48.0 : 50.0;
    final maxX = math.max(8.0, screen.width - w - 8);
    final maxY = math.max(top, screen.height - keyboard - h - 8);
    final base = s.position ?? Offset(screen.width - 50 - 12, screen.height - keyboard - 50 - 76);
    final x = base.dx.clamp(8.0, maxX), y = base.dy.clamp(top, maxY);

    return Positioned(
      left: x,
      top: y,
      child: IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: show ? 1 : 0,
          // Taps here count as "inside" the text field, so the keyboard stays.
          child: TextFieldTapRegion(
            child: GestureDetector(
              onPanStart: (_) => HapticFeedback.selectionClick(),
              onPanUpdate: (d) => setState(() =>
                  s.position = Offset((x + d.delta.dx).clamp(8.0, maxX), (y + d.delta.dy).clamp(top, maxY))),
              onLongPress: busy ? null : _options,
              child: recording ? _recordingPill() : _micButton(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _micButton() {
    final working = _phase == _Phase.working;
    return Semantics(
      button: true,
      label: working ? 'Transcribing' : 'Voice typing',
      child: Tooltip(
        message: working ? 'Typing what you said…' : 'Voice typing (hold for options)',
        child: GestureDetector(
          onTap: working ? null : _start,
          child: Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: const Color(0xFFB4A9B6),
              borderRadius: BorderRadius.circular(15),
              boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 10, offset: Offset(0, 3))],
            ),
            alignment: Alignment.center,
            child: working
                ? const SizedBox(
                    width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Color(0xFF15151F)))
                : Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
                    const SizedBox(width: 26, height: 24, child: CustomPaint(painter: _WaveGlyph(Color(0xFF15151F)))),
                    // The on-device model downloading in the background.
                    if (OnDeviceWhisper.instance.progress != null)
                      Positioned(
                        left: -4,
                        right: -4,
                        bottom: -10,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: OnDeviceWhisper.instance.progress,
                            minHeight: 2.5,
                            color: const Color(0xFF15151F),
                            backgroundColor: const Color(0x3315151F),
                          ),
                        ),
                      ),
                  ]),
          ),
        ),
      ),
    );
  }

  Widget _recordingPill() {
    final secs = _clock.elapsed.inSeconds;
    final time = '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
    return Material(
      color: const Color(0xFF111925),
      shape: const StadiumBorder(side: BorderSide(color: Color(0xFF303A4A))),
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: 'Cancel',
            visualDensity: VisualDensity.compact,
            onPressed: _cancel,
            icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
          ),
          _Meter(level: _level),
          const SizedBox(width: 8),
          Text(time,
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: 'Stop and type',
            child: GestureDetector(
              onTap: _finish,
              child: Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(color: Color(0xFFF5636B), shape: BoxShape.circle),
                alignment: Alignment.center,
                child: const Icon(Icons.stop_rounded, color: Colors.white, size: 22),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The voice typing glyph: five rounded sound bars in a box outline.
class _WaveGlyph extends CustomPainter {
  const _WaveGlyph(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * .1;
    final p = Paint()
      ..color = color
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    const heights = [1.0, .5, .78, .42, 1.0];
    final step = (size.width - stroke) / (heights.length - 1);
    final mid = size.height / 2;
    for (var i = 0; i < heights.length; i++) {
      final x = stroke / 2 + i * step;
      final h = (size.height - stroke) * heights[i] / 2;
      canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), p);
    }
  }

  @override
  bool shouldRepaint(_WaveGlyph old) => old.color != color;
}

/// Five bars that follow the microphone level.
class _Meter extends StatelessWidget {
  const _Meter({required this.level});
  final double level;
  @override
  Widget build(BuildContext context) {
    const shape = [.45, .8, 1.0, .7, .5];
    return SizedBox(
      height: 24,
      child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
        for (final f in shape)
          AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            width: 3,
            height: 4 + 20 * (level * f).clamp(0.0, 1.0),
            decoration: BoxDecoration(color: const Color(0xFFFFB58F), borderRadius: BorderRadius.circular(2)),
          ),
      ]),
    );
  }
}
