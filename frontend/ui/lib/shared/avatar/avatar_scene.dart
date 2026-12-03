// Phlio avatar on the GPU, built from the modular kit (avatar_kit.dart):
// each choice is a small GLB part, loaded once and kept, so changing hair or
// a top swaps one node instead of rebuilding the character.
//
//   * Parts are added under one figure node. Nodes named "rig:…" are the
//     joints: legs, torso (breathing), arms (posed at the shoulders), head
//     (turns and nods at the neck) and eyes (blink).
//   * Every part's materials are named after colour slots; they are swapped
//     for this stage's shared materials, so a colour change is one value on
//     one material — no rebuild, no reload.
//   * Studio light: soft image-based light plus one shadow-casting key,
//     ground-truth AO, a flat plinth. Adaptive quality holds the frame rate:
//     the engine lowers render scale before frames drop below the target.
//
// HD avatars (avatar_hd.dart) are skinned instead: each base has a rig.glb
// with the skeleton and its animations. Every part's skin is bound to the
// rig's joints by name, and the rig plays a looping idle; an emote fades in
// over it, plays once and fades back to idle.
//
// Without Flutter GPU the builder still works from the option thumbnails;
// the stage says the 3D preview needs a newer device.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:vector_math/vector_math.dart' as vm;

import 'avatar_figure.dart';
import 'avatar_hd.dart';
import 'avatar_kit.dart';

/// What the avatar is doing.
enum AvatarPose {
  idle('Idle', Icons.accessibility_new_rounded),
  wave('Wave', Icons.waving_hand_rounded),
  cheer('Cheer', Icons.celebration_rounded),
  shrug('Shrug', Icons.sentiment_neutral_rounded);

  const AvatarPose(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Whether this device can draw the GPU avatar (Flutter GPU enabled and the
/// engine's shaders loaded). Checked once per app run.
class AvatarGpu {
  static Future<bool>? _ready;
  static bool? available;

  static Future<bool> ready() => _ready ??= () async {
        try {
          await fs.Scene.preload().timeout(const Duration(seconds: 10));
          return available = true;
        } catch (error) {
          debugPrint('Avatar: GPU renderer unavailable ($error)');
          return available = false;
        }
      }();
}

// ------------------------------------------------------------------ materials

double _lin(double c) => c <= .04045 ? c / 12.92 : math.pow((c + .055) / 1.055, 2.4).toDouble();
vm.Vector3 _rgb(Color c) => vm.Vector3(_lin(c.r), _lin(c.g), _lin(c.b));
vm.Vector4 _rgba(Color c, [double? a]) => vm.Vector4(_lin(c.r), _lin(c.g), _lin(c.b), a ?? c.a);

Color _hex(Object? v, Color fallback) {
  if (v is String && RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v)) {
    return Color(0xFF000000 | int.parse(v.substring(1), radix: 16));
  }
  return fallback;
}

/// The shared material for each colour slot of the kit.
class _Slots {
  _Slots() {
    for (final e in _look.entries) {
      final (rough, metal, sheen, clear) = e.value;
      final m = fs.PhysicallyBasedMaterial()
        ..name = e.key
        ..roughnessFactor = rough
        ..metallicFactor = metal;
      if (sheen > 0) {
        m
          ..sheenColor = vm.Vector4(sheen, sheen, sheen * 1.05, 1)
          ..sheenRoughness = .6;
      }
      if (clear > 0) {
        m
          ..clearcoat = clear
          ..clearcoatRoughness = .3;
      }
      if (e.key == 'lens') m.alphaMode = fs.AlphaMode.blend;
      // Face details sit on the skin: draw them over it where they touch.
      if (const {'ink', 'iris', 'eye_white', 'shine', 'mouth', 'teeth', 'tongue', 'blush'}.contains(e.key)) {
        m.depthLayer = e.key == 'shine' || e.key == 'teeth' || e.key == 'tongue' ? 2 : 1;
      }
      byName[e.key] = m;
    }
  }

  // slot: (roughness, metallic, sheen, clearcoat)
  static const _look = <String, (double, double, double, double)>{
    'skin': (.56, 0, .10, 0), 'hair': (.46, 0, 0, .25), 'ink': (.14, 0, 0, .4), 'iris': (.2, 0, 0, .4),
    'eye_white': (.25, 0, 0, .3), 'shine': (.1, 0, 0, 0), 'mouth': (.6, 0, 0, 0), 'teeth': (.3, 0, 0, 0),
    'tongue': (.5, 0, 0, 0), 'blush': (.6, 0, 0, 0), 'cloth': (.82, 0, .18, 0), 'accent': (.78, 0, .16, 0),
    'pants': (.84, 0, .16, 0), 'shoe': (.6, 0, 0, .1), 'sole': (.7, 0, 0, 0), 'metal': (.28, 1, 0, 0),
    'frame': (.35, 0, 0, .2), 'lens': (.05, 0, 0, 0),
  };

  final byName = <String, fs.PhysicallyBasedMaterial>{};

  /// Recolours every slot for [c]. Cheap: just material values.
  void apply(AvatarConfig c) {
    final skin = _hex(c.values['skin'], const Color(0xFFE0A47A));
    final hair = _hex(c.values['hair_color'], const Color(0xFF1E2230));
    void set(String slot, Color color, [double? alpha]) => byName[slot]?.baseColorFactor = _rgba(color, alpha);
    set('skin', skin);
    set('blush', Color.lerp(skin, const Color(0xFFFF6B81), .45)!);
    set('hair', hair);
    set('ink', const Color(0xFF0E0F13));
    set('iris', _hex(c.values['eye_color'], const Color(0xFF3B2416)));
    set('eye_white', const Color(0xFFF7F7FA));
    set('shine', const Color(0xFFFFFFFF));
    set('mouth', Color.lerp(skin, const Color(0xFF5A0E16), .8)!);
    set('teeth', const Color(0xFFF4F4F6));
    set('tongue', const Color(0xFFE0606A));
    set('cloth', _hex(c.values['top_color'], const Color(0xFF2F6FD6)));
    set('accent', _hex(c.values['accent_color'], const Color(0xFFF08A2E)));
    set('pants', _hex(c.values['pants_color'], const Color(0xFF2A3554)));
    set('shoe', _hex(c.values['shoe_color'], const Color(0xFFF5F4F0)));
    set('sole', const Color(0xFFF2EFE8));
    set('metal', const Color(0xFFE9C46A));
    set('frame', const Color(0xFF16181D));
    set('lens', const Color(0xFF9DC4E8), .35);
  }

  /// Points every primitive in [node] at the shared slot materials.
  void adopt(fs.Node node) {
    for (final n in node.meshNodes) {
      for (final prim in n.mesh!.primitives) {
        final slot = byName[prim.material.name];
        if (slot != null) prim.material = slot;
      }
    }
  }
}

// ------------------------------------------------------------------ the stage

/// Where the camera looks for each framing: (target height, distance).
const _framings = {
  AvatarFraming.head: (0.83, 1.30),
  AvatarFraming.bust: (0.70, 2.05),
  AvatarFraming.full: (0.56, 3.75),
};

/// Rest positions of rig joints, read once when a part first appears (the
/// animation moves them afterwards).
final _rest = Expando<vm.Vector3>('rest');

/// A rig joint inside a loaded part, with its rest position.
class _Joint {
  _Joint(this.node) : rest = _rest[node] ??= node.position;
  final fs.Node node;
  final vm.Vector3 rest;
}

/// Owns the flutter_scene [scene]: parts, plinth, light, animation.
class AvatarStage {
  AvatarStage() {
    scene.add(_turntable);
    _turntable.add(_figure);
    scene.directionalLight = fs.DirectionalLight(
      direction: vm.Vector3(.42, -.9, -.5),
      intensity: 2.4,
      castsShadow: true,
      shadowSoftness: .25,
      shadowCascadeCount: 1,
      shadowMaxDistance: 6,
      shadowMapResolution: 1024,
      contactShadows: true,
    )..color = _rgb(const Color(0xFFFFF6EC));
    scene.environmentSettings = fs.EnvironmentSettings(
      environmentIntensity: .95,
      ambientOcclusionEnabled: true,
      ambientOcclusionMethod: fs.AmbientOcclusionMethod.groundTruth,
      ambientOcclusionIntensity: .8,
      ambientOcclusionHalfResolution: true,
      colorGradingEnabled: true,
      contrast: 1.04,
      saturation: 1.04,
    );
    // Hold the frame rate: lower the render scale (then the tier) before
    // frames run long, instead of stuttering.
    scene.renderQuality
      ..adaptive = true
      ..targetFrameRate = 60
      ..minRenderScale = .6;
  }

  final scene = fs.Scene();
  final _turntable = fs.Node(name: 'turntable');
  final _figure = fs.Node(name: 'figure');
  final _slots = _Slots();

  // Loaded parts by asset path (kept, so switching back is instant).
  final _cache = <String, Future<fs.Node?>>{};
  final _shown = <String, fs.Node>{};
  final _joints = <String, List<_Joint>>{};
  fs.Node? _floor;
  String? _floorKey;

  /// The HD base on show (avatar_hd.dart), or null for the kit.
  String? _hdBase, _hdLoading;
  int _generation = 0;

  // The HD base's skeleton (rig.glb), its joints by name and its clips.
  fs.Node? _rig;
  final _rigJoints = <String, fs.Node>{};
  final _clips = <String, fs.AnimationClip>{};
  final _bound = Expando<fs.Node>(); // part -> the rig its skins follow
  String? _emote; // the emote fading in, playing or fading out
  double _emoteMix = 0; // its weight against idle

  double _t = 0, _yaw = -.32, _spin = 0, _pop = 0;
  AvatarFraming framing = AvatarFraming.full;
  AvatarPose pose = AvatarPose.idle;
  var _target = vm.Vector3(0, .56, 0);
  double _distance = 3.75;
  final _angles = List<double>.filled(_PoseAngles.count, 0);

  /// Called when parts finish loading (to drop a loading indicator).
  VoidCallback? onLoaded;
  bool loaded = false;

  Future<fs.Node?> _load(String path) => _cache[path] ??= () async {
        fs.Node? node;
        try {
          node = await fs.loadScene(path); // pre-built by flutter_scene's build hook
        } catch (_) {
          try {
            node = await fs.Node.fromGlbAsset(path); // parsed at runtime
          } catch (error) {
            debugPrint('Avatar: could not load $path ($error)');
            return null;
          }
        }
        // HD parts keep their own textured materials (tinted in _dressHd).
        if (!path.startsWith('assets/avatar_hd/')) _slots.adopt(node);
        return node;
      }();

  /// Loads every option of [key] in the background so taps are instant.
  void prefetch(String key) {
    final base = _hdLoading ?? _hdBase;
    if (base != null && key.startsWith('hd_')) {
      for (final v in hdOptionsFor(base, key)) {
        final path = hdOptionAsset(base, key, v);
        if (path != null) unawaited(_load(path));
      }
      return;
    }
    for (final v in kitOptions[key] ?? const <String>[]) {
      final path = kitAsset(key, v);
      if (path != null) unawaited(_load(path));
    }
  }

  /// Shows [cfg]: recolours at once, swaps only the parts that changed.
  Future<void> show(AvatarConfig cfg) async {
    final hd = isHd(cfg);
    final base = hd ? cfg.s('hd_base') : null;
    _hdLoading = base;
    if (!hd) _slots.apply(cfg);
    _setFloor(cfg.s('background'));
    final wanted = hd ? hdParts(cfg) : kitParts(cfg);
    final generation = ++_generation;
    final chunks = hd ? HdManifest.chunks(base!) : null;
    final rigLoad = hd ? _load(hdRig(base!)) : null;
    final nodes = await Future.wait(wanted.map(_load));
    final hidden = chunks == null ? null : await chunks;
    final rig = rigLoad == null ? null : await rigLoad;
    if (generation != _generation) return; // a newer look arrived meanwhile
    _hdBase = base;
    _useRig(rig);
    final next = <String, fs.Node>{
      for (var i = 0; i < wanted.length; i++)
        if (nodes[i] != null) wanted[i]: nodes[i]!,
    };
    var changed = false;
    for (final e in _shown.entries.toList()) {
      if (!next.containsKey(e.key)) {
        _figure.remove(e.value);
        _shown.remove(e.key);
        changed = true;
      }
    }
    for (final e in next.entries) {
      if (!_shown.containsKey(e.key)) {
        _figure.add(e.value);
        _shown[e.key] = e.value;
        changed = true;
      }
    }
    if (hidden != null) _dressHd(cfg, next.values, hidden);
    final rigNow = _rig;
    if (rigNow != null) {
      for (final part in next.values) {
        _bindSkins(part, rigNow);
      }
    }
    if (changed) {
      _collectJoints();
      if (loaded) _pop = 1;
    }
    if (!loaded) {
      loaded = true;
      onLoaded?.call();
    }
  }

  /// Puts [rig] (an HD base's skeleton, or null for the kit) on the figure
  /// and starts its idle.
  void _useRig(fs.Node? rig) {
    if (identical(rig, _rig)) return;
    final old = _rig;
    if (old != null) {
      // Its clips are made again if this base comes back.
      for (final clip in _clips.values) {
        old.removeAnimationClip(clip);
      }
      _figure.remove(old);
    }
    _rig = rig;
    _rigJoints.clear();
    _clips.clear();
    _emote = null;
    _emoteMix = 0;
    if (rig == null) return;
    void walk(fs.Node n) {
      if (n.name.isNotEmpty) _rigJoints.putIfAbsent(n.name, () => n);
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(rig);
    _figure.add(rig);
    // Exported animation names may carry the action's "rig|" prefix.
    for (final a in rig.parsedAnimations) {
      final name = a.name.split('|').last;
      _clips[name] = rig.createAnimationClip(a)
        ..weight = 0
        ..loop = false;
    }
    final idle = _clips['idle'];
    if (idle != null) {
      idle
        ..loop = true
        ..weight = 1
        ..play();
    }
  }

  /// Points every skin under [part] at [rig]'s joints (matched by name), so
  /// the rig's clips move the part. Each part keeps its own inverse bind
  /// matrices: all parts of a base share the rig's rest pose.
  void _bindSkins(fs.Node part, fs.Node rig) {
    if (identical(_bound[part], rig)) return;
    _bound[part] = rig;
    void walk(fs.Node n) {
      final skin = n.skin;
      if (skin != null) {
        for (var i = 0; i < skin.joints.length; i++) {
          final j = skin.joints[i];
          if (j != null) skin.joints[i] = _rigJoints[j.name] ?? j;
        }
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(part);
  }

  /// The emotes this base can play.
  List<String> get emotes => [for (final e in hdEmotes) if (_clips.containsKey(e)) e];

  /// Plays [name] once over the idle, then settles back into the idle.
  void emote(String name) {
    final clip = _clips[name];
    if (clip == null) return;
    final previous = _emote;
    if (previous != null && previous != name) {
      _clips[previous]?.weight = 0;
      _clips[previous]?.stop();
      _emoteMix = 0;
    }
    _emote = name;
    clip
      ..loop = false
      ..replay();
  }

  /// Fades the playing emote in over the idle and back out when it ends.
  void _blendEmote(double dt) {
    final name = _emote;
    final idle = _clips['idle'];
    if (name == null) {
      idle?.weight = 1;
      return;
    }
    final clip = _clips[name]!;
    final goal = clip.playing ? 1.0 : 0.0;
    final step = dt / .22; // a 0.22 s crossfade
    _emoteMix = goal > _emoteMix ? math.min(1.0, _emoteMix + step) : math.max(0.0, _emoteMix - step);
    clip.weight = _emoteMix;
    idle?.weight = 1 - _emoteMix;
    if (!clip.playing && _emoteMix == 0) {
      clip.stop();
      _emote = null;
    }
  }

  /// HD looks: tint each material by name and hide the skin under clothes.
  void _dressHd(AvatarConfig cfg, Iterable<fs.Node> parts, Map<String, List<String>> chunks) {
    final tints = {for (final e in hdTints(cfg).entries) e.key: _rgba(e.value)};
    final worn = hdWorn(cfg);
    void walk(fs.Node n) {
      if (n.name.startsWith('chunk_')) {
        n.visible = !(chunks[n.name] ?? const <String>[]).any(worn.contains);
      }
      final mesh = n.mesh;
      if (mesh != null) {
        for (final prim in mesh.primitives) {
          final m = prim.material;
          if (m is fs.PhysicallyBasedMaterial) {
            final t = tints[m.name.split('.').first];
            if (t != null) m.baseColorFactor = t;
          }
        }
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    for (final p in parts) {
      walk(p);
    }
  }

  /// Camera target height and distance for the framing (HD bases are
  /// scaled by [hdScale] and framed from their own eye level).
  (double, double) _framing() {
    final b = _hdBase == null ? null : hdBases[_hdBase];
    if (b == null) return _framings[framing]!;
    final (h, eye) = b;
    return switch (framing) {
      AvatarFraming.head => (eye * hdScale - .012, .74),
      AvatarFraming.bust => (eye * hdScale - .17, 1.6),
      AvatarFraming.full => (h * hdScale * .5, 3.75),
    };
  }

  void _collectJoints() {
    _joints.clear();
    void walk(fs.Node n) {
      if (n.name.startsWith('rig:')) {
        (_joints[n.name] ??= []).add(_Joint(n));
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    for (final n in _shown.values) {
      walk(n);
    }
  }

  void _setFloor(String backdrop) {
    if (_floorKey == backdrop && _floor != null) return;
    _floorKey = backdrop;
    if (_floor != null) scene.remove(_floor!);
    final colors = avatarBackdrops[backdrop];
    final fs.Node floor;
    if (colors == null) {
      floor = fs.Node(
        name: 'floor',
        mesh: fs.Mesh(
          fs.DiscGeometry(radius: .55, segments: 64),
          fs.ShadowCatcherMaterial(shadowIntensity: .5, aoStrength: .6, softness: .4, fadeStart: .28, fadeEnd: .5),
        ),
      );
    } else {
      floor = fs.Node(
        name: 'floor',
        mesh: fs.Mesh(
          fs.CylinderGeometry(bottomRadius: .36, topRadius: .36, height: .04, radialSegments: 72),
          fs.PhysicallyBasedMaterial()
            ..metallicFactor = 0
            ..roughnessFactor = .9
            ..baseColorFactor = _rgba(colors.$2),
        ),
      )..position = vm.Vector3(0, -.02, 0);
    }
    floor.shadowCastingMode = fs.ShadowCastingMode.off;
    scene.add(floor);
    _floor = floor;
  }

  /// Turn the figure by a drag ([dx] as a fraction of the view's width).
  void drag(double dx) {
    _yaw += dx * 4;
    _spin = 0;
  }

  void fling(double velocity) => _spin = velocity * 4;

  /// Pinch: zoom between the framings' distances.
  double zoom = 1;

  void resetTurn() {
    _spin = 0;
    _yaw = -.32;
    zoom = 1;
  }

  void tick(double dt) {
    dt = dt.clamp(0.0, .1).toDouble();
    _t += dt;
    if (_spin.abs() > .01) {
      _yaw += _spin * dt;
      _spin *= math.pow(.04, dt).toDouble();
    }
    _pop = math.max(0, _pop - dt * 3.2);
    _blendEmote(dt);
    final (y, d) = _framing();
    final k = 1 - math.exp(-dt * 6);
    _target = _target + (vm.Vector3(0, y, 0) - _target) * k;
    _distance += (d * zoom - _distance) * k;
    _apply(dt);
  }

  fs.Camera camera() => fs.PerspectiveCamera(
        fovRadiansY: 28 * math.pi / 180,
        position: _target + vm.Vector3(0, _distance * .07, _distance),
        target: _target,
      );

  static final _x = vm.Vector3(1, 0, 0), _y = vm.Vector3(0, 1, 0), _z = vm.Vector3(0, 0, 1);

  void _apply(double dt) {
    final t = _t;
    final goal = _PoseAngles.of(pose, t);
    final k = dt == 0 ? 1.0 : 1 - math.exp(-dt * 9);
    for (var i = 0; i < _angles.length; i++) {
      _angles[i] += (goal[i] - _angles[i]) * k;
    }
    final a = _angles;
    final breathe = math.sin(t * 2.1) * .004;
    final squash = math.sin(_pop * math.pi) * .04;
    _turntable.rotation = vm.Quaternion.axisAngle(_y, _yaw);
    final size = _hdBase == null ? 1.0 : hdScale;
    _figure
      ..position = vm.Vector3(0, a[_PoseAngles.bounce], 0)
      ..scale = vm.Vector3(1 + squash * .6, 1 - squash, 1 + squash * .6) * size;

    void each(String name, void Function(_Joint j) f) {
      for (final j in _joints[name] ?? const <_Joint>[]) {
        f(j);
      }
    }

    each('rig:torso', (j) => j.node.position = j.rest + vm.Vector3(0, breathe * .6, 0));
    final armL = vm.Quaternion.axisAngle(_z, a[_PoseAngles.leftOut]) * vm.Quaternion.axisAngle(_x, -a[_PoseAngles.leftForward]);
    final armR = vm.Quaternion.axisAngle(_z, a[_PoseAngles.rightOut]) * vm.Quaternion.axisAngle(_x, -a[_PoseAngles.rightForward]);
    each('rig:armL', (j) => j.node
      ..position = j.rest + vm.Vector3(0, breathe * .6, 0)
      ..rotation = armL);
    each('rig:armR', (j) => j.node
      ..position = j.rest + vm.Vector3(0, breathe * .6, 0)
      ..rotation = armR);
    final head = vm.Quaternion.axisAngle(_y, math.sin(t * .55) * .06 + a[_PoseAngles.headTurn]) *
        vm.Quaternion.axisAngle(_z, a[_PoseAngles.headTilt]) *
        vm.Quaternion.axisAngle(_x, a[_PoseAngles.headNod]);
    each('rig:head', (j) => j.node
      ..position = j.rest + vm.Vector3(0, breathe, 0)
      ..rotation = head);
    final cycle = t % 4.3;
    final lid = cycle > 4.15 ? (((cycle - 4.15) / .15 - .5).abs() * 2).clamp(.08, 1.0).toDouble() : 1.0;
    for (final name in const ['rig:eyeL', 'rig:eyeR']) {
      each(name, (j) => j.node.scale = vm.Vector3(1, lid, 1));
    }
  }
}

/// Target joint angles for a pose at time t. "Out" raises an arm sideways
/// (the left arm's rotation is mirrored), "forward" swings it to the front.
class _PoseAngles {
  static const leftOut = 0, leftForward = 1, rightOut = 2, rightForward = 3;
  static const headTilt = 4, headNod = 5, headTurn = 6, bounce = 7, count = 8;

  static List<double> of(AvatarPose pose, double t) {
    final v = List<double>.filled(count, 0);
    void arms(double left, double right, [double lf = 0, double rf = 0]) {
      v[leftOut] = -left;
      v[rightOut] = right;
      v[leftForward] = lf;
      v[rightForward] = rf;
    }

    switch (pose) {
      case AvatarPose.idle:
        arms(math.sin(t * 1.3) * .03, math.sin(t * 1.3 + 1) * .03);
      case AvatarPose.wave:
        arms(0, 2.35 + math.sin(t * 9) * .24, 0, .25);
        v[headTilt] = -.09;
        v[headTurn] = .08;
      case AvatarPose.cheer:
        final beat = math.sin(t * 6.5);
        arms(2.5 + beat * .1, 2.5 + beat * .1, .15, .15);
        v[bounce] = beat.abs() * .02;
        v[headNod] = -.08;
      case AvatarPose.shrug:
        final lift = (math.sin(t * 2.2) * .5 + .5) * .12;
        arms(.45 + lift, .45 + lift, .55, .55);
        v[headTilt] = .13;
        v[headNod] = .04;
    }
    return v;
  }
}

// ------------------------------------------------------------------ the widget

/// A request to play an emote; a new instance replays it.
class AvatarEmote {
  AvatarEmote(this.name);
  final String name;
}

/// The interactive 3D avatar. Drag to turn, pinch to zoom, double-tap to
/// reset.
class AvatarStageView extends StatefulWidget {
  const AvatarStageView({
    required this.config,
    super.key,
    this.framing = AvatarFraming.full,
    this.pose = AvatarPose.idle,
    this.prefetch,
    this.emote,
  });

  final AvatarConfig config;
  final AvatarFraming framing;
  final AvatarPose pose;

  /// An HD emote to play once (see [hdEmotes]). Each new [AvatarEmote]
  /// plays, even the same emote again.
  final AvatarEmote? emote;

  /// A config key whose options to load ahead (the open tab).
  final String? prefetch;

  @override
  State<AvatarStageView> createState() => _AvatarStageViewState();
}

class _AvatarStageViewState extends State<AvatarStageView> {
  AvatarStage? _stage;
  bool? _gpu = AvatarGpu.available;
  bool _loading = true;
  double _pinchStart = 1;

  @override
  void initState() {
    super.initState();
    if (_gpu == true) {
      _start();
    } else if (_gpu == null) {
      AvatarGpu.ready().then((ok) {
        if (!mounted) return;
        setState(() => _gpu = ok);
        if (ok) _start();
      });
    }
  }

  void _start() {
    try {
      final stage = AvatarStage()
        ..framing = widget.framing
        ..pose = widget.pose
        ..onLoaded = () {
          if (mounted) setState(() => _loading = false);
        };
      _stage = stage;
      unawaited(stage.show(widget.config).then((_) {
        if (widget.emote case final e?) stage.emote(e.name);
      }));
      if (widget.prefetch != null) stage.prefetch(widget.prefetch!);
    } catch (error) {
      debugPrint('Avatar: could not build the GPU scene ($error)');
      _stage = null;
      _gpu = false;
    }
  }

  @override
  void didUpdateWidget(AvatarStageView old) {
    super.didUpdateWidget(old);
    final stage = _stage;
    if (stage == null) return;
    stage
      ..framing = widget.framing
      ..pose = widget.pose;
    if (old.config.key != widget.config.key) unawaited(stage.show(widget.config));
    if (widget.emote != old.emote && widget.emote != null) stage.emote(widget.emote!.name);
    if (widget.prefetch != null && widget.prefetch != old.prefetch) stage.prefetch(widget.prefetch!);
  }

  @override
  Widget build(BuildContext context) {
    final backdrop = avatarBackdrops[widget.config.s('background')];
    final stage = _stage;
    Widget child;
    if (_gpu == false) {
      child = const _NoGpu();
    } else if (stage == null) {
      child = const SizedBox.expand();
    } else {
      child = LayoutBuilder(
        builder: (context, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: (_) => _pinchStart = stage.zoom,
          onScaleUpdate: (d) {
            if (d.pointerCount > 1) {
              stage.zoom = (_pinchStart / d.scale).clamp(.55, 1.6).toDouble();
            } else {
              stage.drag(d.focalPointDelta.dx / box.maxWidth);
            }
          },
          onScaleEnd: (d) => stage.fling(d.velocity.pixelsPerSecond.dx / box.maxWidth),
          onDoubleTap: () {
            HapticFeedback.selectionClick();
            stage.resetTurn();
          },
          child: RepaintBoundary(
            child: fs.SceneView(
              stage.scene,
              cameraBuilder: (_) => stage.camera(),
              onTick: (_, dt) => stage.tick(dt),
              errorBuilder: (context, error, retry) => const _NoGpu(),
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: backdrop?.$1 ?? Colors.transparent,
      child: Stack(fit: StackFit.expand, children: [
        child,
        if (_gpu != false && _loading)
          const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2))),
      ]),
    );
  }
}

class _NoGpu extends StatelessWidget {
  const _NoGpu();

  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'The 3D preview needs a phone with newer graphics.\nYou can still build and save your avatar.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFFC4C8D2), height: 1.4),
          ),
        ),
      );
}
