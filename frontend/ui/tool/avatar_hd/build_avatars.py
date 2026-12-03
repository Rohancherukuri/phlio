"""Builds Phlio's two semi-realistic base avatars (female + male) with MPFB.

Run inside Blender 5.x with the MPFB extension and the makehuman_system_assets
pack installed:   exec(open(r'<repo>/tool/avatar_hd/build_avatars.py').read())

MakeHuman/MPFB assets are CC0. Everything here is generated, nothing copied.
"""
import bpy, bmesh, sys, os, math, mathutils

OUT = globals().get('PHLIO_RENDER_DIR', r'I:\Rohan\projects\phlio\output_assets\avatar_renders')


def _mod(n):
    for k, v in sys.modules.items():
        if k.endswith(n):
            return v
    raise RuntimeError('MPFB not loaded: ' + n)


HS = _mod('mpfb.services.humanservice').HumanService
AS = _mod('mpfb.services.assetservice').AssetService
TS = _mod('mpfb.services.targetservice').TargetService
HOP = _mod('mpfb.entities.objectproperties').HumanObjectProperties
LS = _mod('mpfb.services.locationservice').LocationService
TDIR = LS.get_mpfb_data('targets')

# Shared "Phlio look": big clear eyes, small soft nose, slight smile, a touch
# larger head. Pushes MakeHuman's realism towards a friendly semi-real style.
STYLE = [
    ('eyes/r-eye-scale-incr', 1.0), ('eyes/l-eye-scale-incr', 1.0), ('head/head-age-decr', 0.4),
    ('nose/nose-scale-horiz-decr', 0.45), ('nose/nose-scale-vert-decr', 0.30), ('nose/nose-volume-decr', 0.35),
    ('nose/nose-point-up', 0.30), ('nose/nose-nostrils-width-decr', 0.3),
    ('mouth/mouth-angles-up', 0.30), ('mouth/mouth-scale-horiz-decr', 0.15),
    ('head/head-scale-horiz-incr', 0.20), ('head/head-scale-vert-incr', 0.15), ('head/head-scale-depth-incr', 0.15),
    ('forehead/forehead-scale-vert-incr', 0.2), ('ears/l-ear-scale-decr', 0.3), ('ears/r-ear-scale-decr', 0.3),
]
FEMALE = STYLE + [
    ('head/head-oval', 0.5), ('chin/chin-width-decr', 0.35), ('chin/chin-height-decr', 0.2),
    ('mouth/mouth-upperlip-volume-incr', 0.45), ('mouth/mouth-lowerlip-volume-incr', 0.45),
    ('mouth/mouth-cupidsbow-incr', 0.3), ('eyebrows/eyebrows-trans-up', 0.2),
]
MALE = STYLE + [
    ('head/head-square', 0.35), ('chin/chin-prominent-incr', 0.2), ('chin/chin-width-incr', 0.15),
    ('mouth/mouth-lowerlip-volume-incr', 0.2), ('neck/neck-scale-horiz-incr', 0.2),
]

LOOKS = {
    'Phlio_F': dict(gender=0.0, height=0.5, weight=0.45, x=-0.6, targets=FEMALE,
                    skin='young_asian_female/young_asian_female.mhmat', skin_tint=(0.96, 0.80, 0.68),
                    eyebrow='eyebrow010.mhclo', hair='long01/long01.mhclo', hair_tint=(0.07, 0.04, 0.025),
                    top=('female_casualsuit02/female_casualsuit02.mhclo', 'top'), top_color=(0.80, 0.74, 0.64),
                    bottom=('male_casualsuit02/male_casualsuit02.mhclo', 'bottom'),
                    shoes='shoes02/shoes02.mhclo'),
    'Phlio_M': dict(gender=1.0, height=0.6, weight=0.5, x=0.6, targets=MALE,
                    skin='young_caucasian_male/young_caucasian_male.mhmat', skin_tint=(0.93, 0.76, 0.62),
                    eyebrow='eyebrow001.mhclo', hair='short02/short02.mhclo', hair_tint=(0.09, 0.055, 0.035),
                    top=('male_casualsuit02/male_casualsuit02.mhclo', 'top'), top_color=(0.05, 0.055, 0.06),
                    bottom=('male_casualsuit02/male_casualsuit02.mhclo', 'bottom'),
                    shoes='shoes01/shoes01.mhclo'),
}


def asset(f, d):
    p = AS.find_asset_absolute_path(f, asset_subdir=d)
    if not p:
        raise RuntimeError(f'missing asset {d}/{f}')
    return p


def tint(mat, rgb):
    mix = mat.node_tree.nodes.get('diffuseIntensity')
    if mix:
        mix.blend_type = 'MULTIPLY'
        mix.inputs[0].default_value = 1.0
        mix.inputs[1].default_value = (*rgb, 1)


def split_garment(obj, keep):
    """Garments come as one mesh (tee + jeans). Keep the 'top' or 'bottom'
    island set: islands whose top edge is above the hip are tops."""
    bpy.ops.object.select_all(action='DESELECT')
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    bpy.ops.mesh.select_all(action='SELECT')
    bpy.ops.mesh.separate(type='LOOSE')
    bpy.ops.object.mode_set(mode='OBJECT')
    parts = list(bpy.context.selected_objects)
    tallest = max(max(v.co.z for v in p.data.vertices) for p in parts)
    tops = [p for p in parts if max(v.co.z for v in p.data.vertices) > tallest - 0.05]
    kept = tops if keep == 'top' else [p for p in parts if p not in tops and len(p.data.polygons) > 400]
    for p in parts:
        if p not in kept:
            bpy.data.objects.remove(p, do_unlink=True)
    return kept[0]


def shaped_z(body):
    """Vertex heights with the shape keys (targets) applied, no modifiers."""
    saved = [(m, m.show_viewport) for m in body.modifiers]
    for m, _ in saved:
        m.show_viewport = False
    dg = bpy.context.evaluated_depsgraph_get()
    dg.update()
    ev = body.evaluated_get(dg)
    zs = [v.co.z for v in ev.data.vertices]
    for m, s in saved:
        m.show_viewport = s
    return zs


def restrict_mask(body, slot, piece):
    """A garment's 'Delete.<garment>' group hides the body under the whole
    garment. We keep only half of it, so rename the newest group to
    'Hide.<slot>' and drop the vertices outside the kept piece's height."""
    groups = [g for g in body.vertex_groups if g.name.startswith('Delete.')]
    if not groups:
        return
    g = groups[-1]
    zs = [v.co.z for v in piece.data.vertices]
    lo, hi = min(zs) + 0.015, max(zs) - 0.01
    g.remove([i for i, z in enumerate(shaped_z(body)) if not (lo <= z <= hi)])
    old = g.name
    g.name = 'Hide.' + slot
    for m in body.modifiers:
        if m.type == 'MASK' and m.vertex_group in (old, g.name):
            m.vertex_group = g.name
            m.name = 'Hide.' + slot


def flat_cloth(obj, rgb, rough=0.85):
    m = obj.active_material.copy()
    obj.active_material = m
    N, L = m.node_tree.nodes, m.node_tree.links
    for l in list(L):
        if l.from_node.name == 'diffuseTexture' and l.to_node.name == 'diffuseIntensity':
            L.remove(l)
    mix = N['diffuseIntensity']
    mix.blend_type = 'MIX'
    mix.inputs[0].default_value = 1.0
    mix.inputs[2].default_value = (*rgb, 1)
    N['Principled BSDF'].inputs['Roughness'].default_value = rough


def no_ao(obj):
    m = obj.active_material.copy()
    obj.active_material = m
    ao = m.node_tree.nodes.get('aoMix')
    if ao:
        ao.inputs[0].default_value = 0.0


def soften_skin(body, rgb):
    for m in body.data.materials:
        if not m or not m.node_tree:
            continue
        if True:
            tint(m, rgb)
            b = m.node_tree.nodes.get('Principled BSDF')
            if b:
                b.inputs['Roughness'].default_value = 0.55
                if 'Subsurface Weight' in b.inputs:
                    b.inputs['Subsurface Weight'].default_value = 0.12


def relax_pose(rig):
    for s in ('l', 'r'):
        pb = rig.pose.bones['upperarm_' + s]
        ml = pb.bone.matrix_local.to_3x3()
        d = ml.col[1]
        ang = math.atan2(abs(d.x), -d.z) - math.radians(9)
        R = mathutils.Matrix.Rotation((1 if d.x > 0 else -1) * ang, 3, 'Y')
        pb.rotation_mode = 'QUATERNION'
        pb.rotation_quaternion = (ml.inverted() @ R @ ml).to_quaternion()
        lb = rig.pose.bones['lowerarm_' + s]
        lb.rotation_mode = 'XYZ'
        lb.rotation_euler = (math.radians(8), 0, 0)
    for pb in rig.pose.bones:
        if pb.name.startswith(('index', 'middle', 'ring', 'pinky')):
            pb.rotation_mode = 'XYZ'
            pb.rotation_euler = (math.radians(18 if '_01_' in pb.name else 22), 0, 0)


def build(name, L):
    h = HS.create_human(feet_on_ground=True, scale=0.1)
    h.name = name
    for k, v in dict(gender=L['gender'], age=0.5, muscle=0.5, weight=L['weight'], height=L['height'],
                     proportions=1.0, african=0.2, asian=0.4, caucasian=0.4).items():
        HOP.set_value(k, v, entity_reference=h)
    TS.reapply_macro_details(h)
    for t, w in L['targets']:
        TS.load_target(h, os.path.join(TDIR, t + '.target.gz'), weight=w)

    HS.set_character_skin(asset(L['skin'], 'skins'), h, skin_type='MAKESKIN')
    for f, d, t in [('high-poly.mhclo', 'eyes', 'Eyes'), (L['eyebrow'], 'eyebrows', 'Eyebrows'),
                    ('eyelashes02.mhclo', 'eyelashes', 'Eyelashes'), ('teeth_base.mhclo', 'teeth', 'Teeth'),
                    ('tongue01.mhclo', 'tongue', 'Tongue')]:
        HS.add_mhclo_asset(asset(f, d), h, asset_type=t)
    rig = HS.add_builtin_rig(h, 'game_engine')
    rig.name = name + '_rig'

    before = set(bpy.data.objects)
    HS.add_mhclo_asset(asset(L['hair'], 'hair'), h, asset_type='Hair')
    hair = (set(bpy.data.objects) - before).pop()
    hair.name = name + '.hair'
    tint(hair.active_material, L['hair_tint'])

    pieces = {}
    for slot in ('top', 'bottom'):
        f, keep = L[slot]
        before = set(bpy.data.objects)
        HS.add_mhclo_asset(asset(f, 'clothes'), h, asset_type='Clothes')
        new = (set(bpy.data.objects) - before).pop()
        piece = split_garment(new, keep)
        piece.name = f'{name}.{slot}'
        pieces[slot] = piece
        restrict_mask(h, slot, piece)
    flat_cloth(pieces['top'], L['top_color'])
    no_ao(pieces['bottom'])
    before = set(bpy.data.objects)
    HS.add_mhclo_asset(asset(L['shoes'], 'clothes'), h, asset_type='Clothes')
    (set(bpy.data.objects) - before).pop().name = name + '.shoes'

    for m in list(h.modifiers):
        if m.type == 'MASK' and m.name.startswith('Delete.') and m.vertex_group not in h.vertex_groups:
            h.modifiers.remove(m)

    eyes = bpy.data.objects[name + '.high-poly']
    img = bpy.data.images.load(os.path.join(os.path.dirname(asset('brownlight.mhmat', 'eyes/materials')), 'brownlight_eye.png'), check_existing=True) \
        if AS.find_asset_absolute_path('brownlight.mhmat', asset_subdir='eyes/materials') else None
    if img:
        eyes.active_material.node_tree.nodes['diffuseTexture'].image = img
    soften_skin(h, L['skin_tint'])
    relax_pose(rig)
    rig.location.x = L['x']
    return h, rig


def stage():
    sc = bpy.context.scene
    sc.render.engine = 'BLENDER_EEVEE'
    sc.view_settings.view_transform = 'AgX'
    w = bpy.data.worlds.get('World') or bpy.data.worlds.new('World')
    sc.world = w
    w.use_nodes = True
    bg = w.node_tree.nodes['Background']
    bg.inputs[0].default_value = (0.82, 0.81, 0.79, 1)
    bg.inputs[1].default_value = 0.45
    bpy.ops.mesh.primitive_plane_add(size=20)
    fl = bpy.context.object
    fl.name = 'Floor'
    m = bpy.data.materials.new('FloorMat')
    m.use_nodes = True
    m.node_tree.nodes['Principled BSDF'].inputs['Base Color'].default_value = (0.75, 0.74, 0.72, 1)
    fl.data.materials.append(m)
    for n, loc, rot, e, s in [('Key', (2.2, -3, 3), (55, 0, 35), 600, 3), ('Fill', (-3, -2.5, 2), (65, 0, -50), 200, 4),
                              ('Rim', (0, 3, 3), (-50, 0, 180), 400, 2)]:
        d = bpy.data.lights.new(n, 'AREA')
        d.energy, d.size = e, s
        o = bpy.data.objects.new(n, d)
        sc.collection.objects.link(o)
        o.location = loc
        o.rotation_euler = [math.radians(a) for a in rot]
    cd = bpy.data.cameras.new('Cam')
    cam = bpy.data.objects.new('Cam', cd)
    sc.collection.objects.link(cam)
    sc.camera = cam


def shot(loc, target, lens, fn, res=(1200, 1200)):
    sc = bpy.context.scene
    cam = sc.camera
    sc.render.resolution_x, sc.render.resolution_y = res
    cam.location = loc
    cam.data.lens = lens
    cam.rotation_euler = (mathutils.Vector(target) - mathutils.Vector(loc)).to_track_quat('-Z', 'Y').to_euler()
    sc.render.filepath = os.path.join(OUT, fn)
    bpy.ops.render.render(write_still=True)


def head_z(name):
    b = bpy.data.objects[name]
    return max((b.matrix_world @ mathutils.Vector(c)).z for c in b.bound_box)


def main():
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o, do_unlink=True)
    for name, L in LOOKS.items():
        build(name, L)
    stage()
    bpy.context.view_layer.update()
    os.makedirs(OUT, exist_ok=True)
    shot((-1.2, -3.6, 1.0), (0, 0, 0.85), 50, 'both_34.png')
    for name, L in LOOKS.items():
        z = head_z(name + '.hair') - 0.15
        x = L['x']
        shot((x - 0.3, -0.9, z + 0.03), (x, 0, z), 85, name + '_face.png', (900, 900))


main()
