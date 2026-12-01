"""Hair and facial hair: chunky clumps with pointed tips, built on an
envelope around every head shape so each style fits each head."""
import numpy as np
from sdf import *
from rig import *
import body as B
from export import Part

HP = HEAD_PIVOT
# Union of all head shapes: hair sits on the largest of them.
ENV = union(*[B.head(k) for k in B.HEADS])
C = HEAD_C + [0, 0.02, -0.01]

HAIRS = ['none', 'spiky', 'crop', 'fringe', 'bob', 'long', 'ponytail', 'buns', 'curly', 'mohawk']


def on_env(direction, lift=0.0):
    """Point on the envelope along `direction` from the head centre."""
    d = np.asarray(direction, float)
    d /= np.linalg.norm(d)
    ts = np.linspace(0.05, 0.40, 300)
    P = C + ts[:, None] * d
    v = ENV(P)
    i = np.argmax(v > 0)
    return C + ts[i] * d + d * lift


def hairline(front=0.885, side=0.80, back=0.70):
    """Inside (<0) above the hairline: high at the forehead, lower at the
    sides (above the ears) and the nape."""
    def f(p):
        x, y, z = p[:, 0] - C[0], p[:, 1], p[:, 2] - C[2]
        ang = np.arctan2(np.abs(x), z)  # 0 front, pi/2 side, pi back
        t = ang / np.pi
        line = np.where(t < 0.5, front + (side - front) * _s(t / 0.5), side + (back - side) * _s((t - 0.5) / 0.5))
        return (line - y) * 0.6
    return f


def _s(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def cap(thickness, **line):
    outer = offset(ENV, thickness)
    return subtract(intersect(outer, hairline(**line), k=0.01), ENV)


def lock(direction, length, droop, r, curl=0.0, lift=-0.01, side=None):
    """A clump from the scalp: out along `direction`, falling by `droop`,
    tapering to a point."""
    root = on_env(direction, lift)
    d = np.asarray(direction, float)
    d /= np.linalg.norm(d)
    down = np.array([0, -1.0, 0])
    s = np.array(side if side is not None else [0, 0, 0], float)
    p1 = root + d * length * 0.45 + down * droop * 0.25 + s * curl * 0.5
    p2 = root + d * length * 0.80 + down * droop * 0.70 + s * curl
    tip = root + d * length + down * droop + s * curl * 1.3
    return tube([root, p1, p2, tip], [r, r * 0.85, r * 0.55, 0.0035], k=0.012)


def _slerp(a, b, t):
    a = a / np.linalg.norm(a)
    b = b / np.linalg.norm(b)
    om = np.arccos(np.clip(a @ b, -1, 1))
    if om < 1e-6:
        return a
    return (np.sin((1 - t) * om) * a + np.sin(t * om) * b) / np.sin(om)


def blade(d0, d1, over=0.25, lift=0.012, flare=0.030, width=0.026, n=9):
    """A lock that lies on the scalp from direction d0 to d1, then carries on
    past d1 by `over`, lifting off by `flare`, and tapers to a point."""
    d0, d1 = np.asarray(d0, float), np.asarray(d1, float)
    pts, rad = [], []
    for i in range(n):
        t = i / (n - 1) * (1 + over)
        d = _slerp(d0, d1, t) if t <= 1 else _slerp(d0, d1, 1.0) + (_slerp(d0, d1, 1.0) - _slerp(d0, d1, 0.94)) * (t - 1) / 0.06
        h = lift + flare * max(0.0, (t - 0.55) / (0.45 + over)) ** 1.6
        pts.append(on_env(d, h))
        u = t / (1 + over)
        rad.append(max(0.003, width * (0.55 + 1.2 * u) * (1 - u) ** 0.9 + 0.003 * (1 - u)))
    rad[0] = width * 0.6
    return tube(pts, rad, k=0.006)


def dir_at(az, el):
    """Direction from azimuth (0 = front, +x = right) and elevation."""
    return np.array([np.sin(az) * np.cos(el), np.sin(el), np.cos(az) * np.cos(el)])


def ring_dirs(n, elev, start=0.0, span=2 * np.pi, jitter=0.0, seed=1):
    rng = np.random.default_rng(seed)
    out = []
    for i in range(n):
        a = start + span * (i + 0.5) / n + rng.uniform(-jitter, jitter)
        e = elev + rng.uniform(-jitter, jitter) * 0.5
        out.append(np.array([np.sin(a) * np.cos(e), np.sin(e), np.cos(a) * np.cos(e)]))
    return out


def hair_shape(kind):
    if kind == 'crop':
        base = cap(0.017, front=0.895, side=0.79, back=0.70)
        crown = dir_at(np.pi, 1.3)
        fr = [blade(crown, dir_at(x, 0.62), over=0.12, flare=0.012, width=0.026) for x in np.linspace(-0.55, 0.55, 6)]
        return union(base, *fr, k=0.010)
    if kind == 'spiky':
        # Leaf-shaped clumps from the crown falling all round, bangs over the
        # forehead: the shaggy look.
        base = cap(0.022, front=0.90, side=0.80, back=0.72)
        crown = dir_at(np.pi, 1.05)
        locks = []
        rng = np.random.default_rng(8)
        for i, az in enumerate(np.linspace(-np.pi, np.pi, 22, endpoint=False)):
            if abs(az) < 0.75:
                continue  # the face: bangs below
            el = -0.15 + rng.uniform(-0.08, 0.08)
            start = dir_at(az * 0.6 + np.pi * 0.4 * np.sign(az), 0.95)
            locks.append(blade(start, dir_at(az + rng.uniform(-0.08, 0.08), el), over=0.30, flare=0.040, width=0.036))
        for x in np.linspace(-0.58, 0.58, 5):
            locks.append(blade(dir_at(x * 0.5, 1.15), dir_at(x, 0.42 + 0.12 * abs(x)), over=0.28, flare=0.030, width=0.036))
        for az in np.linspace(-np.pi, np.pi, 6, endpoint=False):
            locks.append(blade(dir_at(az, 1.40), dir_at(az + 0.4, 0.80), over=0.30, flare=0.05, width=0.034))
        return union(base, *locks, k=0.008)
    if kind == 'fringe':
        base = cap(0.022, front=0.90, side=0.79, back=0.71)
        sweep = [lock(np.array([-0.6 + 0.25 * i, 0.75, 0.75]), 0.12, 0.07, 0.030, curl=0.06, side=[1, 0, 0]) for i in range(6)]
        back = [lock(d, 0.06, 0.04, 0.03) for d in ring_dirs(9, 0.2, 1.2, 3.9, 0.08, 7)]
        return union(base, *sweep, *back, k=0.014)
    if kind == 'bob':
        vol = intersect(offset(ENV, 0.034), plane([0, -1, 0], -0.700))
        face_window = box([0, 0.77, 0.20], [0.150, 0.098, 0.12], r=0.06)
        bangs = intersect(offset(ENV, 0.030), plane([0, -1, 0], -0.862))
        shape = union(subtract(vol, face_window, k=0.02), bangs, k=0.01)
        return subtract(shape, offset(ENV, 0.002))
    if kind == 'long':
        bob = hair_shape('bob')
        back = union(ellipsoid([0, 0.58, -0.13], [0.165, 0.20, 0.07]),
                     ellipsoid([0, 0.70, -0.12], [0.19, 0.12, 0.09]), k=0.06)
        tips = [lock(np.array([x, -1.0, -0.6]), 0.05, 0.05, 0.03) for x in (-0.3, 0, 0.3)]
        return union(bob, subtract(back, offset(ENV, 0.004)), k=0.04)
    if kind == 'ponytail':
        base = cap(0.017, front=0.905, side=0.80, back=0.70)
        tie = torus([0, 0.86, -0.205], 0.024, 0.010, axis='z')
        tail = tube([np.array([0, 0.87, -0.205]), np.array([0, 0.84, -0.27]), np.array([0, 0.73, -0.29]),
                     np.array([0, 0.62, -0.26])], [0.034, 0.040, 0.030, 0.004], k=0.02)
        return union(base, tail, tie, k=0.012)
    if kind == 'buns':
        base = cap(0.017, front=0.905, side=0.80, back=0.72)
        buns = [sphere([sx * 0.118, 0.985, -0.030], 0.066) for sx in (-1, 1)]
        return union(base, *buns, k=0.03)
    if kind == 'curly':
        rng = np.random.default_rng(11)
        balls = []
        for i in range(70):
            d = rng.normal(size=3)
            d[1] = abs(d[1]) * 1.4 + 0.15
            d /= np.linalg.norm(d)
            if d[2] > 0.55 and d[1] < 0.55:
                continue  # keep the face clear
            balls.append(sphere(on_env(d, 0.018), rng.uniform(0.030, 0.042)))
        return subtract(union(*balls, k=0.012), offset(ENV, 0.0))
    if kind == 'mohawk':
        # A crest from the forehead over the crown to the nape, standing up.
        crest = [lock(np.array([0, np.sin(a), np.cos(a)]), 0.085 + 0.03 * np.sin(a), -0.012, 0.028) for a in np.linspace(0.55, 2.75, 10)]
        strip = intersect(cap(0.012, front=0.9, side=0.95, back=0.70), box([0, 0.9, 0], [0.035, 0.2, 0.3], r=0.02))
        return union(strip, *crest, k=0.015)
    raise ValueError(kind)


def hair_part(kind):
    p = Part()
    if kind == 'none':
        p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
        return p
    f = hair_shape(kind)
    p.add('rig:head', 'hair', mesh(f, [-0.30, 0.40, -0.36], [0.30, 1.12, 0.30], 0.0034, target=11000, smooth=6), HP)
    return p


# ---------------------------------------------------------------- facial hair

BEARDS = ['none', 'moustache', 'goatee', 'full', 'chinstrap', 'stubble']


def beard_shape(kind):
    my = MOUTH_Y
    jaw = B.head('oval')
    below = lambda y0: plane([0, 1, 0], y0)  # inside below y0
    mouth_hole = box([0, my - 0.004, 0.2], [0.060, 0.022, 0.1], r=0.02)
    if kind == 'moustache':
        return union(*[round_cone(B.on_face(sx * 0.010, my + 0.026, -0.004), B.on_face(sx * 0.060, my + 0.004, -0.002), 0.017, 0.007) for sx in (-1, 1)], k=0.01)
    if kind == 'goatee':
        chin = intersect(shell(jaw, 0.014, 0.022), below(my - 0.018), box([0, my - 0.06, 0.15], [0.05, 0.06, 0.1], r=0.03))
        return union(chin, beard_shape('moustache'), k=0.012)
    if kind == 'full':
        sh = intersect(shell(jaw, 0.016, 0.026), below(0.745), plane([0, 0, -1], 0.02))
        return union(subtract(sh, mouth_hole, k=0.01), beard_shape('moustache'), k=0.01)
    if kind == 'chinstrap':
        band = intersect(shell(jaw, 0.010, 0.016), below(0.70), plane([0, 0, -1], 0.02))
        return subtract(band, plane([0, 1, 0], 0.64), k=0.0)
    if kind == 'stubble':
        sh = intersect(shell(jaw, 0.004, 0.006), below(0.735), plane([0, 0, -1], 0.03))
        return subtract(sh, mouth_hole, k=0.01)
    raise ValueError(kind)


def beard_part(kind):
    p = Part()
    if kind == 'none':
        p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
        return p
    f = beard_shape(kind)
    p.add('rig:head', 'hair', mesh(f, [-0.22, 0.56, -0.10], [0.22, 0.78, 0.25], 0.0028, target=4000, smooth=3), HP)
    return p
