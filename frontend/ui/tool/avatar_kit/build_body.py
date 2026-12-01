import sys, time
import numpy as np
from sdf import *
from rig import *
import body as B
from export import Part

OUT = sys.argv[1] if len(sys.argv) > 1 else 'out'


def body_part(out=None):
    out = out or OUT
    p = Part()
    t = time.time()
    p.add('rig:legs', 'skin', mesh(B.legs(), [-0.17, -0.01, -0.08], [0.17, 0.33, 0.14], 0.005, target=4000), [0, 0, 0])
    p.add('rig:torso', 'skin', mesh(B.torso(), [-0.20, 0.24, -0.15], [0.20, 0.66, 0.16], 0.005, target=4000), [0, 0, 0])
    for sx, name, piv in ((-1, 'rig:armL', ARM_L), (1, 'rig:armR', ARM_R)):
        f = union(B.arm(sx), B.hand(sx), k=0.015)
        lo = [min(sx * 0.09, sx * 0.31), 0.14, -0.08]
        hi = [max(sx * 0.09, sx * 0.31), 0.58, 0.12]
        p.add(name, 'skin', mesh(f, lo, hi, 0.0035, target=3500), piv)
    p.save(f'{out}/body.glb')
    print('body', time.time() - t)


def head_only(kind):
    p = Part()
    f = B.head_with_ears(kind)
    p.add('rig:head', 'skin', mesh(f, [-0.25, 0.55, -0.22], [0.25, 1.04, 0.22], 0.004, target=7000), HEAD_PIVOT)
    return p


def head_part(kind):
    head_only(kind).save(f'{OUT}/head_{kind}.glb')


if __name__ == '__main__':
    import os
    os.makedirs(OUT, exist_ok=True)
    body_part()
    for k in B.HEADS:
        head_part(k)
        print('head', k)
