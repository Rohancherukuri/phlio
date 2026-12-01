"""Eyes, brows, nose, mouth, blush: original shapes in a soft, chunky style."""
import numpy as np
from sdf import *
from rig import *
import body as B
from export import Part

HP = HEAD_PIVOT
STEP = 0.0018


def on(x, y, lift=0.0):
    return B.on_face(x, y, lift)


def curve_tube(pts2d, lift, r0, r1=None, k=0.004):
    """A tube through face points (x, y) lifted off the surface."""
    r1 = r0 if r1 is None else r1
    P = [on(x, y, lift) for x, y in pts2d]
    radii = np.linspace(r0, r1, len(P)) if np.isscalar(r0) else r0
    return tube(P, list(radii), k=k)


def box_of(points, pad):
    P = np.asarray(points)
    return P.min(0) - pad, P.max(0) + pad


def m(f, lo, hi, target=1500, step=STEP):
    return mesh(f, lo, hi, step, target=target, smooth=2)


# ---------------------------------------------------------------- eyes

EYES = ['dot', 'round', 'happy', 'sleepy', 'wink', 'almond', 'big']


def _dot(c, rx=0.020, ry=0.030, rz=0.013):
    return ellipsoid(c + [0, 0, -0.004], [rx, ry, rz])


def _arc(sx, x, y):
    pts = [(x + dx, y + 0.016 * (1 - (dx / 0.024) ** 2) - 0.004) for dx in np.linspace(-0.024, 0.024, 7)]
    return curve_tube(pts, 0.002, 0.0058)


def eye_shapes(kind, sx):
    """[(slot, sdf)] for one eye at side sx, plus the eye centre."""
    x, y = sx * EYE_X, EYE_Y
    c = on(x, y)
    shine = sphere(on(x - 0.007, y + 0.011, 0.0065), 0.0055)
    if kind == 'dot':
        return c, [('ink', _dot(c)), ('shine', shine)]
    if kind == 'big':
        s2 = sphere(on(x + 0.008, y - 0.010, 0.0062), 0.0032)
        return c, [('ink', _dot(c, 0.025, 0.035, 0.014)), ('shine', union(sphere(on(x - 0.009, y + 0.013, 0.0075), 0.0068), s2))]
    if kind == 'round':
        white = ellipsoid(c + [0, 0, -0.006], [0.032, 0.036, 0.012])
        iris = ellipsoid(on(x, y - 0.002, 0.0), [0.021, 0.024, 0.0085])
        pupil = ellipsoid(on(x, y - 0.002, 0.003), [0.011, 0.013, 0.0068])
        sh = sphere(on(x - 0.008, y + 0.010, 0.0095), 0.0050)
        return c, [('eye_white', white), ('iris', iris), ('ink', pupil), ('shine', sh)]
    if kind == 'happy' or (kind == 'wink' and sx > 0):
        return c, [('ink', _arc(sx, x, y))]
    if kind == 'sleepy':
        eye = intersect(_dot(c, 0.021, 0.024), plane([0, 1, 0], y + 0.004))
        lid = curve_tube([(x + d, y + 0.006) for d in np.linspace(-0.026, 0.026, 5)], 0.002, 0.0045)
        return c, [('ink', union(eye, lid, k=0.002)), ('shine', sphere(on(x - 0.007, y - 0.002, 0.0062), 0.0045))]
    if kind == 'almond' or kind == 'wink':
        eye = rotate(_dot(c, 0.018, 0.027), 'z', sx * 0.35, c)
        lash = curve_tube([(x + sx * 0.012, y + 0.018), (x + sx * 0.026, y + 0.026), (x + sx * 0.034, y + 0.026)], 0.002, 0.0055, 0.003)
        return c, [('ink', union(eye, lash, k=0.003)), ('shine', shine)]
    raise ValueError(kind)


def eyes_part(kind):
    p = Part()
    p.nodes['rig:head'] = {'pivot': HP, 'parent': None, 'prims': []}
    for sx, name in ((-1, 'rig:eyeL'), (1, 'rig:eyeR')):
        c, shapes = eye_shapes(kind, sx)
        lo, hi = c - [0.05, 0.05, 0.035], c + [0.05, 0.05, 0.025]
        for slot, f in shapes:
            p.add(name, slot, m(f, lo, hi, 1200), c, parent='rig:head')
    return p


# ---------------------------------------------------------------- brows

BROWS = ['soft', 'thin', 'straight', 'bushy', 'determined', 'raised']


def brow_shape(kind, sx):
    xs = np.linspace(0.040, 0.112, 13)
    t = (xs - 0.040) / 0.072
    y0 = BROW_Y
    if kind == 'soft':
        ys, r = y0 + 0.010 * np.sin(t * np.pi * 0.9), (0.0105, 0.0085)
    elif kind == 'thin':
        ys, r = y0 + 0.014 * np.sin(t * np.pi), (0.0058, 0.0045)
    elif kind == 'straight':
        ys, r = y0 + 0.002 * t, (0.0100, 0.0090)
    elif kind == 'bushy':
        ys, r = y0 + 0.008 * np.sin(t * np.pi * 0.85), (0.0150, 0.0120)
    elif kind == 'determined':
        ys, r = y0 + 0.010 - 0.022 * (1 - t) + 0.006 * t, (0.0110, 0.0090)
    else:  # raised
        ys, r = y0 + 0.016 + 0.014 * np.sin(t * np.pi), (0.0090, 0.0075)
    pts = [(sx * x, y) for x, y in zip(xs, ys)]
    return curve_tube(pts, 0.003, r[0], r[1], k=0.008), pts


def brows_part(kind):
    p = Part()
    shapes = []
    for sx in (-1, 1):
        f, pts = brow_shape(kind, sx)
        shapes.append(f)
    f = union(*shapes)
    p.add('rig:head', 'hair', m(f, [-0.15, BROW_Y - 0.045, 0.08], [0.15, BROW_Y + 0.06, 0.20], 2400), HP)
    return p


# ---------------------------------------------------------------- nose

NOSES = ['button', 'round', 'pointed', 'small', 'wide']


def nose_shape(kind):
    c = on(0, NOSE_Y)
    if kind == 'button':
        return ellipsoid(c + [0, 0.002, -0.010], [0.024, 0.022, 0.026])
    if kind == 'round':
        return union(ellipsoid(c + [0, 0.0, -0.006], [0.030, 0.027, 0.028]),
                     round_cone(c + [0, 0.035, -0.02], c + [0, 0.006, -0.006], 0.012, 0.018), k=0.01)
    if kind == 'pointed':
        return round_cone(c + [0, 0.040, -0.022], c + [0, -0.004, 0.012], 0.013, 0.017)
    if kind == 'small':
        return ellipsoid(c + [0, 0.0, -0.008], [0.017, 0.015, 0.018])
    return ellipsoid(c + [0, 0.0, -0.010], [0.036, 0.020, 0.024])  # wide


def nose_part(kind):
    p = Part()
    c = on(0, NOSE_Y)
    p.add('rig:head', 'skin', m(nose_shape(kind), c - [0.06, 0.05, 0.05], c + [0.06, 0.07, 0.05], 1200), HP)
    return p


# ---------------------------------------------------------------- mouth

MOUTHS = ['grin', 'smile', 'laugh', 'smirk', 'neutral', 'tongue', 'o']


def _half_moon(cy, rx, ry, top):
    e = B.ellipse2d(0, cy, rx, ry)
    return lambda x, y: np.maximum(e(x, y), y - top)


def mouth_shapes(kind):
    my = MOUTH_Y
    L = lambda s2: B.face_layer(s2, 0.0035, 0.0075)
    if kind == 'grin':
        moon = _half_moon(my + 0.016, 0.054, 0.048, my + 0.008)
        teeth2 = lambda x, y: np.maximum(moon(x, y), (my - 0.006) - y)
        return [('mouth', L(moon)), ('teeth', B.face_layer(teeth2, 0.0050, 0.0040))]
    if kind == 'laugh':
        moon = _half_moon(my + 0.026, 0.050, 0.056, my + 0.010)
        teeth2 = lambda x, y: np.maximum(moon(x, y), (my - 0.002) - y)
        tongue = lambda x, y: np.maximum(moon(x, y), B.ellipse2d(0, my - 0.032, 0.030, 0.016)(x, y))
        return [('mouth', L(moon)), ('teeth', B.face_layer(teeth2, 0.0050, 0.0040)),
                ('tongue', B.face_layer(tongue, 0.0050, 0.0040))]
    if kind == 'tongue':
        moon = _half_moon(my + 0.014, 0.036, 0.030, my + 0.004)
        tongue = B.ellipse2d(0.006, my - 0.022, 0.017, 0.016)
        return [('mouth', L(moon)), ('tongue', curve_tube([(0.006, my - 0.006), (0.007, my - 0.026)], 0.004, 0.012, 0.014))]
    if kind == 'o':
        return [('mouth', L(B.ellipse2d(0, my - 0.004, 0.019, 0.024)))]
    if kind == 'smile':
        pts = [(x, my + 0.026 * (x / 0.05) ** 2 - 0.004) for x in np.linspace(-0.050, 0.050, 9)]
        return [('mouth', curve_tube(pts, 0.0015, 0.0055))]
    if kind == 'smirk':
        pts = [(x, my + (0.020 * ((x + 0.01) / 0.05) ** 2 if x > -0.01 else 0.0) - 0.004) for x in np.linspace(-0.040, 0.050, 9)]
        return [('mouth', curve_tube(pts, 0.0015, 0.0055))]
    pts = [(x, my - 0.004) for x in np.linspace(-0.034, 0.034, 5)]  # neutral
    return [('mouth', curve_tube(pts, 0.0015, 0.0055))]


def mouth_part(kind):
    p = Part()
    lo, hi = [-0.09, MOUTH_Y - 0.07, 0.10], [0.09, MOUTH_Y + 0.06, 0.22]
    for slot, f in mouth_shapes(kind):
        p.add('rig:head', slot, m(f, lo, hi, 2200, step=0.0009), HP)
    return p


def blush_part():
    """Soft cheek discs: flat ellipsoids just breaking the skin."""
    p = Part()
    shapes = []
    for sx in (-1, 1):
        c = on(sx * 0.106, 0.724, -0.0055)
        shapes.append(rotate(ellipsoid(c, [0.030, 0.018, 0.0068]), 'y', -sx * 0.45, c))
    p.add('rig:head', 'blush', m(union(*shapes), [-0.16, 0.68, 0.06], [0.16, 0.77, 0.20], 1000, step=0.0012), HP)
    return p
