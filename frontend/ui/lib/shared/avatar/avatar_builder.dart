// Build your Phlio avatar in 3D. Pick a base body (female or male, the HD
// avatars of avatar_hd.dart: semi-realistic MPFB/MakeHuman characters
// rendered on the GPU with flutter_scene), then hair, eyes, brows, clothes
// and a hat, each with its colours; makeup and earrings on the female base,
// facial hair on the male one. Emote chips under the figure play its body
// animations (wave, dance, bow…). Drag to turn the figure, pinch to zoom;
// the camera moves to the part you're editing. Option tiles are pre-rendered
// thumbnails, so the grid costs nothing to draw; undo / redo and shuffle.
// Save stores the look on your account (plus the first-generation keys the
// canvas sticker avatar reads).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/colors.dart';
import 'avatar_figure.dart';
import 'avatar_hd.dart';
import 'avatar_scene.dart';

Future<AvatarConfig?> openAvatarBuilder(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push<AvatarConfig>(MaterialPageRoute(builder: (_) => const AvatarBuilderScreen(), fullscreenDialog: true));

class AvatarBuilderScreen extends ConsumerStatefulWidget {
  const AvatarBuilderScreen({super.key});

  @override
  ConsumerState<AvatarBuilderScreen> createState() => _AvatarBuilderScreenState();
}

class _Tab {
  const _Tab(this.label, {this.option, this.colors = const [], this.framing = AvatarFraming.head, this.only});
  final String label;
  final String? option; // config key
  final List<(String, String, List<Color>)> colors; // (key, label, palette)
  final AvatarFraming framing; // where the camera goes
  final String? only; // the one base this tab is for
}

const _tabs = [
  _Tab('Body', option: 'hd_base', colors: [('hd_skin', 'Skin tone', hdSkinTones)], framing: AvatarFraming.full),
  _Tab('Hair', option: 'hd_hair', colors: [('hd_hair_color', 'Colour', avatarHairColors)]),
  _Tab('Eyes', option: 'hd_eyes'),
  _Tab('Brows', option: 'hd_brows', colors: [('hd_hair_color', 'Colour', avatarHairColors)]),
  _Tab('Top', option: 'hd_top', framing: AvatarFraming.bust, colors: [('hd_top_color', 'Colour', hdClothColors)]),
  _Tab('Bottoms', option: 'hd_bottom', framing: AvatarFraming.full, colors: [('hd_bottom_color', 'Colour', hdClothColors)]),
  _Tab('Shoes', option: 'hd_shoes', framing: AvatarFraming.full, colors: [('hd_shoe_color', 'Colour', hdClothColors)]),
  _Tab('Hats', option: 'hd_hat', colors: [('hd_hat_color', 'Colour', hdClothColors)]),
  _Tab('Makeup', option: 'hd_makeup', colors: [('hd_lip_color', 'Lip colour', hdLipColors)], only: 'female'),
  _Tab('Earrings', option: 'hd_earrings', colors: [('hd_metal_color', 'Metal', hdMetalColors)], only: 'female'),
  _Tab('Facial hair', option: 'hd_facial', colors: [('hd_hair_color', 'Colour', avatarHairColors)], only: 'male'),
  _Tab('Backdrop', option: 'background', framing: AvatarFraming.full),
];

/// The tabs for [base] (some items exist on one base only).
List<_Tab> _tabsFor(String base) => [for (final t in _tabs) if (t.only == null || t.only == base) t];

const _emoteIcons = <String, IconData>{
  'wave': Icons.waving_hand_rounded,
  'clap': Icons.sign_language_rounded,
  'cheer': Icons.celebration_rounded,
  'thumbs_up': Icons.thumb_up_alt_rounded,
  'shrug': Icons.sentiment_neutral_rounded,
  'dance': Icons.music_note_rounded,
  'bow': Icons.self_improvement_rounded,
  'salute': Icons.front_hand_rounded,
  'heart_hands': Icons.favorite_rounded,
  'laugh': Icons.sentiment_very_satisfied_rounded,
};

String _label(String option, String v) {
  if (option.startsWith('hd_')) return hdLabel(option, v);
  if (v == 'none') return 'None';
  if (option == 'background' && v == 'gradient') return 'Lilac';
  if (v == 'o') return 'Oh';
  return v.split('_').map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}

class _AvatarBuilderScreenState extends ConsumerState<AvatarBuilderScreen> {
  // Undo history: every change is a new entry; [_at] is the one shown.
  final _history = <AvatarConfig>[];
  int _at = 0;
  String? _savedKey;
  int tab = 0;
  AvatarPose pose = AvatarPose.idle;
  AvatarEmote? _emote; // the last emote chip tapped (HD)
  bool saving = false;

  AvatarConfig? get cfg => _history.isEmpty ? null : _history[_at];
  bool get _dirty => cfg != null && cfg!.key != _savedKey;

  @override
  void initState() {
    super.initState();
    // Older looks (the chibi kit) open on the HD default.
    ref.read(myAvatarProvider.future).then((value) => _load(hdUpgrade(value ?? AvatarConfig(null))),
        onError: (_) => _load(AvatarConfig(null)));
  }

  void _load(AvatarConfig value) {
    if (!mounted) return;
    setState(() {
      _history
        ..clear()
        ..add(value);
      _at = 0;
      _savedKey = value.key;
    });
  }

  void _push(AvatarConfig next) {
    if (next.key == cfg?.key) return;
    setState(() {
      _history
        ..removeRange(_at + 1, _history.length)
        ..add(next);
      if (_history.length > 60) _history.removeAt(0);
      _at = _history.length - 1;
    });
  }

  void _set(String key, Object value) {
    HapticFeedback.selectionClick();
    final c = cfg!;
    if (key == 'hd_base' && value is String) {
      _push(hdWithBase(c, value)); // a base starts with its own look
    } else if (value is String && hdOptions.containsKey(key)) {
      _push(hdWithOption(c, key, value)); // a garment starts in its own colour
    } else {
      _push(c.copyWith(key, value));
    }
  }

  void _step(int by) {
    HapticFeedback.selectionClick();
    setState(() => _at = (_at + by).clamp(0, _history.length - 1).toInt());
  }

  void _shuffle() {
    final r = math.Random();
    var next = cfg!;
    T pick<T>(List<T> l) => l[r.nextInt(l.length)];
    // Same base; everything else at random (hats now and then).
    final base = next.s('hd_base');
    const sometimes = {'hd_hat': .75, 'hd_makeup': .4, 'hd_earrings': .5, 'hd_facial': .45}; // chance of none
    for (final key in hdOptions.keys) {
      if (key == 'hd_base') continue;
      final values = hdOptionsFor(base, key).where((v) => v != 'none').toList();
      if (values.isEmpty) continue;
      final v = r.nextDouble() < (sometimes[key] ?? 0) ? 'none' : pick(values);
      next = hdWithOption(next, key, v);
    }
    next = next
        .copyWith('hd_skin', hexOf(pick(hdSkinTones)))
        .copyWith('hd_hair_color', hexOf(pick(avatarHairColors.take(8).toList())));
    if (r.nextBool()) next = next.copyWith('hd_top_color', hexOf(pick(hdClothColors)));
    if (r.nextBool()) next = next.copyWith('hd_bottom_color', hexOf(pick(hdClothColors)));
    HapticFeedback.mediumImpact();
    _push(next);
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      final look = hdLegacy(cfg!);
      await saveMyAvatar(look);
      ref.invalidate(myAvatarProvider);
      _savedKey = cfg!.key;
      if (mounted) Navigator.pop(context, look);
    } catch (_) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Could not save your avatar. Check your connection and try again.')));
      }
    }
  }

  Future<void> _close() async {
    if (!_dirty) {
      Navigator.pop(context);
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: PhlioColors.surfaceElevated,
        title: const Text('Discard changes?'),
        content: const Text('Your avatar keeps its last saved look.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
        ],
      ),
    );
    if (leave == true && mounted) {
      _savedKey = cfg?.key; // let the pop through
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = cfg;
    final tabs = _tabsFor(c?.s('hd_base') ?? 'female');
    final t = tabs[tab.clamp(0, tabs.length - 1).toInt()];
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: PhlioColors.background,
        body: SafeArea(
          bottom: false,
          child: c == null
              ? const Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4)))
              : Column(children: [
                  _header(),
                  Expanded(
                    flex: 11,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: _stage(c, t),
                    ),
                  ),
                  Expanded(flex: 10, child: _panel(c, t, tabs)),
                ]),
        ),
      ),
    );
  }

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 16, 6),
        child: Row(children: [
          IconButton(tooltip: 'Close', onPressed: _close, icon: const Icon(Icons.close_rounded)),
          const SizedBox(width: 2),
          const Expanded(
            child: Text('Avatar',
                style: TextStyle(color: PhlioColors.textPrimary, fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -.2)),
          ),
          IconButton(tooltip: 'Undo', onPressed: _at > 0 ? () => _step(-1) : null, icon: const Icon(Icons.undo_rounded)),
          IconButton(
            tooltip: 'Redo',
            onPressed: _at < _history.length - 1 ? () => _step(1) : null,
            icon: const Icon(Icons.redo_rounded),
          ),
          const SizedBox(width: 6),
          FilledButton(
            onPressed: saving ? null : _save,
            style: FilledButton.styleFrom(
              backgroundColor: PhlioColors.textPrimary,
              foregroundColor: PhlioColors.background,
              disabledBackgroundColor: PhlioColors.surfaceElevated,
              minimumSize: const Size(76, 40),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
            ),
            child: saving
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save'),
          ),
        ]),
      );

  Widget _stage(AvatarConfig c, _Tab t) {
    final light = _lightBackdrop(c);
    final ink = light ? const Color(0xFF111925) : PhlioColors.textPrimary;
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Stack(fit: StackFit.expand, children: [
        AvatarStageView(config: c, framing: t.framing, pose: pose, prefetch: t.option, emote: _emote),
        Positioned(
          left: 16,
          top: 14,
          child: IgnorePointer(
            child: Text('Drag to turn · pinch to zoom',
                style: TextStyle(color: ink.withValues(alpha: .6), fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ),
        Positioned(
          right: 10,
          top: 8,
          child: _RoundButton(icon: Icons.shuffle_rounded, label: 'Shuffle', light: light, onTap: _shuffle),
        ),
        // HD avatars play their body animations; the kit has its poses.
        if (isHd(c))
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: hdEmotes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final e = hdEmotes[i];
                return _EmoteChip(
                  icon: _emoteIcons[e] ?? Icons.play_arrow_rounded,
                  label: hdLabel('emote', e),
                  light: light,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _emote = AvatarEmote(e));
                  },
                );
              },
            ),
          ),
        if (!isHd(c))
        Positioned(
          left: 10,
          right: 10,
          bottom: 12,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final p in AvatarPose.values) ...[
                _PoseChip(
                  pose: p,
                  selected: p == pose,
                  light: light,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => pose = p);
                  },
                ),
                if (p != AvatarPose.values.last) const SizedBox(width: 6),
              ],
            ]),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white.withValues(alpha: .07)),
              borderRadius: BorderRadius.circular(28),
            ),
          ),
        ),
      ]),
    );
  }

  bool _lightBackdrop(AvatarConfig c) {
    final wall = avatarBackdrops[c.s('background')]?.$1;
    return wall != null && wall.computeLuminance() > .4;
  }

  Widget _panel(AvatarConfig c, _Tab t, List<_Tab> tabs) => DecoratedBox(
        decoration: const BoxDecoration(
          color: PhlioColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(children: [
          SizedBox(
            height: 52,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
              itemCount: tabs.length,
              itemBuilder: (_, i) => _TabLabel(
                label: tabs[i].label,
                selected: tabs[i] == t,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => tab = i);
                },
              ),
            ),
          ),
          const Divider(height: 1, thickness: 1, color: PhlioColors.border),
          Expanded(child: KeyedSubtree(key: ValueKey(tab), child: _options(c, t))),
        ]),
      );

  Widget _options(AvatarConfig c, _Tab t) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final option = t.option;
    final options = option == null
        ? const <String>[]
        : option.startsWith('hd_')
            ? hdOptionsFor(c.s('hd_base'), option)
            : (avatarOptions[option] ?? const <String>[]);
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        sliver: SliverList.list(children: [
          for (final (key, label, palette) in t.colors) ...[
            _SectionLabel(label),
            const SizedBox(height: 10),
            SizedBox(
              height: 42,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: palette.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) => _Swatch(
                  color: palette[i],
                  selected: c.s(key).toUpperCase() == hexOf(palette[i]),
                  onTap: () => _set(key, hexOf(palette[i])),
                ),
              ),
            ),
            const SizedBox(height: 18),
          ],
          if (t.label == 'Skin') ...[
            const _SectionLabel('Details'),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              _Toggle(label: 'Blush', on: c.flag('blush'), onTap: () => _set('blush', !c.flag('blush'))),
            ]),
          ],
          if (options.isNotEmpty && t.colors.isNotEmpty) ...[
            const _SectionLabel('Style'),
            const SizedBox(height: 10),
          ],
        ]),
      ),
      if (options.isNotEmpty)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 20 + bottom),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: .82,
            ),
            itemCount: options.length,
            itemBuilder: (_, i) {
              final value = options[i];
              return _OptionTile(
                label: _label(t.option!, value),
                selected: c.s(t.option!) == value,
                onTap: () => _set(t.option!, value),
                child: t.option == 'background'
                    ? _BackdropPreview(value)
                    : Image.asset(
                        hdThumb(c.s('hd_base'), t.option!, value),
                        cacheWidth: 192,
                        gaplessPlayback: true,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported_outlined, color: PhlioColors.textMuted),
                      ),
              );
            },
          ),
        ),
    ]);
  }
}

// ------------------------------------------------------------------ pieces

class _TabLabel extends StatelessWidget {
  const _TabLabel({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(label,
                style: TextStyle(
                  color: selected ? PhlioColors.textPrimary : PhlioColors.textMuted,
                  fontSize: 14.5,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                )),
            const SizedBox(height: 8),
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 2.5,
              width: selected ? 22 : 0,
              decoration: BoxDecoration(color: PhlioColors.brandViolet, borderRadius: BorderRadius.circular(2)),
            ),
          ]),
        ),
      );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text.toUpperCase(),
      style: const TextStyle(color: PhlioColors.textMuted, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1.1));
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.selected, required this.onTap});
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: 'Colour ${hexOf(color)}',
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 42,
            height: 42,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: selected ? PhlioColors.textPrimary : Colors.transparent, width: 2),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: .08)),
              ),
            ),
          ),
        ),
      );
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: on ? PhlioColors.textPrimary : PhlioColors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(on ? Icons.check_rounded : Icons.add_rounded,
                size: 16, color: on ? PhlioColors.background : PhlioColors.textSecondary),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(color: on ? PhlioColors.background : PhlioColors.textSecondary, fontWeight: FontWeight.w700)),
          ]),
        ),
      );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.label, required this.selected, required this.onTap, required this.child});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              color: PhlioColors.surfaceInput,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: selected ? PhlioColors.brandViolet : PhlioColors.surfaceInput, width: 2),
            ),
            child: Column(children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                  child: Center(child: child),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 9),
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? PhlioColors.textPrimary : PhlioColors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    )),
              ),
            ]),
          ),
        ),
      );
}

/// A backdrop option: its wall and plinth colours.
class _BackdropPreview extends StatelessWidget {
  const _BackdropPreview(this.value);
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = avatarBackdrops[value];
    return AspectRatio(
      aspectRatio: 1,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(children: [
          Positioned.fill(child: ColoredBox(color: colors?.$1 ?? PhlioColors.background)),
          if (colors != null)
            Positioned(
              left: 18,
              right: 18,
              bottom: 14,
              height: 12,
              child: DecoratedBox(
                  decoration: BoxDecoration(color: colors.$2, borderRadius: const BorderRadius.all(Radius.elliptical(60, 6)))),
            )
          else
            const Center(child: Icon(Icons.block_rounded, color: PhlioColors.textMuted, size: 26)),
        ]),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, required this.light, required this.onTap});
  final IconData icon;
  final String label;
  final bool light;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: label,
        child: Material(
          color: light ? Colors.white.withValues(alpha: .7) : PhlioColors.surface.withValues(alpha: .85),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 42,
              height: 42,
              child: Icon(icon, size: 20, color: light ? const Color(0xFF111925) : PhlioColors.textPrimary),
            ),
          ),
        ),
      );
}

/// Plays one HD emote; lights up while pressed.
class _EmoteChip extends StatelessWidget {
  const _EmoteChip({required this.icon, required this.label, required this.light, required this.onTap});
  final IconData icon;
  final String label;
  final bool light;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = light ? Colors.white.withValues(alpha: .7) : PhlioColors.surface.withValues(alpha: .85);
    final fg = light ? const Color(0xFF111925) : PhlioColors.textSecondary;
    return Semantics(
      button: true,
      label: 'Play $label',
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 15, color: fg),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _PoseChip extends StatelessWidget {
  const _PoseChip({required this.pose, required this.selected, required this.light, required this.onTap});
  final AvatarPose pose;
  final bool selected, light;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final idleBg = light ? Colors.white.withValues(alpha: .7) : PhlioColors.surface.withValues(alpha: .85);
    final idleFg = light ? const Color(0xFF111925) : PhlioColors.textSecondary;
    final onBg = light ? const Color(0xFF111925) : PhlioColors.textPrimary;
    final onFg = light ? PhlioColors.textPrimary : PhlioColors.background;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(color: selected ? onBg : idleBg, borderRadius: BorderRadius.circular(12)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(pose.icon, size: 15, color: selected ? onFg : idleFg),
            const SizedBox(width: 5),
            Text(pose.label, style: TextStyle(color: selected ? onFg : idleFg, fontSize: 12.5, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }
}
