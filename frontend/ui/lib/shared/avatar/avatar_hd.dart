// Phlio HD avatars: two semi-realistic bases (female, male) made in Blender
// with MPFB / MakeHuman (CC0 assets) and exported by tool/avatar_hd as static
// GLB parts under assets/avatar_hd/<base>/:
//
//   body.glb           skin split into chunks ("chunk_N") + lashes
//   eyes_/brows_/hair_ the face and hair options
//   top_/bottom_/shoes_/hat_  clothes, each fitted to that base
//   manifest.json      which garments hide which skin chunk
//
// Every part's material is named after what it is ("skin", "hair", "brow",
// "cloth", "pants", "shoe", "hat"…) and its texture is normalised, so the
// renderer tints it with one colour: skin tone, hair colour and clothing
// colour are just material values, no reloads.
//
// Picking a base applies that base's starting look; picking a garment resets
// its colour to the garment's own. Config keys start with "hd_"; "kit" = 3.

import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart' show rootBundle;

import 'avatar_character.dart';

const hdKit = 3;

/// Option lists per config key (same lists as the server's).
const hdOptions = <String, List<String>>{
  'hd_base': ['female', 'male'],
  'hd_hair': ['none', 'long', 'bob', 'bob_sleek', 'ponytail', 'braid', 'afro', 'short_1', 'short_2', 'short_3', 'short_4'],
  'hd_eyes': ['brownlight', 'brown', 'green', 'bluegreen', 'blue', 'lightblue', 'deepblue', 'grey', 'ice'],
  'hd_brows': ['b01', 'b02', 'b03', 'b04', 'b05', 'b06', 'b07', 'b08', 'b09', 'b10', 'b11', 'b12'],
  'hd_top': ['fitted_tee', 'tee', 'crew_tee', 'long_sleeve', 'tank', 'crop_top', 'blouse', 'pinstripe', 'layered', 'suit_jacket'],
  'hd_bottom': ['jeans', 'shorts', 'skirt', 'leggings', 'trousers', 'overalls'],
  'hd_shoes': ['trainers', 'oxford', 'loafers', 'derby'],
  'hd_hat': ['none', 'fedora', 'trilby'],
};

/// The starting look of each base (picking a base applies it).
const hdPresets = <String, Map<String, Object>>{
  'female': {
    'hd_hair': 'long', 'hd_eyes': 'brownlight', 'hd_brows': 'b10', 'hd_top': 'fitted_tee', 'hd_bottom': 'jeans',
    'hd_shoes': 'trainers', 'hd_hat': 'none', 'hd_skin': '#EECBB4', 'hd_hair_color': '#2A1A12',
    'hd_top_color': '#E7DFD1', 'hd_bottom_color': '#597896', 'hd_shoe_color': '#9A968E', 'hd_hat_color': '#928A89',
  },
  'male': {
    'hd_hair': 'short_2', 'hd_eyes': 'brownlight', 'hd_brows': 'b01', 'hd_top': 'long_sleeve', 'hd_bottom': 'jeans',
    'hd_shoes': 'oxford', 'hd_hat': 'none', 'hd_skin': '#E9C3A7', 'hd_hair_color': '#2B1D15',
    'hd_top_color': '#45484C', 'hd_bottom_color': '#597896', 'hd_shoe_color': '#9C6347', 'hd_hat_color': '#928A89',
  },
};

/// Defaults for a new avatar: the female base's look.
const hdDefaults = <String, Object>{
  'kit': hdKit,
  'hd_base': 'female',
  'hd_hair': 'long', 'hd_eyes': 'brownlight', 'hd_brows': 'b10', 'hd_top': 'fitted_tee', 'hd_bottom': 'jeans',
  'hd_shoes': 'trainers', 'hd_hat': 'none', 'hd_skin': '#EECBB4', 'hd_hair_color': '#2A1A12',
  'hd_top_color': '#E7DFD1', 'hd_bottom_color': '#597896', 'hd_shoe_color': '#9A968E', 'hd_hat_color': '#928A89',
};

/// Each garment's own colour (from the export's manifest): picking the
/// garment starts it in this colour.
const hdItemColors = <String, String>{
  'hd_top:fitted_tee': '#EDEBE6', 'hd_top:tee': '#EDEBE6', 'hd_top:crew_tee': '#EDEBE6', 'hd_top:long_sleeve': '#EDEBE6',
  'hd_top:tank': '#EDEBE6', 'hd_top:crop_top': '#415979', 'hd_top:blouse': '#503439', 'hd_top:pinstripe': '#535466',
  'hd_top:layered': '#4F5C65', 'hd_top:suit_jacket': '#2A2A2C',
  'hd_bottom:jeans': '#597896', 'hd_bottom:shorts': '#5877AB', 'hd_bottom:skirt': '#503439',
  'hd_bottom:leggings': '#2B3447', 'hd_bottom:trousers': '#2A2A2C', 'hd_bottom:overalls': '#6F9AD8',
  'hd_shoes:trainers': '#9A968E', 'hd_shoes:oxford': '#9C6347', 'hd_shoes:loafers': '#2A262B', 'hd_shoes:derby': '#2E2D2F',
  'hd_hat:fedora': '#928A89', 'hd_hat:trilby': '#928A89',
};

/// The colour key that goes with each option key.
const hdColorKey = <String, String>{
  'hd_hair': 'hd_hair_color', 'hd_top': 'hd_top_color', 'hd_bottom': 'hd_bottom_color',
  'hd_shoes': 'hd_shoe_color', 'hd_hat': 'hd_hat_color',
};

const hdSkinTones = [
  Color(0xFFF6DCCB), Color(0xFFEECBB4), Color(0xFFE9C3A7), Color(0xFFE0B08E), Color(0xFFCF9973),
  Color(0xFFB77D58), Color(0xFF9A6442), Color(0xFF7C4C31), Color(0xFF5E3823), Color(0xFF432819),
];

const hdClothColors = [
  Color(0xFFEDEBE6), Color(0xFFE7DFD1), Color(0xFF1C1F26), Color(0xFF45484C), Color(0xFF597896), Color(0xFF2A3554),
  Color(0xFF2F6FD6), Color(0xFF34C3D0), Color(0xFF39D98A), Color(0xFF6B7F4A), Color(0xFFF6D365), Color(0xFFF08A2E),
  Color(0xFFF5636B), Color(0xFF8C2E3A), Color(0xFFE795D7), Color(0xFF8D78FF), Color(0xFF7A4B2A), Color(0xFFC8B08C),
];

/// Body sizes from the export (metres): height and eye level.
const hdBases = <String, (double, double)>{
  'female': (1.6119, 1.4806),
  'male': (1.8596, 1.7263),
};

/// The HD figure is scaled so both bases sit in the kit's framings.
const hdScale = 1 / 1.75;

bool isHd(AvatarConfig c) => '${c.values['kit']}' == '$hdKit';

String hdAsset(String base, String part) => 'assets/avatar_hd/$base/$part.glb';

const _thumbCat = {
  'hd_hair': 'hair', 'hd_eyes': 'eyes', 'hd_brows': 'brows', 'hd_top': 'top',
  'hd_bottom': 'bottom', 'hd_shoes': 'shoes', 'hd_hat': 'hat',
};

/// The thumbnail for an option tile (on the chosen base).
String hdThumb(String base, String key, String value) => key == 'hd_base'
    ? 'assets/avatar_hd/thumbs/${value}_base.webp'
    : 'assets/avatar_hd/thumbs/${base}_${_thumbCat[key]}_$value.webp';

/// The GLB for one option of [key] on [base], or null for 'none'.
String? hdOptionAsset(String base, String key, String value) {
  if (value == 'none') return null;
  final cat = _thumbCat[key];
  return cat == null ? null : hdAsset(base, '${cat}_$value');
}

/// Every part a config shows.
List<String> hdParts(AvatarConfig c) {
  final b = c.s('hd_base');
  return [
    hdAsset(b, 'body'),
    for (final key in const ['hd_eyes', 'hd_brows', 'hd_hair', 'hd_top', 'hd_bottom', 'hd_shoes', 'hd_hat'])
      if (hdOptionAsset(b, key, c.s(key)) case final path?) path,
  ];
}

/// Garments worn (as the manifest names them), for hiding skin underneath.
Set<String> hdWorn(AvatarConfig c) => {
      'top:${c.s('hd_top')}',
      'bottom:${c.s('hd_bottom')}',
      'shoes:${c.s('hd_shoes')}',
      if (c.s('hd_hat') != 'none') 'hat:${c.s('hd_hat')}',
    };

/// Tint per material name.
Map<String, Color> hdTints(AvatarConfig c) {
  final hair = c.color('hd_hair_color', const Color(0xFF2A1A12));
  return {
    'skin': c.color('hd_skin', const Color(0xFFEECBB4)),
    'hair': hair,
    'brow': Color.lerp(hair, const Color(0xFF000000), .25)!,
    'lash': const Color(0xFF1A1210),
    'cloth': c.color('hd_top_color', const Color(0xFFE7DFD1)),
    'pants': c.color('hd_bottom_color', const Color(0xFF597896)),
    'shoe': c.color('hd_shoe_color', const Color(0xFF9A968E)),
    'hat': c.color('hd_hat_color', const Color(0xFF928A89)),
  };
}

/// A config with [base] picked: that base's starting look.
AvatarConfig hdWithBase(AvatarConfig c, String base) =>
    AvatarConfig({...c.values, 'kit': hdKit, 'hd_base': base, ...?hdPresets[base]});

/// [key] set to [value]; a new garment starts in its own colour.
AvatarConfig hdWithOption(AvatarConfig c, String key, String value) {
  var next = c.copyWith(key, value);
  final colorKey = hdColorKey[key];
  final own = hdItemColors['$key:$value'];
  if (colorKey != null && own != null && key != 'hd_hair') next = next.copyWith(colorKey, own);
  return next;
}

/// Older looks (the chibi kit) open in the HD builder on the default base.
AvatarConfig hdUpgrade(AvatarConfig c) {
  if (isHd(c)) return c;
  return AvatarConfig({...c.values, ...hdDefaults});
}

/// Which skin chunks each garment hides, per base (manifest.json).
class HdManifest {
  static final _chunks = <String, Future<Map<String, List<String>>>>{};

  static Future<Map<String, List<String>>> chunks(String base) => _chunks[base] ??= () async {
        try {
          final m = jsonDecode(await rootBundle.loadString('assets/avatar_hd/$base/manifest.json')) as Map;
          return {
            for (final e in (m['chunks'] as Map).entries) '${e.key}': [for (final v in e.value as List) '$v'],
          };
        } catch (_) {
          return const <String, List<String>>{};
        }
      }();
}

/// The older canvas avatar (stickers, devices without Flutter GPU) reads the
/// first-generation keys; keep them close to the HD look.
AvatarConfig hdLegacy(AvatarConfig c) {
  String pick(Map<String, String> m, String key, String fallback) => m[c.s(key)] ?? fallback;
  return AvatarConfig({
    ...c.values,
    'skin': c.values['hd_skin'] ?? '#EECBB4',
    'hair_color': c.values['hd_hair_color'] ?? '#2A1A12',
    'top_color': c.values['hd_top_color'] ?? '#E7DFD1',
    'pants_color': c.values['hd_bottom_color'] ?? '#597896',
    'hair': pick(const {
      'none': 'none', 'long': 'long', 'bob': 'bob', 'bob_sleek': 'bob', 'ponytail': 'ponytail', 'braid': 'long',
      'afro': 'afro', 'short_1': 'short', 'short_2': 'swept', 'short_3': 'quiff', 'short_4': 'buzz',
    }, 'hd_hair', 'swept'),
    'eye_color': pick(const {
      'brownlight': '#8A6A3C', 'brown': '#3B2416', 'green': '#5B7F3A', 'bluegreen': '#4E8C84', 'blue': '#3F6FB5',
      'lightblue': '#7BA7D9', 'deepblue': '#2D4E9A', 'grey': '#6B6F7A', 'ice': '#A9C3D6',
    }, 'hd_eyes', '#3B2416'),
    'top': pick(const {
      'fitted_tee': 'tee', 'tee': 'tee', 'crew_tee': 'tee', 'tank': 'tee', 'crop_top': 'tee', 'long_sleeve': 'track',
      'blouse': 'shirt', 'pinstripe': 'shirt', 'layered': 'jacket', 'suit_jacket': 'suit',
    }, 'hd_top', 'tee'),
  });
}

/// Tile labels.
String hdLabel(String key, String v) {
  if (v == 'none') return 'None';
  if (key == 'hd_brows') return 'Style ${int.parse(v.substring(1))}';
  const names = {
    'female': 'Female', 'male': 'Male', 'bob_sleek': 'Sleek bob', 'short_1': 'Crop', 'short_2': 'Side part',
    'short_3': 'Textured', 'short_4': 'Slick', 'brownlight': 'Hazel', 'bluegreen': 'Teal', 'lightblue': 'Light blue',
    'deepblue': 'Deep blue', 'fitted_tee': 'Fitted tee', 'crew_tee': 'Crew tee', 'long_sleeve': 'Long sleeve',
    'crop_top': 'Crop top', 'suit_jacket': 'Suit jacket', 'layered': 'Vest & shirt',
  };
  return names[v] ?? v[0].toUpperCase() + v.substring(1).replaceAll('_', ' ');
}
