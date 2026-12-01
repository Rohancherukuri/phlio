"""The body (skin) and the head shapes, as SDFs, plus helpers that put
things on the face."""
import numpy as np
from sdf import *
from rig import *


def torso():
    belly = ellipsoid([0, 0.405, 0.008], [0.168, 0.150, 0.128])
    chest = ellipsoid([0, 0.492, 0.0], [0.150, 0.075, 0.112])
    hips = ellipsoid([0, 0.320, 0.0], [0.150, 0.060, 0.112])
    neck = round_cone([0, 0.520, -0.008], [0, 0.640, -0.010], 0.056, 0.050)
    return union(belly, chest, hips, neck, k=0.05)


def shoulder_ball(sx):
    return sphere([sx * 0.148, 0.505, 0.0], 0.058)


def arm(sx):
    a = arm_path(sx)
    upper = round_cone(a[0], a[1], 0.054, 0.046)
    fore = round_cone(a[1], a[2], 0.046, 0.040)
    return union(shoulder_ball(sx), upper, fore, k=0.02)


def hand(sx):
    """A soft mitten: palm, four short fingers melted together, thumb."""
    a = arm_path(sx)
    c = a[3]
    palm = ellipsoid(c + [sx * 0.004, 0.0, 0.002], [0.030, 0.044, 0.042])
    wrist = round_cone(a[2], c + [0, 0.02, 0], 0.040, 0.032)
    fingers = []
    for dz, ln in ((0.024, 0.040), (0.008, 0.046), (-0.008, 0.044), (-0.023, 0.036)):
        base = c + [sx * 0.006, -0.026, dz]
        fingers.append(round_cone(base, base + [sx * 0.006, -ln, dz * 0.15], 0.0135, 0.012))
    thumb = round_cone(c + [-sx * 0.002, 0.002, 0.030], c + [-sx * 0.010, -0.028, 0.054], 0.0145, 0.012)
    return union(wrist, palm, union(*fingers, k=0.008), thumb, k=0.014)


def leg(sx):
    a = leg_path(sx)
    return union(round_cone(a[0], a[1], 0.078, 0.064), round_cone(a[1], a[2], 0.064, 0.054), k=0.02)


def foot(sx):
    f = union(
        ellipsoid([sx * 0.084, 0.040, 0.040], [0.062, 0.046, 0.104]),
        round_cone([sx * 0.082, 0.085, 0.006], [sx * 0.083, 0.045, 0.012], 0.052, 0.050),
        k=0.03)
    return intersect(f, plane([0, -1, 0], 0.0))  # flat sole on the floor


def legs():
    return union(leg(-1), leg(1), foot(-1), foot(1), k=0.01)


# ---------------------------------------------------------------- heads

HEADS = ['round', 'oval', 'soft_square', 'heart', 'long']


def head(kind):
    """Cranium + cheeks + jaw (+ ears). The front of the face is the same for
    every shape so eyes, nose and mouth fit all of them."""
    c = HEAD_C
    face = ellipsoid(c + [0, -0.045, 0.030], [0.162, 0.150, 0.145])  # shared face front: full cheeks
    if kind == 'round':
        cran = ellipsoid(c + [0, 0.012, -0.01], [0.192, 0.192, 0.180])
        jaw = ellipsoid(c + [0, -0.090, 0.018], [0.168, 0.115, 0.150])
    elif kind == 'oval':
        cran = ellipsoid(c + [0, 0.020, -0.012], [0.176, 0.192, 0.176])
        jaw = ellipsoid(c + [0, -0.092, 0.018], [0.156, 0.118, 0.142])
    elif kind == 'soft_square':
        cran = ellipsoid(c + [0, 0.015, -0.01], [0.184, 0.192, 0.178])
        jaw = box(c + [0, -0.098, 0.010], [0.150, 0.080, 0.130], r=0.070)
    elif kind == 'heart':
        cran = ellipsoid(c + [0, 0.025, -0.012], [0.196, 0.190, 0.180])
        jaw = ellipsoid(c + [0, -0.112, 0.030], [0.112, 0.100, 0.125])
    else:  # long
        cran = ellipsoid(c + [0, 0.030, -0.01], [0.170, 0.210, 0.172])
        jaw = ellipsoid(c + [0, -0.112, 0.020], [0.134, 0.122, 0.138])
    skull = union(cran, jaw, face, k=0.07)
    if kind == 'oval':
        return skull
    # Blend to the shared oval face where the features sit, so eyes, brows,
    # nose and mouth sit on every head the same way.
    common = head('oval')

    def f(p):
        a, b = skull(p), common(p)
        w = _smooth(0.03, 0.10, p[:, 2]) * (1 - _smooth(0.10, 0.15, np.abs(p[:, 0]))) \
            * _smooth(0.63, 0.67, p[:, 1]) * (1 - _smooth(0.89, 0.93, p[:, 1]))
        return a * (1 - w) + b * w
    return f


def _smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


def ears(kind):
    out = []
    for sx in (-1, 1):
        x = EAR[0] * sx + (sx * -0.006 if kind in ('oval', 'long') else 0)
        outer = ellipsoid([x + sx * 0.010, EAR[1], EAR[2]], [0.034, 0.058, 0.046])
        inner = ellipsoid([x + sx * 0.034, EAR[1] + 0.003, EAR[2] + 0.012], [0.019, 0.037, 0.026])
        out.append(subtract(outer, inner, k=0.012))
    return union(*out)


def head_with_ears(kind):
    return union(head(kind), ears(kind), k=0.025)


# The surface features sit on. Using the slimmest face keeps them from
# floating on any head; on fuller heads they sink a millimetre or two.
FACE = head('oval')


def on_face(x, y, lift=0.0):
    """Point on the face surface at (x, y), pushed `lift` along +z."""
    z = surface_z(FACE, [x], [y])[0]
    return np.array([x, y, z + lift])


def face_layer(shape2d, lift, thickness):
    """A thin layer following the face: shape2d(x, y) <= 0 inside, between
    `lift - thickness` and `lift` above the surface."""
    def f(p):
        d_surface = FACE(p)
        d_layer = np.abs(d_surface - (lift - thickness / 2)) - thickness / 2
        d2 = shape2d(p[:, 0], p[:, 1])
        front = -(p[:, 2] - 0.02)  # only the front of the head
        return np.maximum.reduce([d_layer, d2, front])
    return f


def ellipse2d(cx, cy, rx, ry):
    def f(x, y):
        qx, qy = (x - cx) / rx, (y - cy) / ry
        k = np.hypot(qx, qy)
        return (k - 1) * min(rx, ry)
    return f
