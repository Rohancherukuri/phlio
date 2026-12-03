# HD avatars (kit 3)

Two semi-realistic bases, female and male, built in Blender with MPFB
(MakeHuman). The MakeHuman assets come from `makehuman_system_assets`, which
is CC0. MPFB itself is GPL and is only used here as a tool; it isn't shipped.
Phlio's own garments, makeup, earrings, facial hair and the emotes are made
by the scripts in this folder. The app renders the parts with flutter_scene
(`lib/shared/avatar/avatar_hd.dart`, `avatar_scene.dart`).

## Files

- `build_avatars.py` — the two looks (MPFB targets, skin, tints), the relaxed
  rest pose, shared helpers.
- `export_hd.py` — the export, run stage by stage inside Blender.
- `garments_new.py` — Phlio's own clothes (cloth-simulated on the body),
  fabric textures, makeup decals, earrings and shell facial hair.
- `emotes.py` — the idle loop and the ten emotes, keyed on the
  `game_engine` rig (IK for the hands where they must meet a target).
- `shrink_glb.py` — recompresses the textures inside the GLBs.

## Rebuild

In Blender 5.x with MPFB and the asset pack, run each stage for each base:

```python
for sex in ('female', 'male'):
    for stage in ('base', 'rig', 'garments', 'custom', 'face', 'body', 'hair', 'brows', 'eyes'):
        PHLIO_STAGE, PHLIO_SEX = stage, sex
        exec(open(r'<repo>/frontend/ui/tool/avatar_hd/export_hd.py').read())
```

- `rig` exports `rig.glb` (skeleton and clips) and adds the rig every part
  is skinned to. Run it first.
- `garments` (MakeHuman clothes) and `custom` (Phlio's clothes) record which
  skin each garment hides, so run them before `body`. `PHLIO_ONLY_ITEMS =
  ['hoodie', …]` limits `custom` to some items.
- `face` makes the makeup looks and earrings (female) or facial hair (male).

Then shrink the textures of the files you just exported (only once per
export — shrinking twice recompresses again):

```
python tool/avatar_hd/shrink_glb.py assets/avatar_hd            # everything
python tool/avatar_hd/shrink_glb.py assets/avatar_hd/male/body.glb  # one file
```

The option thumbnails in `assets/avatar_hd/thumbs/` are 192 px WebP renders
of each part on its base (`<base>_<category>_<value>.webp`). Re-render them
if parts change.

## What the app gets

Each base has its own folder, `assets/avatar_hd/<base>/`. Every part is a
skinned mesh on the same 53-bone skeleton, in the relaxed rest pose.

- `rig.glb` — the skeleton and its animations: a looping `idle` and the
  emotes `wave`, `clap`, `cheer`, `thumbs_up`, `shrug`, `dance`, `bow`,
  `salute`, `heart_hands`, `laugh` (body only; the face stays neutral). The
  app binds each part's joints to this rig's nodes by name and plays the
  clips there; an emote fades in over the idle and back out.
- `body.glb` — the skin, split into `chunk_N` nodes, plus the lashes.
  `manifest.json` lists the garments that hide each chunk, so skin never
  pokes through clothes, and the emotes' lengths.
- Parts — `eyes_*`, `brows_*`, `hair_*`, `top_*`, `bottom_*`, `shoes_*`,
  `hat_*`; `makeup_*` and `earrings_*` on the female base; `facial_*` on the
  male base. `manifest.json` lists `female_only`, `male_only` and `dresses`
  (tops worn without bottoms); the app keeps the same lists.
- Materials — each is named after its tint slot: `skin`, `hair`, `brow`,
  `lash`, `eye`, `cloth`, `pants`, `shoe`, `sole`, `hat`, `lipstick`,
  `blush`, `shadow`, `liner`, `beard` or `metal`. Their textures are
  normalised (skin by its average colour; hair, brows, beards and clothes as
  greyscale), so one `baseColorFactor` sets each colour.

## Phlio's garments

Tops: oversized tee, hoodie, bomber, denim jacket, slip dress (female).
Bottoms: baggy jeans, wide trousers, cargo trousers, joggers, pleated skirt
(female). Shoes: chunky sneakers, court sneakers. Each is shaped from the
body, pushed out over a convex envelope where it should hang loose, draped
with Blender's cloth simulation, trimmed to level hems and kept a few
millimetres off the skin (more over a waistband), then weighted from the
body. Fabrics (denim, twill, jersey, fleece, nylon, satin…) are generated
textures, tinted in the app.

## Left out on purpose

- Shirts printed with the MakeHuman logo use their fold (AO) map instead.
- `shoes05` and `shoes06` look like real sports-brand sneakers.
- The one-piece `male_casualsuit01`.
- The work-suit shirt.
- Heels, and facial expressions for the emotes.
