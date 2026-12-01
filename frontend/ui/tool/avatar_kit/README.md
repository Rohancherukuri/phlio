# Phlio avatar kit

The 3D avatar parts in `assets/avatar/` (and their thumbnails) are generated
from code here. Shapes are signed-distance functions (`sdf.py`) meshed with
marching cubes, smoothed, decimated, and given exact normals from the field,
so they come out soft and clean. Nothing is taken from other projects.

```
python build_all.py ../../assets/avatar            # everything (~2 min)
python build_all.py ../../assets/avatar hair top   # some categories
```

Needs `numpy scipy scikit-image trimesh fast-simplification pygltflib`.

## How parts fit together

* Units: about 1 unit tall, Y up, +Z forward, feet at 0 (`rig.py`).
* Each GLB has nodes named after rig joints. A node's translation is its pivot
  and its vertices are relative to it:
  `rig:legs`, `rig:torso`, `rig:armL`, `rig:armR` (shoulders), `rig:head`
  (neck; everything on it is grown by `HEAD_SCALE` for the chibi look), and
  `rig:eyeL` / `rig:eyeR` inside the head (blinking).
* Materials are named after colour slots (`skin`, `hair`, `cloth`, `accent`,
  `pants`, `shoe`, `sole`, `ink`, `iris`, `eye_white`, `shine`, `mouth`,
  `teeth`, `tongue`, `blush`, `metal`, `frame`, `lens`); the app swaps them
  for its own materials and recolours them from the avatar config.
* Option lists must match `lib/shared/avatar/avatar_kit.dart` and the
  backend's `app/api/v1/avatars.py`.

Thumbnails were rendered with three.js from these GLBs (one per option, on the
default avatar).
