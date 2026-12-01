// Phlio avatar on the GPU — the same character as avatar_character.dart,
// rendered with flutter_scene (Flutter GPU):
//
//   * The procedural mesh is built at a higher tessellation (detail 2) and
//     split into nodes by animation group: legs, body, both arms (posed
//     around the shoulders), head (around the neck) and each eye (blinks
//     around its own pivot).
//   * Within a node, triangles are grouped by material kind into meshes with
//     smooth normals (a 48° crease keeps hair locks and lapels crisp) and
//     linear vertex colours, lit by physically based materials: soft skin,
//     cloth with a little sheen, clear-coated hair, metal, tinted glass.
//   * Face decals (eyes, brows, mouth) follow the head's curve and get a
//     depth layer each, so stacked layers never fight.
//   * Studio light: the default image-based lighting plus one soft
//     shadow-casting key light, ground-truth ambient occlusion and a flat
//     plinth that catches the shadow. No bloom, no glow.
//
// Devices without Flutter GPU fall back to the canvas renderer
// (AvatarFigure) automatically — see [AvatarStageView].

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:vector_math/vector_math.dart' as vm;

import 'avatar_figure.dart';
import 'avatar_mesh.dart';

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
          debugPrint('Avatar: GPU renderer unavailable, using the canvas renderer ($error)');
          return available = false;
        }
      }();
}

// ------------------------------------------------------------------ mesh → GPU

const _headPivot = V3(0, 3.1, 0);
V3 _shoulder(double sx) => V3(sx * .66, 2.64, 0);

/// One mesh's worth of triangles: same node, material kind, sidedness and
/// depth layer.
class _Part {
  _Part(this.kind, this.twoSided, this.layer);
  final int kind, layer;
  final bool twoSided;
  final points = <V3>[];
  final colors = <Color>[];
}

/// A node of the figure (pivot in figure space) and its parts.
class _Group {
  _Group(this.pivot);
  final V3 pivot;
  final parts = <String, _Part>{};
}

/// CPU-side arrays for one look, cached so flipping between options is cheap.
class _Built {
  _Built(this.groups);
  final Map<String, (V3 pivot, List<(int kind, bool twoSided, int layer, Float32List pos, Float32List nor, Float32List col)>)>
      groups;
}

final _built = <String, _Built>{};

_Built _build(AvatarConfig cfg) {
  final hit = _built.remove(cfg.key);
  if (hit != null) return _built[cfg.key] = hit;
  final tris = buildAvatarMesh(cfg, detail: 2);

  final groups = <String, _Group>{};
  _Group group(String id, V3 pivot) => groups[id] ??= _Group(pivot);
  // Depth layers: decals and front details carry a sort bias for the canvas
  // renderer; here each distinct bias within a node becomes a layer.
  final biases = <String, List<double>>{};
  (String, V3) home(Tri t) => switch (t.group) {
        gBody => ('body', const V3(0, 0, 0)),
        gArmL => ('armL', _shoulder(-1)),
        gArmR => ('armR', _shoulder(1)),
        gHead => ('head', _headPivot),
        gEyes when t.pivot != null => (
            'eye:${t.pivot!.x.toStringAsFixed(3)}',
            t.pivot!,
          ),
        gEyes => ('head', _headPivot),
        _ => ('legs', const V3(0, 0, 0)),
      };
  for (final t in tris) {
    if (t.bias > 0) (biases[home(t).$1] ??= []).add(t.bias);
  }
  final ranks = {
    for (final e in biases.entries) e.key: (e.value.toSet().toList()..sort()),
  };
  for (final t in tris) {
    final (id, pivot) = home(t);
    final g = group(id, pivot);
    final layer = t.bias <= 0 ? 0 : math.min(8, ranks[id]!.indexOf(t.bias) + 1);
    final part = g.parts.putIfAbsent('${t.kind}|${t.twoSided}|$layer', () => _Part(t.kind, t.twoSided, layer));
    for (final v in [t.a, t.b, t.c]) {
      part.points.add(v - pivot);
      part.colors.add(t.color);
    }
  }

  final out = <String, (V3, List<(int, bool, int, Float32List, Float32List, Float32List)>)>{};
  for (final e in groups.entries) {
    out[e.key] = (
      e.value.pivot,
      [
        for (final p in e.value.parts.values)
          (p.kind, p.twoSided, p.layer, _positions(p.points), _smoothNormals(p.points), _linearColors(p.colors)),
      ],
    );
  }
  final built = _Built(out);
  _built[cfg.key] = built;
  if (_built.length > 12) _built.remove(_built.keys.first);
  return built;
}

Float32List _positions(List<V3> p) {
  final out = Float32List(p.length * 3);
  for (var i = 0; i < p.length; i++) {
    out[i * 3] = p[i].x;
    out[i * 3 + 1] = p[i].y;
    out[i * 3 + 2] = p[i].z;
  }
  return out;
}

/// Vertex normals averaged over the faces that share a corner, except across
/// creases sharper than 48° (hair locks, collars, soles stay crisp).
Float32List _smoothNormals(List<V3> p) {
  final n = p.length ~/ 3;
  final face = [for (var i = 0; i < n; i++) (p[3 * i + 1] - p[3 * i]).cross(p[3 * i + 2] - p[3 * i])];
  final unit = [for (final f in face) f.unit];
  String key(V3 v) => '${(v.x * 4000).round()},${(v.y * 4000).round()},${(v.z * 4000).round()}';
  final keys = [for (final v in p) key(v)];
  final shared = <String, List<int>>{};
  for (var i = 0; i < p.length; i++) {
    (shared[keys[i]] ??= []).add(i ~/ 3);
  }
  final crease = math.cos(48 * math.pi / 180);
  final out = Float32List(p.length * 3);
  for (var i = 0; i < p.length; i++) {
    final f = i ~/ 3;
    var sum = const V3(0, 0, 0);
    for (final g in shared[keys[i]]!) {
      if (unit[g].dot(unit[f]) >= crease) sum = sum + face[g];
    }
    final u = sum.length < 1e-12 ? unit[f] : sum.unit;
    out[i * 3] = u.x;
    out[i * 3 + 1] = u.y;
    out[i * 3 + 2] = u.z;
  }
  return out;
}

double _linear(double c) => c <= .04045 ? c / 12.92 : math.pow((c + .055) / 1.055, 2.4).toDouble();

// Engine colours are linear; Flutter colours are sRGB.
vm.Vector3 _linearRgb(Color c) => vm.Vector3(_linear(c.r), _linear(c.g), _linear(c.b));
vm.Vector4 _linearRgba(Color c) => vm.Vector4(_linear(c.r), _linear(c.g), _linear(c.b), c.a);

Float32List _linearColors(List<Color> colors) {
  final out = Float32List(colors.length * 4);
  for (var i = 0; i < colors.length; i++) {
    final c = colors[i];
    out[i * 4] = _linear(c.r);
    out[i * 4 + 1] = _linear(c.g);
    out[i * 4 + 2] = _linear(c.b);
    out[i * 4 + 3] = c.a;
  }
  return out;
}

fs.PhysicallyBasedMaterial _material(int kind, bool twoSided, int layer) {
  final m = fs.PhysicallyBasedMaterial()
    ..metallicFactor = 0
    ..doubleSided = twoSided
    ..depthLayer = layer;
  switch (kind) {
    case kSkin:
      m
        ..roughnessFactor = .6
        ..specular = .45;
    case kHair:
      m
        ..roughnessFactor = .42
        ..clearcoat = .3
        ..clearcoatRoughness = .35;
    case kMetal:
      m
        ..metallicFactor = 1
        ..roughnessFactor = .26;
    case kGlass:
      m
        ..alphaMode = fs.AlphaMode.blend
        ..roughnessFactor = .06;
    case kUnlit:
      // Eyes, brows and lips: a little gloss, like a painted figurine.
      m.roughnessFactor = .38;
    default:
      // Cloth: matte with a soft fabric sheen at grazing angles.
      m
        ..roughnessFactor = .82
        ..sheenColor = vm.Vector4(.16, .16, .18, 1)
        ..sheenRoughness = .55;
  }
  return m;
}

// ------------------------------------------------------------------ the stage

/// Where the camera looks for each framing: (target height, distance).
const _framings = {
  AvatarFraming.head: (3.74, 3.5),
  AvatarFraming.bust: (3.22, 5.7),
  AvatarFraming.full: (2.28, 10.6),
};

/// Owns the flutter_scene [scene]: the figure, plinth, light and animation.
class AvatarStage {
  AvatarStage() {
    scene.add(_turntable);
    scene.directionalLight = fs.DirectionalLight(
      direction: vm.Vector3(.42, -.9, -.48),
      intensity: 2.4,
      castsShadow: true,
      shadowSoftness: .28,
      shadowCascadeCount: 2,
      shadowMaxDistance: 24,
      contactShadows: true,
    )..color = _linearRgb(const Color(0xFFFFF6EC));
    scene.environmentSettings = fs.EnvironmentSettings(
      environmentIntensity: .95,
      ambientOcclusionEnabled: true,
      ambientOcclusionMethod: fs.AmbientOcclusionMethod.groundTruth,
      ambientOcclusionIntensity: .85,
      colorGradingEnabled: true,
      contrast: 1.04,
      saturation: 1.05,
    );
  }

  final scene = fs.Scene();
  final _turntable = fs.Node(name: 'turntable');
  fs.Node? _figure, _floor;
  fs.Node? _body, _head, _armL, _armR;
  final _eyes = <fs.Node>[];
  String? _shown, _floorKey;

  double _t = 0, _yaw = -.32, _spin = 0, _pop = 0;
  AvatarFraming framing = AvatarFraming.full;
  AvatarPose pose = AvatarPose.idle;
  var _target = vm.Vector3(0, 2.28, 0);
  double _distance = 10.6;
  final _angles = List<double>.filled(_PoseAngles.count, 0);

  /// Shows [cfg] (rebuilding the figure when the look changed).
  void show(AvatarConfig cfg) {
    if (_shown == cfg.key) return;
    final first = _shown == null;
    _shown = cfg.key;
    final built = _build(cfg);
    final figure = fs.Node(name: 'figure');
    _eyes.clear();
    _body = _head = _armL = _armR = null;
    final nodes = <String, fs.Node>{};
    for (final e in built.groups.entries) {
      final (pivot, parts) = e.value;
      final node = fs.Node(name: e.key);
      for (final (kind, twoSided, layer, pos, nor, col) in parts) {
        final part = fs.Node(
          mesh: fs.Mesh(
            fs.MeshGeometry.fromArrays(positions: pos, normals: nor, colors: col),
            _material(kind, twoSided, layer),
          ),
        );
        // Flat face details and glass don't need to cast shadows.
        if (kind == kGlass || kind == kUnlit || (layer > 0 && kind != kHair)) {
          part.shadowCastingMode = fs.ShadowCastingMode.off;
        }
        node.add(part);
      }
      node.position = vm.Vector3(pivot.x, pivot.y, pivot.z);
      nodes[e.key] = node;
    }
    _body = nodes['body'] ?? fs.Node(name: 'body');
    _head = nodes['head'] ?? fs.Node(name: 'head');
    _head!.position = vm.Vector3(_headPivot.x, _headPivot.y, _headPivot.z);
    _armL = nodes['armL'];
    _armR = nodes['armR'];
    if (nodes['legs'] != null) figure.add(nodes['legs']!);
    figure.add(_body!);
    // Arms ride on the body (breathing); eyes on the head (turning).
    for (final arm in [_armL, _armR]) {
      if (arm != null) _body!.add(arm);
    }
    figure.add(_head!);
    for (final e in nodes.entries.where((e) => e.key.startsWith('eye:'))) {
      final pivot = built.groups[e.key]!.$1;
      e.value.position = vm.Vector3(pivot.x - _headPivot.x, pivot.y - _headPivot.y, pivot.z - _headPivot.z);
      _head!.add(e.value);
      _eyes.add(e.value);
    }

    if (_figure != null) _turntable.remove(_figure!);
    _turntable.add(figure);
    _figure = figure;
    if (!first) _pop = 1;
    _setFloor(cfg.s('background'));
    _apply(0);
  }

  void _setFloor(String backdrop) {
    if (_floorKey == backdrop && _floor != null) return;
    _floorKey = backdrop;
    if (_floor != null) scene.remove(_floor!);
    final colors = avatarBackdrops[backdrop];
    final fs.Node floor;
    if (colors == null) {
      // No backdrop: just the shadow, over whatever is behind the view.
      floor = fs.Node(
        name: 'floor',
        mesh: fs.Mesh(
          fs.DiscGeometry(radius: 2.4, segments: 64),
          fs.ShadowCatcherMaterial(shadowIntensity: .5, aoStrength: .6, softness: .4, fadeStart: 1.3, fadeEnd: 2.3),
        ),
      );
    } else {
      // A flat round plinth in a shade of the backdrop.
      floor = fs.Node(
        name: 'floor',
        mesh: fs.Mesh(
          fs.CylinderGeometry(bottomRadius: 1.62, topRadius: 1.62, height: .18, radialSegments: 72),
          fs.PhysicallyBasedMaterial()
            ..metallicFactor = 0
            ..roughnessFactor = .9
            ..baseColorFactor = _linearRgba(colors.$2),
        ),
      )..position = vm.Vector3(0, -.09, 0);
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
  void resetTurn() {
    _spin = 0;
    _yaw = -.32;
  }

  void tick(double dt) {
    dt = dt.clamp(0.0, .1).toDouble();
    _t += dt;
    if (_spin.abs() > .01) {
      _yaw += _spin * dt;
      _spin *= math.pow(.04, dt).toDouble();
    }
    _pop = math.max(0, _pop - dt * 3.2);
    // Camera eases to the framing for the open tab.
    final (y, d) = _framings[framing]!;
    final k = 1 - math.exp(-dt * 6);
    _target = _target + (vm.Vector3(0, y, 0) - _target) * k;
    _distance += (d - _distance) * k;
    _apply(dt);
  }

  fs.Camera camera() => fs.PerspectiveCamera(
        fovRadiansY: 28 * math.pi / 180,
        position: _target + vm.Vector3(0, _distance * .07, _distance),
        target: _target,
      );

  void _apply(double dt) {
    final t = _t;
    final goal = _PoseAngles.of(pose, t);
    final k = dt == 0 ? 1.0 : 1 - math.exp(-dt * 9);
    for (var i = 0; i < _angles.length; i++) {
      _angles[i] += (goal[i] - _angles[i]) * k;
    }
    final a = _angles;
    final breathe = math.sin(t * 2.1) * .018;
    // A soft squash when the look changes.
    final squash = math.sin(_pop * math.pi) * .045;
    _turntable.rotation = vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), _yaw);
    final figure = _figure;
    if (figure == null) return;
    figure.position = vm.Vector3(0, a[_PoseAngles.bounce], 0);
    figure.scale = vm.Vector3(1 + squash * .6, 1 - squash, 1 + squash * .6);
    _body?.position = vm.Vector3(0, breathe * .6, 0);
    _head?.position = vm.Vector3(_headPivot.x, _headPivot.y + breathe, _headPivot.z);
    _head?.rotation = vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), math.sin(t * .55) * .06 + a[_PoseAngles.headTurn]) *
        vm.Quaternion.axisAngle(vm.Vector3(0, 0, 1), a[_PoseAngles.headTilt]) *
        vm.Quaternion.axisAngle(vm.Vector3(1, 0, 0), a[_PoseAngles.headNod]);
    for (final (arm, z, x) in [
      (_armL, a[_PoseAngles.leftOut], a[_PoseAngles.leftForward]),
      (_armR, a[_PoseAngles.rightOut], a[_PoseAngles.rightForward]),
    ]) {
      arm?.rotation =
          vm.Quaternion.axisAngle(vm.Vector3(0, 0, 1), z) * vm.Quaternion.axisAngle(vm.Vector3(1, 0, 0), -x);
    }
    final cycle = t % 4.3;
    final lid = cycle > 4.15 ? (((cycle - 4.15) / .15 - .5).abs() * 2).clamp(.08, 1.0).toDouble() : 1.0;
    for (final eye in _eyes) {
      eye.scale = vm.Vector3(1, lid, 1);
    }
  }
}

/// Target joint angles for a pose at time t. "Out" raises an arm sideways
/// (radians; the left arm's rotation is mirrored), "forward" swings it to
/// the front.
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
        arms(.07 + math.sin(t * 1.3) * .02, .07 + math.sin(t * 1.3 + 1) * .02);
      case AvatarPose.wave:
        arms(.08, 2.5 + math.sin(t * 9) * .24, 0, .2);
        v[headTilt] = -.09;
        v[headTurn] = .08;
      case AvatarPose.cheer:
        final beat = math.sin(t * 6.5);
        arms(2.65 + beat * .1, 2.65 + beat * .1, .15, .15);
        v[bounce] = beat.abs() * .09;
        v[headNod] = -.08;
      case AvatarPose.shrug:
        final lift = (math.sin(t * 2.2) * .5 + .5) * .12;
        arms(.5 + lift, .5 + lift, .55, .55);
        v[headTilt] = .13;
        v[headNod] = .04;
    }
    return v;
  }
}

// ------------------------------------------------------------------ the widget

/// The interactive 3D avatar: GPU-rendered with flutter_scene where the
/// device supports Flutter GPU, the canvas renderer otherwise. Drag to turn,
/// double-tap to face front again.
class AvatarStageView extends StatefulWidget {
  const AvatarStageView({
    required this.config,
    super.key,
    this.framing = AvatarFraming.full,
    this.pose = AvatarPose.idle,
  });

  final AvatarConfig config;
  final AvatarFraming framing;
  final AvatarPose pose;

  @override
  State<AvatarStageView> createState() => _AvatarStageViewState();
}

class _AvatarStageViewState extends State<AvatarStageView> {
  AvatarStage? _stage;
  bool? _gpu = AvatarGpu.available;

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
      _stage = AvatarStage()
        ..framing = widget.framing
        ..pose = widget.pose
        ..show(widget.config);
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
    if (old.config.key != widget.config.key) {
      try {
        stage.show(widget.config);
      } catch (error) {
        debugPrint('Avatar: could not update the GPU scene ($error)');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final backdrop = avatarBackdrops[widget.config.s('background')];
    return ColoredBox(
      color: backdrop?.$1 ?? Colors.transparent,
      child: LayoutBuilder(builder: (context, box) {
        final stage = _stage;
        if (_gpu == false || (_gpu == true && stage == null)) {
          // Canvas fallback, same framing and drag-to-turn.
          final size = math.min(box.maxWidth, box.maxHeight * 6 / 7);
          return Center(
            child: AvatarFigure(
              config: widget.config,
              size: size,
              interactive: true,
              background: false,
              framing: widget.framing,
            ),
          );
        }
        if (stage == null) return const SizedBox.expand();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) => stage.drag(d.delta.dx / box.maxWidth),
          onHorizontalDragEnd: (d) => stage.fling((d.primaryVelocity ?? 0) / box.maxWidth),
          onDoubleTap: () {
            HapticFeedback.selectionClick();
            stage.resetTurn();
          },
          child: fs.SceneView(
            stage.scene,
            cameraBuilder: (_) => stage.camera(),
            onTick: (_, dt) => stage.tick(dt),
            errorBuilder: (context, error, retry) => Center(
              child: AvatarFigure(
                config: widget.config,
                size: math.min(box.maxWidth, box.maxHeight * 6 / 7),
                interactive: true,
                background: false,
                framing: widget.framing,
              ),
            ),
          ),
        );
      }),
    );
  }
}
