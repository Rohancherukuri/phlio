"""Signed-distance modelling for the Phlio avatar kit.

Shapes are numpy functions of points (N, 3) -> distances (N,), negative
inside. Meshes come out of marching cubes, are smoothed, decimated, and get
normals from the field's gradient, so curved surfaces stay perfectly smooth.
"""
from __future__ import annotations

import numpy as np
from skimage.measure import marching_cubes
import fast_simplification
import trimesh

V = np.array


# ---------------------------------------------------------------- primitives

def sphere(c, r):
    c = V(c, float)
    return lambda p: np.linalg.norm(p - c, axis=-1) - r


def ellipsoid(c, rad):
    """Inigo Quilez's bound-correct ellipsoid approximation."""
    c, rad = V(c, float), V(rad, float)

    def f(p):
        q = (p - c) / rad
        k0 = np.linalg.norm(q, axis=-1)
        k1 = np.linalg.norm(q / rad, axis=-1)
        return k0 * (k0 - 1.0) / np.maximum(k1, 1e-9)
    return f


def round_cone(a, b, ra, rb):
    """Capsule from a (radius ra) to b (radius rb)."""
    a, b = V(a, float), V(b, float)
    ba = b - a
    l2 = ba @ ba
    rr = ra - rb
    a2 = l2 - rr * rr
    il2 = 1.0 / l2

    def f(p):
        pa = p - a
        y = pa @ ba
        z = y - l2
        x = pa * l2 - y[:, None] * ba
        x2 = np.einsum('ij,ij->i', x, x)
        y2 = y * y * l2
        z2 = z * z * l2
        k = np.sign(rr) * rr * rr * x2
        out = (np.sqrt(x2 * a2 * il2) + y * rr) * il2 - ra
        m1 = np.sign(z) * a2 * z2 > k
        m2 = np.sign(y) * a2 * y2 < k
        out = np.where(m1, np.sqrt(x2 + z2) * il2 - rb, out)
        out = np.where(m2 & ~m1, np.sqrt(x2 + y2) * il2 - ra, out)
        return out
    return f


def tube(points, radii, k=0.0):
    """Smooth chain of round cones through points with per-point radii."""
    parts = [round_cone(points[i], points[i + 1], radii[i], radii[i + 1]) for i in range(len(points) - 1)]
    return union(*parts, k=k)


def torus(c, R, r, axis='y'):
    c = V(c, float)

    def f(p):
        q = p - c
        if axis == 'y':
            a, h = q[:, [0, 2]], q[:, 1]
        elif axis == 'z':
            a, h = q[:, [0, 1]], q[:, 2]
        else:
            a, h = q[:, [1, 2]], q[:, 0]
        return np.hypot(np.linalg.norm(a, axis=-1) - R, h) - r
    return f


def box(c, half, r=0.0):
    c, half = V(c, float), V(half, float)

    def f(p):
        q = np.abs(p - c) - half + r
        return np.linalg.norm(np.maximum(q, 0), axis=-1) + np.minimum(q.max(axis=-1), 0) - r
    return f


def cylinder_y(c, r, h):
    c = V(c, float)

    def f(p):
        q = p - c
        d = np.stack([np.hypot(q[:, 0], q[:, 2]) - r, np.abs(q[:, 1]) - h], -1)
        return np.minimum(d.max(-1), 0) + np.linalg.norm(np.maximum(d, 0), axis=-1)
    return f


def plane(n, d):
    """Half-space n.p < d is inside."""
    n = V(n, float) / np.linalg.norm(n)
    return lambda p: p @ n - d


# ---------------------------------------------------------------- operators

def _smin(a, b, k):
    if k <= 0:
        return np.minimum(a, b)
    h = np.clip(0.5 + 0.5 * (b - a) / k, 0, 1)
    return b * (1 - h) + a * h - k * h * (1 - h)


def union(*fs, k=0.0):
    def f(p):
        d = fs[0](p)
        for g in fs[1:]:
            d = _smin(d, g(p), k)
        return d
    return f


def intersect(*fs, k=0.0):
    def f(p):
        d = fs[0](p)
        for g in fs[1:]:
            d = -_smin(-d, -g(p), k)
        return d
    return f


def subtract(a, b, k=0.0):
    return lambda p: -_smin(-a(p), b(p), k)


def shell(f, outward, thickness):
    """A layer from `outward - thickness` to `outward` outside surface f."""
    return lambda p: np.abs(f(p) - (outward - thickness / 2)) - thickness / 2


def offset(f, r):
    return lambda p: f(p) - r


def translate(f, t):
    t = V(t, float)
    return lambda p: f(p - t)


def mirror_x(f):
    return lambda p: f(np.column_stack([np.abs(p[:, 0]), p[:, 1], p[:, 2]]))


def rotate(f, axis, angle, center=(0, 0, 0)):
    c = V(center, float)
    ca, sa = np.cos(angle), np.sin(angle)
    if axis == 'x':
        R = V([[1, 0, 0], [0, ca, -sa], [0, sa, ca]])
    elif axis == 'y':
        R = V([[ca, 0, sa], [0, 1, 0], [-sa, 0, ca]])
    else:
        R = V([[ca, -sa, 0], [sa, ca, 0], [0, 0, 1]])
    return lambda p: f((p - c) @ R + c)  # inverse rotation of the points


# ---------------------------------------------------------------- meshing

def mesh(f, lo, hi, step, target=None, smooth=4):
    """Marching cubes over [lo, hi] at `step`, decimated to ~target faces."""
    lo, hi = V(lo, float) - step * 2, V(hi, float) + step * 2
    n = np.ceil((hi - lo) / step).astype(int) + 1
    xs = [lo[i] + np.arange(n[i]) * step for i in range(3)]
    vol = _narrow_band(f, xs, n, step)
    if vol.min() >= 0:
        raise ValueError('shape is empty in its box')
    verts, faces, _, _ = marching_cubes(vol, 0.0, spacing=(step, step, step))
    verts += lo
    faces = faces[:, ::-1]  # outward winding (CCW from outside)
    m = trimesh.Trimesh(verts, faces, process=True)
    m.remove_unreferenced_vertices()
    if target and len(m.faces) > target:
        v, fc = fast_simplification.simplify(m.vertices, m.faces, 1 - target / len(m.faces))
        m = trimesh.Trimesh(v, fc, process=True)
    if smooth:
        trimesh.smoothing.filter_taubin(m, iterations=smooth)
    # Project back onto the surface, then take normals from the gradient.
    v = m.vertices.copy()
    for _ in range(2):
        d = f(v)
        g = gradient(f, v, step * 0.5)
        v = v - g * d[:, None]
    m = trimesh.Trimesh(v, m.faces, process=False)
    normals = gradient(f, v, step * 0.5)
    if m.volume < 0:
        m.invert()
    return m, normals


def _eval(f, P):
    out = np.empty(len(P))
    for s in range(0, len(P), 300_000):
        out[s:s + 300_000] = f(P[s:s + 300_000])
    return out


def _narrow_band(f, xs, n, step, factor=4):
    """Exact values only near the surface: a coarse grid first, then the
    fine points within a few cells of the zero crossing."""
    from scipy.ndimage import zoom
    cx = [x[::factor] for x in xs]
    CX, CY, CZ = np.meshgrid(*cx, indexing='ij')
    coarse = _eval(f, np.column_stack([CX.ravel(), CY.ravel(), CZ.ravel()])).reshape(CX.shape)
    up = zoom(coarse, [n[i] / coarse.shape[i] for i in range(3)], order=1)[:n[0], :n[1], :n[2]]
    pad = [(0, n[i] - up.shape[i]) for i in range(3)]
    up = np.pad(up, pad, mode='edge')
    band = np.abs(up) < step * factor * 2.0
    idx = np.nonzero(band)
    P = np.column_stack([xs[0][idx[0]], xs[1][idx[1]], xs[2][idx[2]]])
    vol = up.copy()
    vol[idx] = _eval(f, P)
    return vol


def gradient(f, p, h):
    e = np.eye(3) * h
    g = np.column_stack([f(p + e[i]) - f(p - e[i]) for i in range(3)])
    n = np.linalg.norm(g, axis=-1, keepdims=True)
    return g / np.maximum(n, 1e-12)


def surface_z(f, x, y, z0=0.6, z1=-0.2):
    """Front-most z where f crosses zero along +z rays at (x, y)."""
    x, y = np.atleast_1d(x).astype(float), np.atleast_1d(y).astype(float)
    zs = np.linspace(z0, z1, 400)
    best = np.full(len(x), np.nan)
    for i in range(len(x)):
        P = np.column_stack([np.full(400, x[i]), np.full(400, y[i]), zs])
        d = f(P)
        idx = np.argmax(d < 0)
        if d[idx] < 0 and idx > 0:
            a, b = zs[idx - 1], zs[idx]
            da, db = d[idx - 1], d[idx]
            best[i] = a + (b - a) * da / (da - db)
    return best
