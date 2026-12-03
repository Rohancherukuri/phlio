# HD avatars (kit 3)

Two semi-realistic bases, female and male, built in Blender with MPFB
(MakeHuman). The assets come from `makehuman_system_assets`, which is CC0.
MPFB itself is GPL and is only used here as a tool; it isn't shipped.
The app renders the parts with flutter_scene (`lib/shared/avatar/avatar_hd.dart`).

## Rebuild

In Blender 5.x with MPFB and the asset pack, run each stage for each base:

```python
for sex in ('female', 'male'):
    for stage in ('base', 'garments', 'body', 'hair', 'brows', 'eyes'):
        PHLIO_STAGE, PHLIO_SEX = stage, sex
        exec(open(r'<repo>/frontend/ui/tool/avatar_hd/export_hd.py').read())
```

Run `garments` before `body`: it records which skin each garment hides.
Then shrink the textures:

```
python tool/avatar_hd/shrink_glb.py assets/avatar_hd
```

That takes the parts from about 40 MB to 18 MB.

The option thumbnails in `assets/avatar_hd/thumbs/` are 192 px WebP renders
of each part on its base. Re-render them if parts change.

## What the app gets

Each base has its own folder, `assets/avatar_hd/<base>/`. Everything is baked
in the relaxed A-pose; there's no rig yet, so there are no poses.

- `body.glb` — the skin, split into `chunk_N` nodes, plus the lashes.
  `manifest.json` lists the garments that hide each chunk, so skin never
  pokes through clothes.
- Parts — `eyes_*`, `brows_*`, `hair_*`, `top_*`, `bottom_*`, `shoes_*` and
  `hat_*`. Every garment fits both bases.
- Materials — each is named after its tint slot: `skin`, `hair`, `brow`,
  `lash`, `eye`, `cloth`, `pants`, `shoe` or `hat`. Their textures are
  normalised (skin by its average colour; hair, brows and clothes as
  greyscale), so one `baseColorFactor` sets skin tone, hair colour or
  clothing colour.

## Left out on purpose

- Shirts printed with the MakeHuman logo use their fold (AO) map instead.
- `shoes05` and `shoes06` look like real sports-brand sneakers.
- The one-piece `male_casualsuit01`.
- The work-suit shirt.
