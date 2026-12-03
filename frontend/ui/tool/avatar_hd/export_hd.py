"""Exports Phlio's HD avatars (MPFB/MakeHuman, CC0 assets) as app parts.

Run inside Blender 5.x with MPFB and the makehuman_system_assets pack:

    PHLIO_STAGE = 'all'          # or 'base', 'garments', 'body', 'hair', 'brows', 'eyes'
    PHLIO_SEX = 'female'         # or 'male'
    exec(open(r'<repo>/frontend/ui/tool/avatar_hd/export_hd.py').read())

Writes frontend/ui/assets/avatar_hd/<sex>/:
  body.glb             skin split into chunks ("chunk_N"), plus lashes
  eyes_<colour>.glb    hair_<id>.glb   brows_<id>.glb
  top_<id>.glb         bottom_<id>.glb shoes_<id>.glb  hat_<id>.glb
  manifest.json        which chunks each garment hides, default colours

Everything is baked in the relaxed pose (static meshes). Textures are
normalised so the app tints them with one colour: skin keeps its detail,
hair, brows and clothes are greyscale (shirts with a printed logo use their
fold map instead of the print).
"""
import bpy, bmesh, os, json, math, sys
import numpy as np

HERE = os.path.dirname(globals().get('PHLIO_SCRIPT', r'I:\Rohan\projects\phlio\frontend\ui\tool\avatar_hd\export_hd.py'))
REPO_UI = os.path.dirname(os.path.dirname(HERE))
exec(open(os.path.join(HERE, 'build_avatars.py')).read().split('\ndef main():')[0])

OUT = os.path.join(REPO_UI, 'assets', 'avatar_hd')
TMP = os.path.join(REPO_UI, 'build', 'avatar_hd_tex')

# id: (suit, texture mode). Every item fits both bases (MakeHuman clothes
# are fitted to the shared base-mesh topology).
TOPS = {
    'tee': ('female_casualsuit01', 'ao'),
    'fitted_tee': ('female_casualsuit02', 'ao'),
    'blouse': ('female_elegantsuit01', 'diffuse'),
    'crop_top': ('female_sportsuit01', 'diffuse'),
    'long_sleeve': ('male_casualsuit02', 'ao'),
    'pinstripe': ('male_casualsuit03', 'diffuse'),
    'tank': ('male_casualsuit04', 'ao'),
    'layered': ('male_casualsuit05', 'diffuse'),
    'crew_tee': ('male_casualsuit06', 'ao'),
    'suit_jacket': ('male_elegantsuit01', 'diffuse'),
    # (the work suit's shirt is left out: alone it shows the overalls' bib patch)
}
BOTTOMS = {
    'jeans': ('male_casualsuit02', 'diffuse'),
    'shorts': ('female_casualsuit02', 'diffuse'),
    'skirt': ('female_elegantsuit01', 'diffuse'),
    'leggings': ('female_sportsuit01', 'diffuse'),
    'trousers': ('male_elegantsuit01', 'diffuse'),
    'overalls': ('male_worksuit01', 'diffuse'),
}
SHOES = {'oxford': 'shoes01', 'trainers': 'shoes02', 'loafers': 'shoes03', 'derby': 'shoes04'}
HATS = {'fedora': 'fedora01', 'trilby': 'fedora_cocked'}
HAIRS = {'afro': 'afro01', 'bob': 'bob01', 'bob_sleek': 'bob02', 'braid': 'braid01', 'long': 'long01',
         'ponytail': 'ponytail01', 'short_1': 'short01', 'short_2': 'short02', 'short_3': 'short03', 'short_4': 'short04'}
BROWS = {f'b{i:02d}': f'eyebrow{i:03d}' for i in range(1, 13)}
EYES = ['brown', 'brownlight', 'blue', 'bluegreen', 'deepblue', 'green', 'grey', 'ice', 'lightblue']

PAIRS = {'female': 'Phlio_F', 'male': 'Phlio_M'}


# ------------------------------------------------------------------ helpers

def human(sex):
    return bpy.data.objects.get(PAIRS[sex])


def ensure_base(sex):
    """The bare base: body, eyes, lashes, rig, relaxed pose (no hair/clothes)."""
    h = human(sex)
    if h is not None:
        return h
    name = PAIRS[sex]
    L = dict(LOOKS[name])
    h = HS.create_human(feet_on_ground=True, scale=0.1)
    h.name = name
    for k, v in dict(gender=L['gender'], age=0.5, muscle=0.5, weight=L['weight'], height=L['height'],
                     proportions=1.0, african=0.2, asian=0.4, caucasian=0.4).items():
        HOP.set_value(k, v, entity_reference=h)
    TS.reapply_macro_details(h)
    for t, w in L['targets']:
        TS.load_target(h, os.path.join(TDIR, t + '.target.gz'), weight=w)
    HS.set_character_skin(asset(L['skin'], 'skins'), h, skin_type='MAKESKIN')
    for f, d, t in [('high-poly.mhclo', 'eyes', 'Eyes'), ('eyelashes02.mhclo', 'eyelashes', 'Eyelashes')]:
        HS.add_mhclo_asset(asset(f, d), h, asset_type=t)
    rig = HS.add_builtin_rig(h, 'game_engine')
    rig.name = name + '_rig'
    relax_pose(rig)
    bpy.context.view_layer.update()
    return h


def bake(obj, name):
    """A static copy of obj as evaluated now (pose and modifiers applied)."""
    dg = bpy.context.evaluated_depsgraph_get()
    dg.update()
    ev = obj.evaluated_get(dg)
    me = bpy.data.meshes.new_from_object(ev, preserve_all_data_layers=True, depsgraph=dg)
    me.name = name
    o = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(o)
    o.matrix_world = obj.matrix_world.copy()
    return o


def add_asset(h, path, kind):
    before = set(bpy.data.objects)
    HS.add_mhclo_asset(path, h, asset_type=kind)
    new = [o for o in bpy.data.objects if o not in before and o.type == 'MESH']
    return new[0]


def remove(obj):
    if obj and obj.name in bpy.data.objects:
        mesh = obj.data if obj.type == 'MESH' else None
        bpy.data.objects.remove(obj, do_unlink=True)
        if mesh is not None and mesh.users == 0:
            bpy.data.meshes.remove(mesh)
        purge()


def src_image(obj, node='diffuseTexture'):
    m = obj.active_material
    n = m.node_tree.nodes.get(node) if m and m.node_tree else None
    return bpy.path.abspath(n.image.filepath) if n is not None and n.image else None


# ------------------------------------------------------------------ textures

def pixels(path, size=None):
    img = bpy.data.images.load(path, check_existing=False)
    if size and (img.size[0] != size or img.size[1] != size):
        img.scale(size, size)
    w, h = img.size
    a = np.empty(w * h * 4, np.float32)
    img.pixels.foreach_get(a)
    bpy.data.images.remove(img)
    return a.reshape(h, w, 4)


def save(arr, path):
    h, w, _ = arr.shape
    img = bpy.data.images.new(os.path.basename(path), w, h, alpha=True)
    img.pixels.foreach_set(np.clip(arr, 0, 1).astype(np.float32).ravel())
    img.filepath_raw = path
    img.file_format = 'JPEG' if path.endswith('.jpg') else 'PNG'
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save()
    bpy.data.images.remove(img)
    return path


def hexc(rgb):
    rgb = np.clip(np.asarray(rgb, float), 0, 1)
    return '#' + ''.join(f'{int(round(c * 255)):02X}' for c in rgb[:3])


def lum(a):
    return a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722


def used_mask(a):
    """Pixels the UVs use: not the flat background colour of the sheet."""
    bg = np.median(np.concatenate([a[:8, :8, :3].reshape(-1, 3), a[-8:, -8:, :3].reshape(-1, 3)]), axis=0)
    return np.abs(a[..., :3] - bg).sum(-1) > 0.08


def grey_tex(path, out, size, alpha=False, level=0.82, ao_path=None):
    """Greyscale, mean level `level`; returns (file, mean colour of the original)."""
    a = pixels(path, size)
    if alpha:
        m = a[..., 3] > 0.5
    else:
        m = used_mask(a)
    if m.sum() < 50:
        m = np.ones(a.shape[:2], bool)
    mean = a[..., :3][m].mean(0)
    src = pixels(ao_path, size)[..., :3].mean(-1) if ao_path else lum(a)
    ref = src[m].mean() if src[m].size else 0.5
    g = np.clip(src / max(ref, 1e-3) * level, 0, 1)
    o = np.empty_like(a)
    o[..., 0] = o[..., 1] = o[..., 2] = g
    o[..., 3] = a[..., 3] if alpha else 1.0
    return save(o, out), mean / level


def skin_tex(path, out, size=2048, level=0.86):
    """Divide out the average skin colour (detail and lips stay)."""
    a = pixels(path, size)
    m = used_mask(a)
    mean = a[..., :3][m].mean(0)
    o = a.copy()
    o[..., :3] = np.clip(a[..., :3] / mean * level, 0, 1)
    o[..., 3] = 1.0
    return save(o, out), mean / level


def material(name, image_path, alpha=False, rough=0.8, double=False):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    b = nt.nodes['Principled BSDF']
    b.inputs['Roughness'].default_value = rough
    b.inputs['Metallic'].default_value = 0.0
    if image_path:
        t = nt.nodes.new('ShaderNodeTexImage')
        t.image = bpy.data.images.load(image_path, check_existing=True)
        nt.links.new(t.outputs['Color'], b.inputs['Base Color'])
        if alpha:
            # Alpha through "greater than" exports as alphaMode MASK.
            g = nt.nodes.new('ShaderNodeMath')
            g.operation = 'GREATER_THAN'
            g.inputs[1].default_value = 0.5
            nt.links.new(t.outputs['Alpha'], g.inputs[0])
            nt.links.new(g.outputs[0], b.inputs['Alpha'])
    m.use_backface_culling = not (alpha or double)
    return m


def set_material(obj, m):
    obj.data.materials.clear()
    obj.data.materials.append(m)
    for p in obj.data.polygons:
        p.material_index = 0


def export(objs, path):
    bpy.ops.object.select_all(action='DESELECT')
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    bpy.ops.export_scene.gltf(filepath=path, use_selection=True, export_format='GLB', export_yup=True,
                              export_apply=False, export_animations=False, export_skins=False, export_morph=False,
                              export_cameras=False, export_lights=False, export_image_format='AUTO',
                              export_texcoords=True, export_normals=True, export_tangents=False)
    return os.path.getsize(path)


def purge():
    """Drop unused materials and images so the next part's names stay clean
    ("cloth", not "cloth.001": the app recolours by material name)."""
    for m in list(bpy.data.materials):
        if m.users == 0:
            bpy.data.materials.remove(m)
    for i in list(bpy.data.images):
        if i.users == 0:
            bpy.data.images.remove(i)


def manifest_path(sex):
    return os.path.join(OUT, sex, 'manifest.json')


def load_manifest(sex):
    p = manifest_path(sex)
    if os.path.exists(p):
        return json.load(open(p))
    return {'base': sex, 'chunks': {}, 'colors': {}, 'sizes': {}}


def write_manifest(sex, man):
    os.makedirs(os.path.dirname(manifest_path(sex)), exist_ok=True)
    json.dump(man, open(manifest_path(sex), 'w'), indent=1, sort_keys=True)


def body_height(h):
    zs = shaped_z(h)
    return max(zs)


# ------------------------------------------------------------------ garments

def split_islands(obj):
    bpy.ops.object.select_all(action='DESELECT')
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    bpy.ops.mesh.select_all(action='SELECT')
    bpy.ops.mesh.separate(type='LOOSE')
    bpy.ops.object.mode_set(mode='OBJECT')
    return list(bpy.context.selected_objects)


def join(objs, name):
    if len(objs) > 1:
        bpy.ops.object.select_all(action='DESELECT')
        for o in objs:
            o.select_set(True)
        bpy.context.view_layer.objects.active = objs[0]
        bpy.ops.object.join()
    objs[0].name = name
    return objs[0]


def is_bottom(p, H):
    """Bottoms end below the waist (or reach the ankles: overalls)."""
    zs = [v.co.z for v in p.data.vertices]
    return max(zs) < 0.66 * H or min(zs) < 0.2 * H


def hide_group(h, item, piece_zs=None):
    """Rename the newest Delete.* group to Hide.<item>, limited to the
    heights the kept piece covers; drop its modifier (the app hides chunks)."""
    groups = [g for g in h.vertex_groups if g.name.startswith('Delete.')]
    if not groups:
        return None
    g = groups[-1]
    if piece_zs is not None:
        lo, hi = min(piece_zs) + 0.015, max(piece_zs) - 0.01
        g.remove([i for i, z in enumerate(shaped_z(h)) if not (lo <= z <= hi)])
    old = g.name
    g.name = 'Hide.' + item
    for m in list(h.modifiers):
        if m.type == 'MASK' and m.vertex_group in (old, g.name):
            h.modifiers.remove(m)
    return g.name


def garments(sex, only=('top', 'bottom', 'shoes', 'hat')):
    h = ensure_base(sex)
    H = body_height(h)
    man = load_manifest(sex)
    tmp = os.path.join(TMP, sex)
    done = []
    by_suit = {}
    for kind, table in (('top', TOPS), ('bottom', BOTTOMS)):
        if kind not in only:
            continue
        for item, (suit, mode) in table.items():
            by_suit.setdefault(suit, []).append((kind, item, mode))
    for suit, wants in by_suit.items():
        for kind, item, mode in wants:
            # one fitting per wanted half, so each half owns its hide group
            obj = add_asset(h, asset(f'{suit}/{suit}.mhclo', 'clothes'), 'Clothes')
            diffuse, ao = src_image(obj), src_image(obj, 'aomapTexture')
            islands = split_islands(obj)
            keep = [p for p in islands if is_bottom(p, H) == (kind == 'bottom')]
            for p in islands:
                if p not in keep:
                    remove(p)
            piece = join(keep, f'{sex}.{kind}.{item}')
            zs = [(piece.matrix_world @ v.co).z for v in piece.data.vertices]
            hide_group(h, f'{kind}:{item}', zs)
            baked = bake(piece, f'{kind}_{item}')
            remove(piece)
            tex, mean = grey_tex(diffuse, os.path.join(tmp, f'{kind}_{item}.jpg'), 1024,
                                 ao_path=ao if mode == 'ao' and ao else None)
            set_material(baked, material('cloth' if kind == 'top' else 'pants', tex, rough=0.86))
            man['colors'][f'{kind}:{item}'] = hexc(mean if mode != 'ao' else [0.93, 0.92, 0.90])
            man['sizes'][f'{kind}_{item}'] = export([baked], os.path.join(OUT, sex, f'{kind}_{item}.glb'))
            remove(baked)
            done.append(f'{kind}:{item}')
    for kind, table in (('shoes', SHOES), ('hat', HATS)):
        if kind not in only:
            continue
        for item, src in table.items():
            obj = add_asset(h, asset(f'{src}/{src}.mhclo', 'clothes'), 'Clothes')
            diffuse = src_image(obj)
            hide_group(h, f'{kind}:{item}')
            baked = bake(obj, f'{kind}_{item}')
            remove(obj)
            tex, mean = grey_tex(diffuse, os.path.join(tmp, f'{kind}_{item}.jpg'), 1024)
            set_material(baked, material('shoe' if kind == 'shoes' else 'hat', tex, rough=0.6 if kind == 'shoes' else 0.8))
            man['colors'][f'{kind}:{item}'] = hexc(mean)
            man['sizes'][f'{kind}_{item}'] = export([baked], os.path.join(OUT, sex, f'{kind}_{item}.glb'))
            remove(baked)
            done.append(f'{kind}:{item}')
    write_manifest(sex, man)
    return done


# ------------------------------------------------------------------ body

def body(sex):
    """Skin chunked by which garments hide it, plus lashes."""
    h = ensure_base(sex)
    man = load_manifest(sex)
    tmp = os.path.join(TMP, sex)
    hides = [g for g in h.vertex_groups if g.name.startswith('Hide.')]
    if not hides:
        raise RuntimeError('run the garments stage first (it records what each garment hides)')
    gi = {g.index: g.name[5:] for g in hides}
    body_g = h.vertex_groups['body'].index
    n = len(h.data.vertices)
    in_body = np.zeros(n, bool)
    hidden = [set() for _ in range(n)]
    for v in h.data.vertices:
        for g in v.groups:
            if g.weight <= 0:
                continue
            if g.group == body_g:
                in_body[v.index] = True
            elif g.group in gi:
                hidden[v.index].add(gi[g.group])
    genitals = {i for i, m in enumerate(h.data.materials) if m and 'genital' in m.name.lower()}
    sig_of = {}
    for p in h.data.polygons:
        vs = list(p.vertices)
        if not all(in_body[i] for i in vs) or p.material_index in genitals:
            continue
        s = frozenset().union(*[hidden[i] for i in vs])
        sig_of[p.index] = s
    sigs = sorted(set(sig_of.values()), key=lambda s: (len(s), sorted(s)))
    skin_mat = next(m for m in h.data.materials if m and 'body' in m.name.lower())
    skin_src = bpy.path.abspath(skin_mat.node_tree.nodes['diffuseTexture'].image.filepath)
    tex, mean = skin_tex(skin_src, os.path.join(tmp, 'skin.jpg'))
    L = LOOKS[PAIRS[sex]]
    man['colors']['skin'] = hexc(mean * np.array(L['skin_tint']))
    skin_m = material('skin', tex, rough=0.55)
    # Bake the posed body once (masks off: the app does the hiding).
    for m in h.modifiers:
        if m.type == 'MASK':
            m.show_viewport = False
    full = bake(h, 'body_full')
    for m in h.modifiers:
        if m.type == 'MASK':
            m.show_viewport = True
    objs = []
    man['chunks'] = {}
    for i, s in enumerate(sigs):
        keep = {f for f, sg in sig_of.items() if sg == s}
        o = full.copy()
        o.data = full.data.copy()
        bpy.context.scene.collection.objects.link(o)
        bm = bmesh.new()
        bm.from_mesh(o.data)
        bm.faces.ensure_lookup_table()
        bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.index not in keep], context='FACES')
        bm.to_mesh(o.data)
        bm.free()
        name = f'chunk_{i}'
        o.name = name
        o.data.name = name
        set_material(o, skin_m)
        objs.append(o)
        man['chunks'][name] = sorted(s)
    remove(full)
    lash_src = bpy.data.objects.get(f'{h.name}.eyelashes02')
    lashes = bake(lash_src, 'lashes')
    ltex, _ = grey_tex(src_image(lash_src), os.path.join(tmp, 'lashes.png'), 512, alpha=True, level=0.5)
    set_material(lashes, material('lash', ltex, alpha=True, rough=0.7))
    objs.append(lashes)
    man['sizes']['body'] = export(objs, os.path.join(OUT, sex, 'body.glb'))
    for o in objs:
        remove(o)
    man['height'] = round(body_height(h), 4)
    eyes = bpy.data.objects.get(f'{h.name}.high-poly')
    ez = [(eyes.matrix_world @ v.co).z for v in eyes.data.vertices]
    man['eye_y'] = round(sum(ez) / len(ez), 4)
    write_manifest(sex, man)
    return {'chunks': len(sigs), 'size': man['sizes']['body']}


# ------------------------------------------------------------------ hair, brows, eyes

def hair(sex):
    h = ensure_base(sex)
    man = load_manifest(sex)
    tmp = os.path.join(TMP, sex)
    for item, src in HAIRS.items():
        obj = add_asset(h, asset(f'{src}/{src}.mhclo', 'hair'), 'Hair')
        baked = bake(obj, f'hair_{item}')
        tex, mean = grey_tex(src_image(obj), os.path.join(tmp, f'hair_{item}.png'), 1024, alpha=True, level=0.78)
        remove(obj)
        set_material(baked, material('hair', tex, alpha=True, rough=0.5))
        man['colors'][f'hair:{item}'] = hexc(mean)
        man['sizes'][f'hair_{item}'] = export([baked], os.path.join(OUT, sex, f'hair_{item}.glb'))
        remove(baked)
    write_manifest(sex, man)
    return list(HAIRS)


def brows(sex):
    h = ensure_base(sex)
    man = load_manifest(sex)
    tmp = os.path.join(TMP, sex)
    for item, src in BROWS.items():
        obj = add_asset(h, asset(f'{src}.mhclo', 'eyebrows'), 'Eyebrows')
        baked = bake(obj, f'brows_{item}')
        tex, mean = grey_tex(src_image(obj), os.path.join(tmp, f'brows_{item}.png'), 512, alpha=True, level=0.7)
        remove(obj)
        set_material(baked, material('brow', tex, alpha=True, rough=0.7))
        man['sizes'][f'brows_{item}'] = export([baked], os.path.join(OUT, sex, f'brows_{item}.glb'))
        remove(baked)
    write_manifest(sex, man)
    return list(BROWS)


def eyes(sex):
    h = ensure_base(sex)
    man = load_manifest(sex)
    src = bpy.data.objects.get(f'{h.name}.high-poly')
    folder = os.path.dirname(asset('brown.mhmat', 'eyes/materials'))
    for c in EYES:
        baked = bake(src, f'eyes_{c}')
        # The outer cornea shell maps to the transparent part of the sheet.
        a = pixels(os.path.join(folder, f'{c}_eye.png'), 512)
        tex = save(a, os.path.join(TMP, sex, f'eyes_{c}.png'))
        set_material(baked, material('eye', tex, alpha=True, rough=0.15))
        man['sizes'][f'eyes_{c}'] = export([baked], os.path.join(OUT, sex, f'eyes_{c}.glb'))
        remove(baked)
    write_manifest(sex, man)
    return EYES


# ------------------------------------------------------------------ run

def run(stage, sex):
    if stage == 'base':
        h = ensure_base(sex)
        return {'base': h.name, 'mods': [(m.name, m.type) for m in h.modifiers], 'mats': [m.name for m in h.data.materials if m]}
    if stage == 'garments':
        return {'garments': garments(sex, globals().get('PHLIO_ONLY', ('top', 'bottom', 'shoes', 'hat')))}
    if stage == 'body':
        return body(sex)
    if stage == 'hair':
        return {'hair': hair(sex)}
    if stage == 'brows':
        return {'brows': brows(sex)}
    if stage == 'eyes':
        return {'eyes': eyes(sex)}
    raise ValueError(stage)


PHLIO_RESULT = run(globals().get('PHLIO_STAGE', 'base'), globals().get('PHLIO_SEX', 'female'))
