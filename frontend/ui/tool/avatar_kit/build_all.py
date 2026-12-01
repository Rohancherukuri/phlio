"""Builds the whole Phlio avatar kit.

    python build_all.py <out_dir> [category ...]

Writes one GLB per option (out_dir/<category>_<option>.glb) and prints the
option lists. Everything is generated from code (signed-distance shapes),
so the kit is Phlio's own and can be regenerated or extended.
"""
import os
import sys
import time
import warnings

warnings.filterwarnings('ignore')
import body as BODY
import face_parts as F
import hair_parts as H
import clothes as C
import accessories as A
import build_body as BB

CATEGORIES = {
    'head': (BODY.HEADS, lambda k: BB.head_only(k)),
    'eyes': (F.EYES, F.eyes_part),
    'brows': (F.BROWS, F.brows_part),
    'nose': (F.NOSES, F.nose_part),
    'mouth': (F.MOUTHS, F.mouth_part),
    'hair': ([h for h in H.HAIRS if h != 'none'], H.hair_part),
    'beard': ([b for b in H.BEARDS if b != 'none'], H.beard_part),
    'top': (C.TOPS, C.top_part),
    'bottom': (C.BOTTOMS, C.bottom_part),
    'shoes': (C.SHOES, C.shoe_part),
    'glasses': ([g for g in A.GLASSES if g != 'none'], A.glasses_part),
    'hat': ([h for h in A.HATS if h != 'none'], A.hat_part),
    'earrings': ([e for e in A.EARRINGS if e != 'none'], A.earrings_part),
}


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    only = set(sys.argv[2:])
    if not only or 'body' in only:
        BB.body_part(out)
        F.blush_part().save(f'{out}/blush.glb')
    for cat, (options, build) in CATEGORIES.items():
        if only and cat not in only:
            continue
        for o in options:
            t = time.time()
            build(o).save(f'{out}/{cat}_{o}.glb')
            print(f'{cat}_{o}', round(time.time() - t, 1), flush=True)


if __name__ == '__main__':
    main()
