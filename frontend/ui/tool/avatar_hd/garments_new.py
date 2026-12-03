"""Phlio's own garments for the HD avatars, modelled from code in Blender.

Each garment starts from the base body's own surface (so it fits), is eased
and shaped (wide legs, oversized torso, dropped shoulders), lengthened, then
draped with Blender's cloth simulation against the body. Details (pockets,
cuffs, hood, waistband) are added as geometry. Fabrics are generated,
tileable greyscale textures that the app tints. Weights are transferred from
the body, so garments follow the rig and the emotes.

Used by export_hd.py (stage 'custom'); every builder works on either base.
"""
import math
import os

import bmesh
import bpy
import mathutils
import numpy as np

V = mathutils.Vector


# ------------------------------------------------------------------ body access

class Body:
    """The base body in its rest pose (targets applied), with bone weights."""

    def __init__(self, h, rig):
        self.h, self.rig = h, rig
        rig.data.pose_position = 'REST'
        saved = [(m, m.show_viewport) for m in h.modifiers]
        for m, _ in saved:
            if m.type in ('ARMATURE', 'MASK'):
                m.show_viewport = False
        dg = bpy.context.evaluated_depsgraph_get()
        dg.update()
        me = bpy.data.meshes.new_from_object(h.evaluated_get(dg), preserve_all_data_layers=True, depsgraph=dg)
        for m, v in saved:
            m.show_viewport = v
        self.obj = bpy.data.objects.new('phlio_body_rest', me)
        bpy.context.scene.collection.objects.link(self.obj)
        self.obj.matrix_world = h.matrix_world.copy()
        self.co = np.array([v.co[:] for v in me.vertices])
        n = len(self.co)
        self.w = {}
        for g in self.obj.vertex_groups:
            self.w[g.name] = np.zeros(n)
        for v in me.vertices:
            for g in v.groups:
                self.w[self.obj.vertex_groups[g.group].name][v.index] = g.weight
        self.in_body = self.w.get('body', np.ones(n)) > 0
        self.H = float(self.co[self.in_body][:, 2].max())
        b = {x.name: x for x in rig.data.bones}
        self.bone = lambda n_: (V(b[n_].head_local), V(b[n_].tail_local))

    def weight(self, *groups):
        return sum(self.w.get(g, 0) for g in groups)

    def free(self):
        me = self.obj.data
        bpy.data.objects.remove(self.obj, do_unlink=True)
        bpy.data.meshes.remove(me)


def extract(body, face_ok, name):
    """A new object from the body's faces where face_ok(poly) is true."""
    me = body.obj.data.copy()
    o = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(o)
    o.matrix_world = body.obj.matrix_world.copy()
    bm = bmesh.new()
    bm.from_mesh(me)
    bm.faces.ensure_lookup_table()
    keep = {p.index for p in body.obj.data.polygons if face_ok(p)}
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.index not in keep], context='FACES')
    bm.to_mesh(me)
    bm.free()
    for g in list(o.vertex_groups):
        o.vertex_groups.remove(g)
    return o, keep


def faces_where(body, verts_ok, zmin, zmax):
    co, ib = body.co, body.in_body

    def ok(p):
        vs = list(p.vertices)
        return all(ib[i] and verts_ok[i] and zmin <= co[i, 2] <= zmax for i in vs)
    return ok


def boundary_loops(bm):
    edges = [e for e in bm.edges if e.is_boundary]
    loops, seen = [], set()
    for e in edges:
        if e in seen:
            continue
        loop, cur, v = [], e, e.verts[0]
        while cur and cur not in seen:
            seen.add(cur)
            loop.append(v)
            v = cur.other_vert(v)
            nxt = [x for x in v.link_edges if x.is_boundary and x not in seen]
            cur = nxt[0] if nxt else None
        loops.append(loop)
    return loops


def smooth(obj, iters=4, factor=0.5, pin=None):
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    verts = [v for v in bm.verts if not (pin and pin(v))]
    for _ in range(iters):
        bmesh.ops.smooth_vert(bm, verts=verts, factor=factor, use_axis_x=True, use_axis_y=True, use_axis_z=True)
    bm.to_mesh(obj.data)
    bm.free()


def subdivide(obj, cuts=1):
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.subdivide_edges(bm, edges=bm.edges[:], cuts=cuts, use_grid_fill=True, smooth=0.5)
    bm.to_mesh(obj.data)
    bm.free()


def drape(obj, body, pin_fn, frames=30, mass=0.25, stiff=12.0):
    """Cloth simulation against the body; vertices where pin_fn(co) stay put."""
    col = body.obj.modifiers.new('phlio_collision', 'COLLISION')
    body.obj.collision.thickness_outer = 0.004
    body.obj.collision.cloth_friction = 6
    g = obj.vertex_groups.new(name='pin')
    g.add([v.index for v in obj.data.vertices if pin_fn(v.co)], 1.0, 'REPLACE')
    c = obj.modifiers.new('phlio_cloth', 'CLOTH')
    s = c.settings
    s.quality = 7
    s.mass = mass
    s.tension_stiffness = s.compression_stiffness = stiff
    s.bending_stiffness = 0.6
    s.vertex_group_mass = 'pin'
    c.collision_settings.distance_min = 0.004
    c.collision_settings.use_self_collision = False
    sc = bpy.context.scene
    c.point_cache.frame_start, c.point_cache.frame_end = 1, frames
    for f in range(1, frames + 1):
        sc.frame_set(f)
    bpy.context.view_layer.objects.active = obj
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(obj.evaluated_get(dg), depsgraph=dg)
    old = obj.data
    obj.modifiers.remove(c)
    obj.data = me
    bpy.data.meshes.remove(old)
    body.obj.modifiers.remove(col)
    sc.frame_set(1)


def solidify(obj, t=0.003):
    m = obj.modifiers.new('phlio_solid', 'SOLIDIFY')
    m.thickness = t
    m.offset = -1
    m.use_rim = True
    apply_mods(obj)


def apply_mods(obj):
    dg = bpy.context.evaluated_depsgraph_get()
    dg.update()
    me = bpy.data.meshes.new_from_object(obj.evaluated_get(dg), preserve_all_data_layers=True, depsgraph=dg)
    old = obj.data
    for m in list(obj.modifiers):
        obj.modifiers.remove(m)
    obj.data = me
    bpy.data.meshes.remove(old)


def decimate(obj, target):
    n = len(obj.data.polygons)
    if n > target:
        m = obj.modifiers.new('phlio_dec', 'DECIMATE')
        m.ratio = target / n
        apply_mods(obj)
        shade_smooth(obj)


def shade_smooth(obj):
    for p in obj.data.polygons:
        p.use_smooth = True


def join_into(target, others):
    bpy.ops.object.select_all(action='DESELECT')
    for o in [target] + others:
        o.select_set(True)
    bpy.context.view_layer.objects.active = target
    bpy.ops.object.join()
    return target


def cube_uv(obj, size=0.16):
    """World-scale box UVs, so tileable fabric repeats evenly."""
    me = obj.data
    if not me.uv_layers:
        me.uv_layers.new(name='UVMap')
    uv = me.uv_layers.active.data
    for p in me.polygons:
        n = p.normal
        ax = max(range(3), key=lambda i: abs(n[i]))
        for li in p.loop_indices:
            c = me.vertices[me.loops[li].vertex_index].co
            if ax == 0:
                u, v = c.y, c.z
            elif ax == 1:
                u, v = c.x, c.z
            else:
                u, v = c.x, c.y
            uv[li].uv = (u / size, v / size)


def transfer_weights(obj, body, bones):
    m = obj.modifiers.new('phlio_dt', 'DATA_TRANSFER')
    m.object = body.obj
    m.use_vert_data = True
    m.data_types_verts = {'VGROUP_WEIGHTS'}
    m.vert_mapping = 'POLYINTERP_NEAREST'
    m.layers_vgroup_select_src = 'ALL'
    m.layers_vgroup_select_dst = 'NAME'
    m.use_object_transform = True
    for g in body.obj.vertex_groups:
        if g.name in bones and g.name not in obj.vertex_groups:
            obj.vertex_groups.new(name=g.name)
    apply_mods(obj)
    for g in list(obj.vertex_groups):
        if g.name not in bones:
            obj.vertex_groups.remove(g)


def covered_ids(body, garment, reach=0.18):
    """Body vertices the finished garment covers: a ray out along the skin's
    normal hits it. Shrunk by one ring so no skin face at an edge is hidden
    while still partly in view (no gaps at hems, cuffs and necklines)."""
    from mathutils.bvhtree import BVHTree
    bm = bmesh.new()
    bm.from_mesh(garment.data)
    bm.transform(garment.matrix_world)
    tree = BVHTree.FromBMesh(bm)
    bm.free()
    me = body.obj.data
    lo = V([min(v[i] for v in garment.bound_box) for i in range(3)]) - V((0.05, 0.05, 0.05))
    hi = V([max(v[i] for v in garment.bound_box) for i in range(3)]) + V((0.05, 0.05, 0.05))
    hit = set()
    for v in me.vertices:
        if not body.in_body[v.index]:
            continue
        p = v.co
        if not all(lo[i] <= p[i] <= hi[i] for i in range(3)):
            continue
        n = v.normal
        loc, _, _, dist = tree.ray_cast(p + n * 0.0005, n, reach)
        if loc is not None:
            hit.add(v.index)
    # one-ring erosion
    nbr = {}
    for e in me.edges:
        a, b = e.vertices
        nbr.setdefault(a, []).append(b)
        nbr.setdefault(b, []).append(a)
    return {i for i in hit if all(j in hit for j in nbr.get(i, ()))}


def clearance(o, body, gap=0.006, reach=0.03):
    """Keep every garment vertex at least `gap` off the skin, so the body
    never pokes through once both are skinned and posed (trapezius, elbows,
    shins on tight fits)."""
    from mathutils.bvhtree import BVHTree
    me = body.obj.data
    polys = [tuple(p.vertices) for p in me.polygons if all(body.in_body[i] for i in p.vertices)]
    tree = BVHTree.FromPolygons([V(c) for c in body.co], polys)
    mw = o.matrix_world
    inv = mw.inverted()
    moved = 0
    for v in o.data.vertices:
        p = mw @ v.co
        loc, n, _, dist = tree.find_nearest(p, reach)
        if loc is None:
            continue
        d = (p - loc).dot(n)
        g = gap(p) if callable(gap) else gap
        if d < g:
            v.co = inv @ (p + n * (g - d))
            moved += 1
    o.data.update()
    return moved


def hide_on_body(h, item, body_vert_ids, co, keep_fn=None):
    """Body vertices this garment hides (Hide.<item> on the real body)."""
    name = 'Hide.' + item
    old = h.vertex_groups.get(name)
    if old:
        h.vertex_groups.remove(old)
    g = h.vertex_groups.new(name=name)
    ids = [i for i in body_vert_ids if keep_fn is None or keep_fn(co[i])]
    g.add(ids, 1.0, 'REPLACE')
    return len(ids)


# ------------------------------------------------------------------ fabrics

def _noise(n, scale, seed):
    """Periodic (tileable) smooth noise by filtering white noise in Fourier space."""
    rng = np.random.default_rng(seed)
    f = np.fft.fft2(rng.normal(size=(n, n)))
    k = np.fft.fftfreq(n)[:, None] ** 2 + np.fft.fftfreq(n)[None, :] ** 2
    f *= np.exp(-k * (scale ** 2))
    a = np.real(np.fft.ifft2(f))
    return (a - a.mean()) / (a.std() + 1e-9)


def fabric(kind, n=512, seed=1):
    y, x = np.mgrid[0:n, 0:n] / n
    if kind == 'denim':
        tw = np.sin((x * 1 + y) * 2 * math.pi * 90)
        slub = _noise(n, 3, seed) * 0.6 + _noise(n, 30, seed + 1) * 0.4
        g = 0.82 + 0.035 * tw + 0.05 * slub
    elif kind == 'twill':  # cargo canvas
        tw = np.sin((x + y) * 2 * math.pi * 70)
        g = 0.82 + 0.03 * tw + 0.035 * _noise(n, 6, seed)
    elif kind == 'jersey':
        g = 0.82 + 0.02 * np.sin(x * 2 * math.pi * 160) + 0.03 * _noise(n, 5, seed)
    elif kind == 'fleece':
        g = 0.82 + 0.045 * _noise(n, 2.5, seed) + 0.02 * _noise(n, 20, seed + 2)
    elif kind == 'rib':
        g = 0.80 + 0.07 * np.sin(x * 2 * math.pi * 48) + 0.02 * _noise(n, 4, seed)
    elif kind == 'nylon':
        g = 0.84 + 0.02 * _noise(n, 12, seed) + 0.015 * np.sin(y * 2 * math.pi * 12)
    elif kind == 'satin':
        g = 0.85 + 0.015 * _noise(n, 18, seed)
    elif kind == 'pleat':
        g = 0.82 + 0.03 * _noise(n, 6, seed)
    else:
        g = 0.82 + 0.03 * _noise(n, 6, seed)
    return np.clip(g, 0, 1)


def fabric_image(kind, path, n=512, seed=1):
    g = fabric(kind, n, seed)
    a = np.ones((n, n, 4), np.float32)
    a[..., 0] = a[..., 1] = a[..., 2] = g
    img = bpy.data.images.new(os.path.basename(path), n, n, alpha=True)
    img.pixels.foreach_set(a.ravel())
    img.filepath_raw = path
    img.file_format = 'JPEG'
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save()
    bpy.data.images.remove(img)
    return path


# ------------------------------------------------------------------ shaping helpers

def leg_axes(body):
    out = {}
    for s in ('l', 'r'):
        hip, knee = body.bone(f'thigh_{s}')
        _, ankle = body.bone(f'calf_{s}')
        out[s] = (hip, knee, ankle)
    return out


def axis_point(a, b, p):
    d = b - a
    t = max(0.0, min(1.0, (p - a).dot(d) / d.length_squared))
    return a + d * t, t


def side_of(x):
    return 'l' if x > 0 else 'r'


# ------------------------------------------------------------------ bottoms

def pants(body, name, fit='wide', length=1.0, rise=0.585, ease=0.012, flare=0.05, cuff=False, pockets=False,
          stack=0.02, stiff=15):
    """Trousers from the body's hips and legs.

    fit: 'wide' (straight-wide legs), 'relaxed' (baggy), 'tapered' (joggers).
    """
    H = body.H
    zlo, zhi = 0.065 * H, rise * H
    legw = body.weight('pelvis', 'thigh_l', 'thigh_r', 'calf_l', 'calf_r', 'spine_01')
    ok = faces_where(body, legw > 0.5, zlo, zhi)
    o, faces = extract(body, ok, name)
    axes = leg_axes(body)
    crotch_z = min(axes['l'][0].z, axes['r'][0].z) - 0.04 * H
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    for v in bm.verts:
        p = v.co.copy()
        z = p.z
        e = ease + 0.006 * (z > crotch_z)
        push = v.normal * e
        if z < crotch_z + 0.02 * H:
            s = side_of(p.x)
            hip, knee, ankle = axes[s]
            a, t = axis_point(hip, ankle, p)
            r = p - a
            r.z = 0
            if r.length > 1e-6:
                r.normalize()
                inner = (r.x * (1 if s == 'l' else -1)) < -0.2
                u = 1 - (z - zlo) / max(crotch_z - zlo, 1e-3)  # 0 at crotch .. 1 at hem
                if fit == 'wide':
                    extra = flare * (0.35 + 0.65 * u)
                elif fit == 'relaxed':
                    extra = flare * (0.55 + 0.25 * u)
                else:  # tapered (never pushed inside the calf)
                    extra = flare * (0.6 - 0.4 * u)
                push += r * extra * (0.35 if inner else 1.0)
        v.co = p + push
    # Lengthen: carry each leg's hem loop down to the floor (a slight stack).
    loops = sorted(boundary_loops(bm), key=lambda L: sum(v.co.z for v in L) / len(L))
    for loop in loops[:2]:
        cz = sum(v.co.z for v in loop) / len(loop)
        if cz > 0.3 * H or length <= 0:
            continue
        ext = bmesh.ops.extrude_edge_only(bm, edges=[e for e in bm.edges if e.is_boundary and e.verts[0] in loop and e.verts[1] in loop])
        nv = [g for g in ext['geom'] if isinstance(g, bmesh.types.BMVert)]
        cx = sum((v.co for v in loop), V()) / len(loop)
        for v in nv:
            r = v.co - cx
            r.z = 0
            grow = 1.0 + (0.08 if fit != 'tapered' else -0.05)
            v.co = cx + r * grow
            v.co.z = max(0.012, cz - (cz - 0.012) * length) + stack * 0.0
    bm.to_mesh(o.data)
    bm.free()
    subdivide(o, 1)
    smooth(o, 6, 0.5, pin=lambda v: v.co.z > zhi - 0.012)
    drape(o, body, pin_fn=lambda c: c.z > zhi - 0.04 * H, frames=24, mass=0.3, stiff=stiff)
    smooth(o, 2, 0.3, pin=lambda v: v.co.z > zhi - 0.012)
    if length <= 0:  # ankle-length (joggers): a clean, level hem
        trim(o, [((0, 0, zlo + 0.012 * H), (0, 0, -1))])
    relax_edges(o)
    parts = []
    if cuff:
        parts += cuffs(o, H, 0.03)
    if pockets:
        parts += cargo_pockets(o, body)
    parts.append(waistband(o, zhi))
    clearance(o, body, 0.006)
    solidify(o, 0.0035)
    if parts:
        join_into(o, parts)
    fix_normals(o)
    shade_smooth(o)
    hide_ids = {i for f in faces for i in body.obj.data.polygons[f].vertices}
    return o, hide_ids


def waistband(o, zhi):
    """A slightly raised band round the top edge."""
    band = o.copy()
    band.data = o.data.copy()
    bpy.context.scene.collection.objects.link(band)
    bm = bmesh.new()
    bm.from_mesh(band.data)
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.calc_center_median().z < zhi - 0.035], context='FACES')
    for _ in range(8):
        bmesh.ops.smooth_vert(bm, verts=bm.verts[:], factor=0.5, use_axis_x=True, use_axis_y=True, use_axis_z=True)
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * 0.004
    bm.to_mesh(band.data)
    bm.free()
    solidify(band, 0.004)
    return band


def cuffs(o, H, height):
    c = o.copy()
    c.data = o.data.copy()
    bpy.context.scene.collection.objects.link(c)
    bm = bmesh.new()
    bm.from_mesh(c.data)
    zmin = min(v.co.z for v in bm.verts)
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.calc_center_median().z > zmin + height], context='FACES')
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * 0.005
    bm.to_mesh(c.data)
    bm.free()
    solidify(c, 0.005)
    return [c]


def cargo_pockets(o, body):
    """A box pocket with a flap on the outside of each thigh."""
    out = []
    H = body.H
    for s, sg in (('l', 1), ('r', -1)):
        hip, knee = body.bone(f'thigh_{s}')
        zc = knee.z + (hip.z - knee.z) * 0.35
        # find the garment's outer surface at that height
        pts = [v.co for v in o.data.vertices if abs(v.co.z - zc) < 0.02 and v.co.x * sg > 0]
        if not pts:
            continue
        xo = max(p.x * sg for p in pts)
        yc = sum(p.y for p in pts if p.x * sg > xo - 0.02) / max(1, len([p for p in pts if p.x * sg > xo - 0.02]))
        bpy.ops.mesh.primitive_cube_add(size=1)
        pk = bpy.context.object
        pk.scale = (0.014, 0.08, 0.095)
        pk.location = (sg * (xo + 0.001), yc, zc)
        bpy.ops.object.transform_apply(location=True, rotation=False, scale=True)
        bev = pk.modifiers.new('b', 'BEVEL')
        bev.width, bev.segments = 0.008, 3
        apply_mods(pk)
        bpy.ops.mesh.primitive_cube_add(size=1)
        fl = bpy.context.object
        fl.scale = (0.02, 0.086, 0.028)
        fl.location = (sg * (xo + 0.005), yc, zc + 0.05)
        bpy.ops.object.transform_apply(location=True, rotation=False, scale=True)
        bev = fl.modifiers.new('b', 'BEVEL')
        bev.width, bev.segments = 0.006, 2
        apply_mods(fl)
        out += [pk, fl]
    return out


def mini_skirt(body, name, length=0.30, pleats=16):
    """A pleated mini skirt from the hips (female)."""
    H = body.H
    zhi = 0.585 * H
    zlo = zhi - length * H * 0.62
    w = body.weight('pelvis', 'thigh_l', 'thigh_r', 'spine_01')
    o, faces = extract(body, faces_where(body, w > 0.5, zhi - 0.10 * H, zhi), name)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * 0.01
    # extrude the lower edge down and out as a cone, with pleats
    loop = sorted(boundary_loops(bm), key=lambda L: sum(v.co.z for v in L))[0]
    cx = sum((v.co for v in loop), V()) / len(loop)
    ext = bmesh.ops.extrude_edge_only(bm, edges=[e for e in bm.edges if e.is_boundary and e.verts[0] in loop and e.verts[1] in loop])
    nv = [g for g in ext['geom'] if isinstance(g, bmesh.types.BMVert)]
    for v in nv:
        r = v.co - cx
        r.z = 0
        ang = math.atan2(r.y, r.x)
        k = 1.35 + 0.05 * math.copysign(1, math.sin(ang * pleats))  # box pleats
        v.co = cx + r * k
        v.co.z = zlo
    bm.to_mesh(o.data)
    bm.free()
    subdivide(o, 2)
    smooth(o, 3, 0.4, pin=lambda v: v.co.z > zhi - 0.01)
    parts = [waistband(o, zhi)]
    solidify(o, 0.003)
    join_into(o, parts)
    shade_smooth(o)
    hide_ids = {i for f in faces for i in body.obj.data.polygons[f].vertices}
    return o, hide_ids


# ------------------------------------------------------------------ tops

def _hull2(pts):
    """2D convex hull (Andrew's monotone chain), counter-clockwise."""
    pts = sorted(set(pts))
    if len(pts) < 3:
        return pts

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo, hi = [], []
    for p in pts:
        while len(lo) >= 2 and cross(lo[-2], lo[-1], p) <= 0:
            lo.pop()
        lo.append(p)
    for p in reversed(pts):
        while len(hi) >= 2 and cross(hi[-2], hi[-1], p) <= 0:
            hi.pop()
        hi.append(p)
    return lo[:-1] + hi[:-1]


def _ray(hull, c, d):
    """Distance from c along unit d to the hull's edge."""
    best = 0.0
    for i in range(len(hull)):
        a, b = hull[i], hull[(i + 1) % len(hull)]
        ex, ey = b[0] - a[0], b[1] - a[1]
        den = d[0] * ey - d[1] * ex
        if abs(den) < 1e-12:
            continue
        t = ((a[0] - c[0]) * ey - (a[1] - c[1]) * ex) / den
        u = ((a[0] - c[0]) * d[1] - (a[1] - c[1]) * d[0]) / den
        if t > 0 and -1e-6 <= u <= 1 + 1e-6:
            best = max(best, t)
    return best


class Envelope:
    """Per-height convex outline of the torso (arms excluded)."""

    def __init__(self, body, step=0.01):
        tw = body.weight('spine_01', 'spine_02', 'spine_03', 'pelvis', 'clavicle_l', 'clavicle_r', 'neck_01')
        aw = body.weight('upperarm_l', 'upperarm_r', 'lowerarm_l', 'lowerarm_r', 'hand_l', 'hand_r')
        keep = body.in_body & (tw > 0.5) & (aw < 0.2)
        self.pts = body.co[keep]
        self.step = step
        self.cache = {}

    def slice(self, z):
        k = int(round(z / self.step))
        if k not in self.cache:
            sel = self.pts[np.abs(self.pts[:, 2] - k * self.step) < self.step * 0.8]
            if len(sel) < 6:
                self.cache[k] = None
            else:
                c = (float(sel[:, 0].mean()), float(sel[:, 1].mean()))
                self.cache[k] = (c, _hull2([(float(x), float(y)) for x, y in sel[:, :2]]))
        return self.cache[k]

    def push(self, p, ease, box_from=None):
        s = self.slice(p.z)
        if s is None:
            return p
        (cx, cy), hull = s
        dx, dy = p.x - cx, p.y - cy
        r = math.hypot(dx, dy)
        if r < 1e-6:
            return p
        d = (dx / r, dy / r)
        R = _ray(hull, (cx, cy), d)
        if box_from is not None and p.z < box_from:
            b = self.slice(box_from)
            if b is not None:
                R = max(R, _ray(b[1], b[0], d) * 0.98)
        nr = max(r, R) + ease
        return V((cx + d[0] * nr, cy + d[1] * nr, p.z))


def relax_edges(o, iters=6):
    """Smooth open edges (necklines, hems) so they read as clean seams."""
    bm = bmesh.new()
    bm.from_mesh(o.data)
    edge_verts = [v for v in bm.verts if v.is_boundary]
    for _ in range(iters):
        new = {}
        for v in edge_verts:
            nb = [e.other_vert(v) for e in v.link_edges if e.is_boundary]
            if len(nb) == 2:
                new[v] = v.co * 0.5 + (nb[0].co + nb[1].co) * 0.25
        for v, c in new.items():
            v.co = c
    bm.to_mesh(o.data)
    bm.free()


def level_hem(o, z, pick):
    """Extend the hem loop(s) `pick` chooses straight down to height z, so a
    hem that drifted up at the sides ends level all round."""
    bm = bmesh.new()
    bm.from_mesh(o.data)
    loops = [L for L in boundary_loops(bm) if pick(L) and sum(v.co.z for v in L) / len(L) < z + 0.15]
    for L in loops:
        if max(v.co.z for v in L) - z < 0.004:
            continue
        ls = set(L)
        edges = [e for e in bm.edges if e.is_boundary and e.verts[0] in ls and e.verts[1] in ls]
        ext = bmesh.ops.extrude_edge_only(bm, edges=edges)
        for g in ext['geom']:
            if isinstance(g, bmesh.types.BMVert):
                g.co.z = z
    bm.to_mesh(o.data)
    bm.free()


def fix_normals(o):
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bm.to_mesh(o.data)
    bm.free()


def trim(o, cuts):
    """Cut the mesh with planes (point, normal); drop what is on the normal's side."""
    bm = bmesh.new()
    bm.from_mesh(o.data)
    for co, no in cuts:
        geom = bm.verts[:] + bm.edges[:] + bm.faces[:]
        bmesh.ops.bisect_plane(bm, geom=geom, plane_co=co, plane_no=no, clear_outer=True)
    bm.to_mesh(o.data)
    bm.free()


def _arm_axis(body, s):
    sh, el = body.bone(f'upperarm_{s}')
    _, wr = body.bone(f'lowerarm_{s}')
    return sh, el, wr


def edge_band(o, width, pick=None, lift=0.004, thick=0.005):
    """A ribbed band along the boundary loops `pick` chooses (cuffs, hems)."""
    bm0 = bmesh.new()
    bm0.from_mesh(o.data)
    loops = [L for L in boundary_loops(bm0) if pick is None or pick(L)]
    pts = [v.co.copy() for L in loops for v in L]
    bm0.free()
    if not pts:
        return None
    kd = mathutils.kdtree.KDTree(len(pts))
    for i, p in enumerate(pts):
        kd.insert(p, i)
    kd.balance()
    b = o.copy()
    b.data = o.data.copy()
    bpy.context.scene.collection.objects.link(b)
    bm = bmesh.new()
    bm.from_mesh(b.data)
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if kd.find(f.calc_center_median())[2] > width], context='FACES')
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * lift
    bm.to_mesh(b.data)
    bm.free()
    solidify(b, thick)
    return b


def front_patch(o, x0, x1, z0, z1, lift=0.006, thick=0.004):
    """A patch (pocket) copied from the garment's front faces in a box."""
    p = o.copy()
    p.data = o.data.copy()
    bpy.context.scene.collection.objects.link(p)
    bm = bmesh.new()
    bm.from_mesh(p.data)
    bm.normal_update()
    keep = [f for f in bm.faces if x0 <= f.calc_center_median().x <= x1 and z0 <= f.calc_center_median().z <= z1
            and f.normal.y < -0.35]
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if f not in keep], context='FACES')
    for v in bm.verts:
        v.co += v.normal * lift
    bm.to_mesh(p.data)
    bm.free()
    solidify(p, thick)
    return p


def _box(loc, size, bevel=0.002, segs=2):
    bpy.ops.mesh.primitive_cube_add(size=1)
    b = bpy.context.object
    b.scale = size
    b.location = loc
    bpy.ops.object.transform_apply(location=True, rotation=False, scale=True)
    m = b.modifiers.new('b', 'BEVEL')
    m.width, m.segments = bevel, segs
    apply_mods(b)
    return b


def _front_y(o, x, z, tol=0.02):
    ys = [v.co.y for v in o.data.vertices if abs(v.co.x - x) < tol and abs(v.co.z - z) < tol]
    return min(ys) if ys else None


def top(body, name, sleeve='long', ease=0.03, hem=0.50, hood=False, kangaroo=False, cuff=True, hem_band=True,
        zip_front=False, buttons=False, collar=False, boxy=0.5, sleeve_ease=0.02, drape_frames=22, chest_pockets=False):
    """Tops from the body's torso and arms: oversized tees, hoodies, jackets."""
    H = body.H
    neck = body.bone('neck_01')[0]
    zneck = neck.z - 0.012 * H
    zhem = hem * H
    # (thighs too: the hip sides at hem height are thigh-weighted)
    torso = body.weight('spine_01', 'spine_02', 'spine_03', 'pelvis', 'clavicle_l', 'clavicle_r', 'thigh_l', 'thigh_r')
    up = body.weight('upperarm_l', 'upperarm_r')
    low = body.weight('lowerarm_l', 'lowerarm_r')
    arms = up + (low if sleeve == 'long' else 0)
    if sleeve == 'short':
        # cut the upper arm halfway down
        for s in ('l', 'r'):
            sh, el, _ = _arm_axis(body, s)
            d = el - sh
            for i in np.nonzero(body.w.get(f'upperarm_{s}', np.zeros(1)) > 0)[0]:
                t = (V(body.co[i]) - sh).dot(d) / d.length_squared
                if t > 0.55:
                    arms[i] = 0
    ok_v = (torso + arms) > 0.5
    o, faces = extract(body, faces_where(body, ok_v, zhem, zneck), name)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    axes = {s: _arm_axis(body, s) for s in ('l', 'r')}
    env = Envelope(body)
    bust = (body.bone('spine_03')[0].z + body.bone('spine_03')[1].z) / 2
    for v in bm.verts:
        p = v.co.copy()
        arm_side = None
        for s, (sh, el, wr) in axes.items():
            # the arm is bent at the elbow: use the nearer of its two bones
            a1, _ = axis_point(sh, el, p)
            a2, _ = axis_point(el, wr, p)
            a = a1 if (p - a1).length <= (p - a2).length else a2
            if (p - a).length < 0.07 and (p.x * (1 if s == 'l' else -1)) > abs(sh.x) - 0.01:
                arm_side = (s, a)
        if arm_side:
            r = p - arm_side[1]
            v.co = p + r.normalized() * sleeve_ease + v.normal * 0.006
        else:
            u = 1 - (p.z - zhem) / max(zneck - zhem, 1e-3)  # 0 at the neck .. 1 at the hem
            e = ease * (0.45 + boxy * u)
            # Fabric bridges hollows (no cleavage, no waist cling): the
            # slice's convex outline; oversized cuts fall straight from the bust.
            v.co = env.push(p, e, box_from=bust if boxy >= 0.5 else None)
    bm.to_mesh(o.data)
    bm.free()
    subdivide(o, 1)
    smooth(o, 5, 0.5)
    sh_z = min(axes['l'][0].z, axes['r'][0].z)
    drape(o, body, pin_fn=lambda c: c.z > sh_z - 0.01 and abs(c.x) < abs(axes['l'][0].x) + 0.03,
          frames=drape_frames, mass=0.2, stiff=14)
    smooth(o, 2, 0.3)
    # Clean edges: a straight hem, sleeves cut square, a scooped neckline.
    cuts = [((0, 0, zhem + 0.012 * H), (0, 0, -1))]
    for s, (sh, el, wr) in axes.items():
        d = (wr - sh).normalized()
        t = 0.93 if sleeve == 'long' else 0.42
        cuts.append((tuple(sh + (wr - sh) * t), tuple(d)))
    trim(o, cuts)
    level_hem(o, zhem + 0.012 * H, lambda L: sum(abs(v.co.x) for v in L) / len(L) < 0.2)
    relax_edges(o)  # the crew neckline stays where the body region ended, just smoothed
    parts = []
    if cuff and sleeve == 'long':
        b = edge_band(o, 0.045, pick=lambda L: sum(abs(v.co.x) for v in L) / len(L) > 0.25, thick=0.006)
        if b:
            parts.append(b)
    if hem_band:
        b = edge_band(o, 0.05, pick=lambda L: sum(v.co.z for v in L) / len(L) < zhem + 0.05 and
                      sum(abs(v.co.x) for v in L) / len(L) < 0.2, thick=0.006)
        if b:
            parts.append(b)
    if kangaroo:
        parts.append(front_patch(o, -0.115, 0.115, zhem + 0.05 * H * 0.5, zhem + 0.11 * H, lift=0.007))
    if chest_pockets:
        zc = bust + 0.035 * H
        for sx in (-1, 1):
            parts.append(front_patch(o, min(sx * 0.03, sx * 0.095), max(sx * 0.03, sx * 0.095), zc - 0.035, zc + 0.03,
                                     lift=0.005))
    if hood:
        parts.append(_hood(body, neck))
        fy = _front_y(o, 0.03, zneck - 0.03)
        if fy is not None:
            for sx in (-1, 1):
                bpy.ops.mesh.primitive_cylinder_add(radius=0.0032, depth=0.15, location=(sx * 0.032, fy - 0.006, zneck - 0.1))
                parts.append(bpy.context.object)
    if zip_front or buttons:
        fy = _front_y(o, 0.0, (zhem + zneck) / 2, 0.03)
        if fy is not None:
            if zip_front:
                parts.append(_box((0, fy - 0.004, (zhem + zneck) / 2 - 0.01), (0.012, 0.006, zneck - zhem - 0.03)))
            if buttons:
                for k in range(5):
                    z = zhem + 0.04 + k * (zneck - zhem - 0.08) / 4
                    yy = _front_y(o, 0.0, z, 0.02)
                    if yy is not None:
                        bpy.ops.mesh.primitive_uv_sphere_add(radius=0.006, location=(0, yy - 0.003, z), segments=12, ring_count=6)
                        parts.append(bpy.context.object)
    if collar:
        b = edge_band(o, 0.05, pick=lambda L: sum(v.co.z for v in L) / len(L) > zneck - 0.06, lift=0.012, thick=0.006)
        if b:
            for v in b.data.vertices:
                v.co.z -= 0.012
            parts.append(b)
    # Off the skin everywhere; over the waistband of whatever is worn below,
    # the lower torso sits a little further out.
    clearance(o, body, lambda p: 0.007 + 0.016 * max(0.0, min(1.0, (zhem + 0.13 * H - p.z) / (0.04 * H)))
              if abs(p.x) < 0.32 else 0.007)
    solidify(o, 0.003)
    if parts:
        join_into(o, parts)
    fix_normals(o)
    shade_smooth(o)
    hide_ids = {i for f in faces for i in body.obj.data.polygons[f].vertices}
    return o, hide_ids


def _hood(body, neck):
    """A hood lying down behind the neck."""
    bpy.ops.mesh.primitive_uv_sphere_add(radius=1, segments=28, ring_count=14)
    s = bpy.context.object
    s.scale = (0.12, 0.06, 0.085)
    s.location = (0, neck.y + 0.095, neck.z - 0.035)
    bpy.ops.object.transform_apply(location=True, rotation=False, scale=True)
    bm = bmesh.new()
    bm.from_mesh(s.data)
    bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.calc_center_median().y < neck.y + 0.06], context='FACES')
    bm.to_mesh(s.data)
    bm.free()
    solidify(s, 0.01)
    return s


def slip_dress(body, name, length=0.30):
    """A satin midi slip dress with thin straps (female). Covers top and bottoms."""
    H = body.H
    bust = (body.bone('spine_03')[0].z + body.bone('spine_03')[1].z) / 2
    ztop = bust + 0.045 * H
    hip = 0.53 * H
    torso = body.weight('spine_01', 'spine_02', 'spine_03', 'pelvis', 'thigh_l', 'thigh_r')
    arms = body.weight('upperarm_l', 'upperarm_r', 'clavicle_l', 'clavicle_r')
    o, faces = extract(body, faces_where(body, (torso > 0.5) & (arms < 0.3), hip, ztop), name)
    env = Envelope(body)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    for v in bm.verts:
        v.co = env.push(v.co.copy(), 0.007)
    loop = sorted(boundary_loops(bm), key=lambda L: sum(v.co.z for v in L))[0]
    cx = sum((v.co for v in loop), V()) / len(loop)
    zlo = hip - length * H
    edges = [e for e in bm.edges if e.is_boundary and e.verts[0] in loop and e.verts[1] in loop]
    for k, frac in enumerate((0.35, 0.7, 1.0)):
        ext = bmesh.ops.extrude_edge_only(bm, edges=edges)
        nv = [g for g in ext['geom'] if isinstance(g, bmesh.types.BMVert)]
        edges = [g for g in ext['geom'] if isinstance(g, bmesh.types.BMEdge) and g.is_boundary]
        for v in nv:
            r = v.co - cx
            r.z = 0
            v.co = cx + r * (1.0 + 0.18 * frac)
            v.co.z = hip - (hip - zlo) * frac
    bm.to_mesh(o.data)
    bm.free()
    subdivide(o, 1)
    smooth(o, 4, 0.5, pin=lambda v: v.co.z > ztop - 0.01)
    drape(o, body, pin_fn=lambda c: c.z > ztop - 0.03, frames=26, mass=0.2, stiff=10)
    parts = []
    for s, sg in (('l', 1), ('r', -1)):
        cl = body.bone(f'clavicle_{s}')
        x = sg * 0.075
        fy = _front_y(o, x, ztop - 0.01, 0.025)
        if fy is None:
            continue
        top_pt = V((x * 0.95, cl[0].y, cl[0].z + 0.01))
        for yy in (fy, cl[0].y + 0.07):
            a, b = V((x, yy, ztop - 0.005)), top_pt
            d = b - a
            bpy.ops.mesh.primitive_cylinder_add(radius=0.0022, depth=d.length, location=(a + b) / 2)
            c = bpy.context.object
            c.rotation_mode = 'QUATERNION'
            c.rotation_quaternion = d.to_track_quat('Z', 'Y')
            apply_rot(c)
            parts.append(c)
    solidify(o, 0.0025)
    if parts:
        join_into(o, parts)
    shade_smooth(o)
    hide_ids = {i for f in faces for i in body.obj.data.polygons[f].vertices}
    return o, hide_ids


def apply_rot(o):
    bpy.ops.object.select_all(action='DESELECT')
    o.select_set(True)
    bpy.context.view_layer.objects.active = o
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)


# ------------------------------------------------------------------ shoes

def sneakers(body, name, sole=0.034, ease=0.011):
    """Sneakers: an upper from the foot plus a thick rubber sole ('sole')."""
    H = body.H
    feet = body.weight('foot_l', 'foot_r', 'ball_l', 'ball_r', 'calf_l', 'calf_r')
    zank = body.bone('foot_l')[0].z + 0.012
    o, faces = extract(body, faces_where(body, feet > 0.5, -1, zank), name)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * ease
        v.co.z = max(v.co.z, sole * 0.6)
    bm.to_mesh(o.data)
    bm.free()
    subdivide(o, 1)
    smooth(o, 3, 0.5)
    solidify(o, 0.004)
    shade_smooth(o)
    soles = []
    for s, sg in (('l', 1), ('r', -1)):
        pts = [V(body.co[i]) for i in range(len(body.co))
               if body.w.get(f'foot_{s}', np.zeros(1))[i] + body.w.get(f'ball_{s}', np.zeros(1))[i] > 0.5 and body.co[i][2] < 0.05]
        if not pts:
            continue
        xs = [p.x for p in pts]
        ys = [p.y for p in pts]
        cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
        lx, ly = (max(xs) - min(xs)) / 2 + ease + 0.008, (max(ys) - min(ys)) / 2 + ease + 0.012
        bpy.ops.mesh.primitive_cylinder_add(vertices=40, radius=1, depth=1)
        c = bpy.context.object
        c.scale = (lx, ly, sole / 2)
        c.location = (cx, cy, sole / 2 - 0.004)
        bpy.ops.object.transform_apply(location=True, rotation=False, scale=True)
        # taper the toe and heel into a foot shape
        for v in c.data.vertices:
            t = (v.co.y - cy) / ly
            v.co.x = cx + (v.co.x - cx) * (0.78 + 0.22 * (1 - abs(t) ** 2.5))
        bev = c.modifiers.new('b', 'BEVEL')
        bev.width, bev.segments = 0.006, 3
        apply_mods(c)
        shade_smooth(c)
        soles.append(c)
    return o, soles, {i for f in faces for i in body.obj.data.polygons[f].vertices}


# ------------------------------------------------------------------ face: makeup, facial hair, earrings

class Face:
    """Landmarks on the body: mouth, chin, eyes, ear lobes."""

    def __init__(self, body, eyes_obj, lash_obj):
        me = body.obj.data
        mats = [m.name.lower() if m else '' for m in me.materials]
        self.lip_faces = [p.index for p in me.polygons if 'lips' in mats[p.material_index]]
        self.ear_faces = [p.index for p in me.polygons if 'ears' in mats[p.material_index]]
        lv = {i for f in self.lip_faces for i in me.polygons[f].vertices}
        self.mouth = sum((V(body.co[i]) for i in lv), V()) / max(1, len(lv))
        ec = [eyes_obj.matrix_world @ v.co for v in eyes_obj.data.vertices]
        self.eyes = {s: sum((c for c in ec if (c.x > 0) == (s == 'l')), V()) / max(1, len([c for c in ec if (c.x > 0) == (s == 'l')]))
                     for s in ('l', 'r')}
        self.lash = [lash_obj.matrix_world @ v.co for v in lash_obj.data.vertices]
        self.lobes = {}
        for s, sg in (('l', 1), ('r', -1)):
            vs = [V(body.co[i]) for f in self.ear_faces for i in me.polygons[f].vertices if body.co[i][0] * sg > 0]
            if vs:
                low = min(vs, key=lambda p: p.z)
                self.lobes[s] = low
        hw = body.weight('head', 'neck_01')
        front = [i for i in range(len(body.co)) if hw[i] > 0.5 and body.co[i][1] < self.mouth.y + 0.03]
        self.chin = min((V(body.co[i]) for i in front), key=lambda p: p.z) if front else self.mouth - V((0, 0, 0.05))
        self.head_w = hw


def decal_faces(body, keep_vert):
    me = body.obj.data
    return [p.index for p in me.polygons if all(body.in_body[i] for i in p.vertices) and all(keep_vert(V(body.co[i])) for i in p.vertices)]


def decal(body, faces, name, lift, uv_fn):
    keep = set(faces)
    o, _ = extract(body, lambda p: p.index in keep, name)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bm.normal_update()
    for v in bm.verts:
        v.co += v.normal * lift
    bm.to_mesh(o.data)
    bm.free()
    me = o.data
    if not me.uv_layers:
        me.uv_layers.new(name='UVMap')
    uv = me.uv_layers.active.data
    for p in me.polygons:
        for li in p.loop_indices:
            uv[li].uv = uv_fn(me.vertices[me.loops[li].vertex_index].co)
    shade_smooth(o)
    return o


def radial_image(path, n=128, power=1.6, peak=0.75):
    y, x = np.mgrid[0:n, 0:n] / (n - 1) * 2 - 1
    d = np.clip(np.hypot(x, y), 0, 1)
    a = np.ones((n, n, 4), np.float32)
    a[..., 3] = peak * (1 - d) ** power
    return _save_rgba(a, path)


def _save_rgba(a, path):
    n, m = a.shape[:2]
    img = bpy.data.images.new(os.path.basename(path), m, n, alpha=True)
    img.pixels.foreach_set(a.astype(np.float32).ravel())
    img.filepath_raw = path
    img.file_format = 'PNG'
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save()
    bpy.data.images.remove(img)
    return path


def strand_image(path, density, seed, n=256):
    """Alpha strands for a facial-hair shell: speckles stretched downward."""
    rng = np.random.default_rng(seed)
    base = _noise(n, 0.6, seed)
    streak = np.cumsum(rng.normal(size=(n, n)) * 0.2, axis=0)
    g = base + 0.15 * (streak - streak.mean()) / (streak.std() + 1e-9)
    thr = np.quantile(g, 1 - density)
    a = np.ones((n, n, 4), np.float32)
    a[..., :3] = 0.75 + 0.15 * _noise(n, 3, seed + 3)[..., None]
    a[..., 3] = (g > thr).astype(np.float32)
    return _save_rgba(a, path)


def makeup(body, face, preset, tmp):
    """Decal meshes for a makeup preset: (object, material kind, image, alpha mode) list."""
    out = []
    m = face.mouth
    if preset in ('natural', 'glam', 'bold_lip', 'smoky'):
        lips = decal(body, face.lip_faces, 'lipstick', 0.0005, lambda c: (0.5 + (c.x - m.x) / 0.06, 0.5 + (c.z - m.z) / 0.06))
        out.append((lips, 'lipstick', fabric_image('satin', os.path.join(tmp, 'lipstick.jpg'), 128, 7), 'opaque'))
    if preset in ('natural', 'glam'):
        img = radial_image(os.path.join(tmp, 'blush.png'), 128, 2.2, 0.32)
        for s, sg in (('l', 1), ('r', -1)):
            c0 = face.eyes[s] + V((sg * 0.016, -0.012, -0.034))
            r = 0.026
            fs = decal_faces(body, lambda p, c0=c0: (p - c0).length < r and p.y < face.mouth.y + 0.04)
            if fs:
                d = decal(body, fs, f'blush_{s}', 0.0006, lambda c, c0=c0: (0.5 + (c.x - c0.x) / (2 * r), 0.5 + (c.z - c0.z) / (2 * r)))
                out.append((d, 'blush', img, 'blend'))
    if preset in ('glam', 'smoky'):
        lash = face.lash
        kd = mathutils.kdtree.KDTree(len(lash))
        for i, p in enumerate(lash):
            kd.insert(p, i)
        kd.balance()
        fs = decal_faces(body, lambda p: kd.find(p)[2] < 0.0032 and p.z > face.eyes['l'].z - 0.002)
        if fs:
            d = decal(body, fs, 'liner', 0.0007, lambda c: (0.5, 0.5))
            out.append((d, 'liner', None, 'opaque'))
    if preset == 'smoky':
        img = radial_image(os.path.join(tmp, 'shadow.png'), 128, 1.2, 0.8)
        for s, sg in (('l', 1), ('r', -1)):
            c0 = face.eyes[s] + V((sg * 0.003, -0.008, 0.009))
            r = 0.022
            fs = decal_faces(body, lambda p, c0=c0: (p - c0).length < r and p.z > c0.z - 0.012 and p.y < c0.y + 0.012)
            if fs:
                d = decal(body, fs, f'shadow_{s}', 0.0006, lambda c, c0=c0: (0.5 + (c.x - c0.x) / (2 * r), 0.5 + (c.z - c0.z) / (2 * r)))
                out.append((d, 'shadow', img, 'blend'))
    return out


FACIAL = {
    # kind: (layers, length m, density)
    'stubble': (1, 0.0005, 0.35),
    'short_beard': (5, 0.005, 0.55),
    'full_beard': (7, 0.011, 0.62),
    'moustache': (6, 0.006, 0.6),
    'goatee': (6, 0.007, 0.6),
}


def facial_hair(body, face, kind, tmp):
    """Shell fur: layers of the face skin pushed out, cut by strand alpha."""
    m = face.mouth
    lips = {i for f in face.lip_faces for i in body.obj.data.polygons[f].vertices}

    def in_region(p):
        u, v, dy = p.x - m.x, p.z - m.z, p.y - m.y
        if kind in ('stubble', 'short_beard', 'full_beard'):
            return v < 0.022 and v > -0.115 and dy < 0.085 and abs(u) < 0.09 and not (abs(u) < 0.026 and -0.012 < v < 0.004)
        if kind == 'moustache':
            return abs(u) < 0.036 and 0.0 < v < 0.026 and dy < 0.04
        if kind == 'goatee':
            return (abs(u) < 0.036 and 0.0 < v < 0.026 and dy < 0.04) or (abs(u) < 0.026 and -0.075 < v < -0.012 and dy < 0.03)
        return False
    hw = face.head_w
    me = body.obj.data
    fs = [p.index for p in me.polygons
          if all(body.in_body[i] and (hw[i] > 0.3) and i not in lips and in_region(V(body.co[i])) for i in p.vertices)]
    layers, length, density = FACIAL[kind]
    out = []
    # Every layer uses one sheet over the whole beard area (no tiling), so
    # the hair can thin out softly before the edge of the selected faces
    # instead of stopping on a jagged line of polygons.
    # u is the arc length around the head (not x), so the hair can also fade
    # out towards the ears where the region ends on the jaw's side.
    R = 0.085
    arc = lambda c: math.atan2(c.x - m.x, (m.y + R) - c.y) * R
    U0, U1, V0, V1 = -0.13, 0.13, -0.12, 0.03
    uv = lambda c: ((arc(c) - U0) / (U1 - U0), (c.z - m.z - V0) / (V1 - V0))
    n = 512
    yy, xx = np.mgrid[0:n, 0:n] / (n - 1)
    u = U0 + xx * (U1 - U0)
    v = V0 + yy * (V1 - V0)  # Blender pixel rows run bottom-up (row 0 = uv v 0)

    def ramp(x, a, b):
        return np.clip((x - a) / (b - a), 0, 1)
    lipline = 1 - ramp(-np.abs(u), -0.034, -0.024) * ramp(v, -0.02, -0.012) * ramp(-v, -0.006, 0.002)
    tache = ramp(-np.abs(u), -0.035, -0.024) * ramp(v, 0.0, 0.004) * ramp(-v, -0.024, -0.016)
    if kind in ('stubble', 'short_beard', 'full_beard'):
        side = ramp(np.abs(u), 0.025, 0.045)  # 0 under the nose .. 1 on the cheeks
        top = (1 - side) * ramp(-v, -0.024, -0.012) + side * ramp(-v, -0.01, 0.006)
        fade = ramp(-np.abs(u), -0.105, -0.075) * ramp(v, -0.098, -0.072) * top * lipline
    elif kind == 'moustache':
        fade = tache
    else:  # goatee: moustache plus chin
        chin = ramp(-np.abs(u), -0.026, -0.016) * ramp(v, -0.075, -0.06) * ramp(-v, 0.012, 0.018)
        fade = np.maximum(tache, chin) * lipline
    rng = np.random.default_rng(5)
    if kind in ('stubble', 'short_beard', 'full_beard'):
        # A shadow of fine dots blended over the skin, not standing strands
        # (for beards it fills the skin between the strand shells).
        dens, base = (density, 0.1) if kind == 'stubble' else (0.6, 0.45)
        d = decal(body, fs, f'{kind}_shadow', 0.0005, uv)
        a = np.ones((n, n, 4), np.float32)
        a[..., :3] = 0.4
        a[..., 3] = np.minimum(np.where(rng.random((n, n)) > 1 - dens, 0.6, 0.0) + base, 0.95) * fade
        out.append((d, 'beard', _save_rgba(a, os.path.join(tmp, f'{kind}_shadow.png')), 'blend'))
        if kind == 'stubble':
            return out
    for k in range(layers):
        t = (k + 1) / layers
        d = decal(body, fs, f'{kind}_{k}', 0.0004 + length * t, uv)
        dens = density * (1 - 0.75 * t) + 0.04
        base = _noise(n, 0.6, 11 + k)
        streak = np.cumsum(rng.normal(size=(n, n)) * 0.2, axis=0)
        g = base + 0.15 * (streak - streak.mean()) / (streak.std() + 1e-9)
        keep = (g > np.quantile(g, 1 - dens)) & (rng.random((n, n)) < fade ** 1.5)
        a = np.ones((n, n, 4), np.float32)
        a[..., :3] = 0.75 + 0.15 * _noise(n, 3, 14 + k)[..., None]
        a[..., 3] = keep.astype(np.float32)
        out.append((d, 'beard', _save_rgba(a, os.path.join(tmp, f'{kind}_{k}.png')), 'mask'))
    return out


def earrings(body, face, kind):
    out = []
    for s, sg in (('l', 1), ('r', -1)):
        lobe = face.lobes.get(s)
        if lobe is None:
            continue
        p = lobe + V((sg * 0.003, -0.002, 0.002))
        if kind == 'studs':
            bpy.ops.mesh.primitive_uv_sphere_add(radius=0.0035, location=p, segments=16, ring_count=8)
            out.append(bpy.context.object)
        elif kind == 'hoops':
            bpy.ops.mesh.primitive_torus_add(major_radius=0.011, minor_radius=0.0013, location=p - V((0, 0, 0.0105)),
                                             rotation=(0, math.pi / 2, 0), major_segments=40, minor_segments=8)
            out.append(bpy.context.object)
        elif kind == 'drops':
            bpy.ops.mesh.primitive_uv_sphere_add(radius=0.0028, location=p, segments=12, ring_count=6)
            out.append(bpy.context.object)
            bpy.ops.mesh.primitive_cylinder_add(radius=0.0007, depth=0.018, location=p - V((0, 0, 0.011)))
            out.append(bpy.context.object)
            bpy.ops.mesh.primitive_uv_sphere_add(radius=0.0055, location=p - V((0, 0, 0.024)), segments=16, ring_count=8)
            dr = bpy.context.object
            dr.scale = (0.75, 0.75, 1.25)
            bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
            out.append(dr)
    for o in out:
        shade_smooth(o)
    return out
