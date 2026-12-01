"""Glasses, hats and earrings."""
import numpy as np
from sdf import *
from rig import *
import body as B
import hair_parts as H
from export import Part

HP = HEAD_PIVOT
GLASSES = ['none', 'round', 'square', 'sun', 'aviator']
HATS = ['none', 'cap', 'beanie', 'bucket', 'headphones', 'crown']
EARRINGS = ['none', 'studs', 'hoops']


def _frame_ring(c, rx, ry, r, square=False):
    """A rim around (rx, ry), lying in the plane facing +z."""
    if square:
        outer = box(c, [rx + r, ry + r, r * 1.2], r=min(rx, ry) * 0.35)
        inner = box(c, [rx - r, ry - r, r * 3], r=min(rx, ry) * 0.25)
        return subtract(outer, inner)

    def f(p):
        q = p - c
        e = np.hypot(q[:, 0] / rx, q[:, 1] / ry)
        d_ring = (e - 1.0) * min(rx, ry)
        return np.hypot(d_ring, q[:, 2]) - r
    return f


def glasses_part(kind):
    p = Part()
    p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
    if kind == 'none':
        return p
    z_eye = B.on_face(EYE_X, EYE_Y)[2]
    zf = z_eye + 0.030
    rims, lenses = [], []
    for sx in (-1, 1):
        c = np.array([sx * EYE_X, EYE_Y, zf])
        if kind == 'round':
            rx = ry = 0.044
        elif kind == 'aviator':
            rx, ry = 0.050, 0.044
            c = c + [0, -0.006, 0]
        else:
            rx, ry = 0.050, 0.038
        sq = kind in ('square', 'sun')
        rims.append(_frame_ring(c, rx, ry, 0.0062 if kind != 'sun' else 0.0085, square=sq))
        lens = intersect(box(c, [rx + 0.002, ry + 0.002, 0.0025], r=min(rx, ry) * (0.35 if sq else 0.99)), plane([0, 0, 1], zf + 0.002))
        lenses.append(lens)
        # temple arm to the ear
        ear = np.array([sx * (EAR[0] + 0.004), EAR[1] + 0.022, EAR[2] + 0.005])
        rims.append(round_cone(c + [sx * rx, 0.006, -0.004], ear, 0.0055, 0.005))
    bridge = round_cone([-EYE_X + 0.040, EYE_Y + 0.008, zf + 0.002], [EYE_X - 0.040, EYE_Y + 0.008, zf + 0.002], 0.0055, 0.0055)
    frame = union(*rims, bridge, k=0.004)
    box_ = ([-0.24, 0.70, -0.08], [0.24, 0.88, 0.25])
    p.add('rig:head', 'frame' if kind != 'aviator' else 'metal', mesh(frame, *box_, 0.0022, 5000, smooth=2), HP)
    p.add('rig:head', 'lens' if kind != 'sun' else 'frame', mesh(union(*lenses), *box_, 0.0022, 1200, smooth=1), HP)
    return p


def hat_part(kind):
    p = Part()
    p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
    if kind == 'none':
        return p
    env = H.ENV
    box_ = ([-0.32, 0.70, -0.32], [0.32, 1.20, 0.40])
    if kind == 'cap':
        dome = intersect(offset(env, 0.030), H.hairline(front=0.885, side=0.815, back=0.80), k=0.01)
        dome = subtract(dome, offset(env, 0.010))
        brim = intersect(ellipsoid([0, 0.888, 0.19], [0.15, 0.015, 0.13]), plane([0, 0, -1], -0.10))
        button = sphere([0, 1.035, -0.012], 0.014)
        p.add('rig:head', 'accent', mesh(union(dome, brim, button, k=0.01), *box_, 0.0035, 7000), HP)
    elif kind == 'beanie':
        line = dict(front=0.875, side=0.80, back=0.78)
        dome = subtract(intersect(offset(env, 0.030), H.hairline(**line), k=0.01), offset(env, 0.010))
        fold = subtract(intersect(offset(env, 0.042), H.hairline(**line), plane([0, 1, 0], 0.925), k=0.008), offset(env, 0.010))
        pom = sphere([0, 1.06, -0.02], 0.040)
        p.add('rig:head', 'accent', mesh(union(dome, fold, k=0.006), *box_, 0.0035, 7000), HP)
        p.add('rig:head', 'cloth', mesh(pom, *box_, 0.003, 1500), HP)
    elif kind == 'bucket':
        crown = subtract(intersect(offset(env, 0.032), H.hairline(front=0.87, side=0.82, back=0.80), k=0.01), offset(env, 0.010))
        brim = subtract(intersect(round_cone([0, 0.885, -0.01], [0, 0.815, -0.01], 0.21, 0.27), plane([0, -1, 0], -0.84), plane([0, 1, 0], 0.89), k=0.01),
                        round_cone([0, 0.91, -0.01], [0, 0.79, -0.01], 0.19, 0.25), k=0.006)
        p.add('rig:head', 'accent', mesh(union(crown, brim, k=0.012), *box_, 0.0035, 7000), HP)
    elif kind == 'headphones':
        band = intersect(torus([0, 0.80, -0.01], 0.230, 0.013, axis='z'), plane([0, -1, 0], -0.80))
        cups = union(*[rotate(cylinder_y([sx * 0.215, EAR[1] + 0.012, -0.01], 0.050, 0.020), 'z', np.pi / 2, [sx * 0.215, EAR[1] + 0.012, -0.01]) for sx in (-1, 1)])
        pads = union(*[rotate(cylinder_y([sx * 0.196, EAR[1] + 0.012, -0.01], 0.042, 0.010), 'z', np.pi / 2, [sx * 0.196, EAR[1] + 0.012, -0.01]) for sx in (-1, 1)])
        p.add('rig:head', 'frame', mesh(union(band, cups, k=0.012), *box_, 0.003, 5000), HP)
        p.add('rig:head', 'accent', mesh(pads, *box_, 0.003, 2000), HP)
    elif kind == 'crown':
        c0 = np.array([0, 1.015, -0.015])
        ring = subtract(cylinder_y(c0, 0.105, 0.026), cylinder_y(c0, 0.090, 0.04))
        spikes = [round_cone(c0 + [np.sin(a) * 0.098, 0.02, np.cos(a) * 0.098], c0 + [np.sin(a) * 0.104, 0.085, np.cos(a) * 0.104], 0.020, 0.004)
                  for a in np.linspace(0, 2 * np.pi, 7, endpoint=False)]
        gems = [sphere(c0 + [np.sin(a) * 0.106, 0.0, np.cos(a) * 0.106], 0.010) for a in np.linspace(0, 2 * np.pi, 7, endpoint=False)]
        p.add('rig:head', 'metal', mesh(union(ring, *spikes, k=0.006), *box_, 0.0025, 6000), HP)
        p.add('rig:head', 'accent', mesh(union(*gems), *box_, 0.0025, 1500), HP)
    return p


def earrings_part(kind):
    p = Part()
    p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
    if kind == 'none':
        return p
    shapes = []
    for sx in (-1, 1):
        lobe = np.array([sx * (EAR[0] + 0.014), EAR[1] - 0.050, EAR[2] + 0.006])
        if kind == 'studs':
            shapes.append(sphere(lobe + [sx * 0.004, 0, 0], 0.010))
        else:
            shapes.append(torus(lobe + [sx * 0.004, -0.026, 0], 0.024, 0.0045, axis='x'))
    p.add('rig:head', 'metal', mesh(union(*shapes), [-0.26, 0.64, -0.08], [0.26, 0.76, 0.06], 0.0016, 2000, smooth=1), HP)
    return p
