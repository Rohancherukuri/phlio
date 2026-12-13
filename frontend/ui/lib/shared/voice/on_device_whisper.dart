// On-device Whisper for voice typing: speech to text runs on the phone,
// offline, with no server round trip.
//
// Engine: sherpa-onnx (k2-fsa, Apache-2.0), the same runtime OpenWhispr uses
// for local models, with OpenAI Whisper exported to ONNX and quantized to
// int8 for phones (smaller and faster on mobile CPUs). Models come from the
// sherpa-onnx model repos on Hugging Face:
//   tiny: about 105 MB, fastest (default)
//   base: about 160 MB, more accurate
//
// The download starts in the background once the person has finished
// onboarding (see PhlioTour), resumes where it stopped, and keeps the files
// in the app's support folder. Decoding runs on a long-lived background
// isolate so the UI never stutters; the recognizer stays loaded between uses.
// Until the model is ready, voice typing uses the Phlio server instead.

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// The Whisper sizes offered on phones (int8).
enum WhisperModelSize {
  tiny('Fast', 105),
  base('Accurate', 160);

  const WhisperModelSize(this.label, this.megabytes);
  final String label;
  final int megabytes;
}

class OnDeviceWhisper extends ChangeNotifier {
  OnDeviceWhisper._();
  static final instance = OnDeviceWhisper._();

  static const _repo = 'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-';

  WhisperModelSize size = WhisperModelSize.tiny;

  /// 0..1 while downloading, else null.
  double? progress;

  /// The model files are on the phone.
  bool ready = false;

  /// Why the last download failed (it retries on the next prepare()).
  String? error;

  Future<void>? _job;
  _Worker? _worker;

  /// Phones have Whisper; desktop and web use the server.
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  List<String> _files(WhisperModelSize s) =>
      ['${s.name}-encoder.int8.onnx', '${s.name}-decoder.int8.onnx', '${s.name}-tokens.txt'];

  Future<Directory> _root() async => Directory('${(await getApplicationSupportDirectory()).path}/whisper');

  Future<WhisperModelSize> _savedSize() async {
    try {
      final f = File('${(await _root()).path}/model.txt');
      if (await f.exists()) {
        final name = (await f.readAsString()).trim();
        return WhisperModelSize.values.firstWhere((s) => s.name == name, orElse: () => WhisperModelSize.tiny);
      }
    } catch (_) {}
    return WhisperModelSize.tiny;
  }

  /// Downloads the model in the background (or resumes it). Safe to call
  /// any number of times; finishes at once when the model is already here.
  Future<void> prepare() {
    if (!supported) return Future.value();
    return _job ??= _download().whenComplete(() => _job = null);
  }

  /// Switches between Fast (tiny) and Accurate (base); downloads if needed.
  Future<void> choose(WhisperModelSize next) async {
    if (next == size && ready) return;
    final root = await _root();
    await root.create(recursive: true);
    await File('${root.path}/model.txt').writeAsString(next.name);
    size = next;
    ready = false;
    notifyListeners();
    await _job; // let a running download finish first
    await prepare();
  }

  Future<void> _download() async {
    size = await _savedSize();
    final dir = Directory('${(await _root()).path}/${size.name}');
    await dir.create(recursive: true);
    final names = _files(size);
    bool have(String n) {
      final f = File('${dir.path}/$n');
      return f.existsSync() && f.lengthSync() > 0;
    }

    if (names.every(have)) {
      ready = true;
      error = null;
      notifyListeners();
      return;
    }
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 2)));
    error = null;
    progress = 0;
    notifyListeners();
    var shown = -1;
    try {
      for (var i = 0; i < names.length; i++) {
        if (have(names[i])) continue;
        final target = '${dir.path}/${names[i]}';
        final part = '$target.part';
        await dio.download('$_repo${size.name}/resolve/main/${names[i]}', part,
            onReceiveProgress: (got, total) {
          if (total <= 0) return;
          final p = (i + got / total) / names.length;
          final pct = (p * 100).floor();
          if (pct != shown) {
            shown = pct;
            progress = p;
            notifyListeners();
          }
        });
        await File(part).rename(target);
      }
      ready = true;
    } catch (_) {
      error = 'Could not download the speech model. It will try again later.';
    } finally {
      progress = null;
      notifyListeners();
    }
  }

  /// Text spoken in a 16 kHz mono WAV file. [language] is a Whisper code
  /// ("en", "hi", "te"…) or null to detect it.
  Future<String> transcribe(String wavPath, {String? language}) async {
    if (!ready) throw StateError('The speech model is not ready');
    final dir = '${(await _root()).path}/${size.name}';
    final names = _files(size);
    _worker ??= await _Worker.spawn();
    final text = await _worker!.run([
      '$dir/${names[0]}',
      '$dir/${names[1]}',
      '$dir/${names[2]}',
      wavPath,
      language ?? '',
      Platform.numberOfProcessors >= 8 ? 4 : 2,
    ]);
    return text.trim();
  }
}

/// A background isolate that keeps the recognizer loaded between uses.
class _Worker {
  _Worker._(this._send);
  final SendPort _send;
  final _pending = <int, Completer<String>>{};
  int _next = 0;

  static Future<_Worker> spawn() async {
    final port = ReceivePort();
    final handshake = Completer<SendPort>();
    late final _Worker worker;
    port.listen((message) {
      if (message is SendPort) {
        handshake.complete(message);
        return;
      }
      final m = message as List;
      final done = worker._pending.remove(m[0] as int);
      if (m[1] == true) {
        done?.complete(m[2] as String);
      } else {
        done?.completeError(StateError(m[2] as String));
      }
    });
    await Isolate.spawn(_whisperIsolate, port.sendPort, debugName: 'whisper');
    worker = _Worker._(await handshake.future);
    return worker;
  }

  Future<String> run(List<Object> args) {
    final id = _next++;
    final done = Completer<String>();
    _pending[id] = done;
    _send.send([id, ...args]);
    return done.future;
  }
}

@pragma('vm:entry-point')
void _whisperIsolate(SendPort out) {
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  sherpa.OfflineRecognizer? recognizer;
  var loaded = '';
  var bound = false;
  inbox.listen((message) {
    final m = message as List;
    final id = m[0] as int;
    try {
      if (!bound) {
        sherpa.initBindings();
        bound = true;
      }
      final encoder = m[1] as String, decoder = m[2] as String, tokens = m[3] as String;
      final wav = m[4] as String, language = m[5] as String, threads = m[6] as int;
      final key = '$encoder|$language';
      if (recognizer == null || key != loaded) {
        recognizer?.free();
        recognizer = sherpa.OfflineRecognizer(sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            whisper: sherpa.OfflineWhisperModelConfig(
              encoder: encoder,
              decoder: decoder,
              language: language,
              task: 'transcribe',
            ),
            tokens: tokens,
            numThreads: threads,
            debug: false,
          ),
        ));
        loaded = key;
      }
      final rec = recognizer!;
      final wave = sherpa.readWave(wav);
      // Whisper reads 30-second windows; longer dictation goes in chunks.
      final chunk = wave.sampleRate * 28;
      final parts = <String>[];
      for (var start = 0; start < wave.samples.length; start += chunk) {
        final end = start + chunk < wave.samples.length ? start + chunk : wave.samples.length;
        if (end - start < wave.sampleRate ~/ 4) break; // under 0.25 s
        final stream = rec.createStream();
        stream.acceptWaveform(samples: wave.samples.sublist(start, end), sampleRate: wave.sampleRate);
        rec.decode(stream);
        final text = rec.getResult(stream).text.trim();
        stream.free();
        if (text.isNotEmpty) parts.add(text);
      }
      out.send([id, true, parts.join(' ')]);
    } catch (e) {
      out.send([id, false, '$e']);
    }
  });
}
