"""Phlio emotes: an idle loop and 10 body animations for the HD avatars'
game_engine rig (MPFB), keyframed from code. All clips key every bone and
start/end in the relaxed idle pose, so the app can blend between them.

Conventions (Blender armature space: Z up, the figure faces -Y, its left
is +X), measured on the rig:
  upperarm: +Y lowers the left arm (mirror: -Y the right); -X lifts either
  arm forward. lowerarm / fingers: local +X bends / curls.
  head, neck, spine: +X nods / bends forward; Z turns; Y tilts sideways.

Run inside Blender after export_hd.ensure_base(sex):
    build_actions(bpy.data.objects['Phlio_F_rig'])
"""
import math
import bpy
import mathutils

FPS = 30
SIDES = (('l', 1), ('r', -1))
FINGERS = ('index', 'middle', 'ring', 'pinky')


def _world_q(pb, ops):
    """Rotation in armature space (about the bone's rest frame) as a local quaternion."""
    ml = pb.bone.matrix_local.to_3x3()
    R = mathutils.Matrix.Identity(3)
    for axis, deg in ops:
        R = mathutils.Matrix.Rotation(math.radians(deg), 3, axis) @ R
    return (ml.inverted() @ R @ ml).to_quaternion()


def _local_q(ops):
    q = mathutils.Quaternion()
    for axis, deg in ops:
        q = q @ mathutils.Quaternion(mathutils.Vector({'X': (1, 0, 0), 'Y': (0, 1, 0), 'Z': (0, 0, 1)}[axis]), math.radians(deg))
    return q


class Pose(dict):
    """bone -> {'w': [(axis, deg)], 'l': [(axis, deg)]}; '_loc' -> root offset (x, y, z)."""

    def w(self, bone, axis, deg):
        self.setdefault(bone, {'w': [], 'l': []})['w'].append((axis, deg))
        return self

    def l(self, bone, axis, deg):
        self.setdefault(bone, {'w': [], 'l': []})['l'].append((axis, deg))
        return self

    def reach(self, s, x, y, z, pole):
        """Put side s's hand at (x, y, z) (armature space, female scale),
        elbow towards `pole` (two-bone IK, baked when keyed)."""
        self.setdefault('_ik', {})[s] = ((x, y, z), pole)
        return self

    def loc(self, x=0.0, y=0.0, z=0.0):
        self['_loc'] = (x, y, z)
        return self

    def copy(self):
        p = Pose()
        for k, v in self.items():
            p[k] = dict(v) if k == '_ik' else v if k == '_loc' else {'w': list(v['w']), 'l': list(v['l'])}
        return p

    # ---- helpers
    def arm(self, s, down=0.0, fwd=0.0, twist=0.0):
        sg = dict(SIDES)[s]
        if down:
            self.w(f'upperarm_{s}', 'Y', sg * down)
        if fwd:
            self.w(f'upperarm_{s}', 'X', -fwd)
        if twist:
            self.l(f'upperarm_{s}', 'Y', sg * twist)
        return self

    def elbow(self, s, bend, twist=0.0):
        self.l(f'lowerarm_{s}', 'X', bend)
        if twist:
            self.l(f'lowerarm_{s}', 'Y', dict(SIDES)[s] * twist)
        return self

    def hand(self, s, bend=0.0, side=0.0):
        if bend:
            self.l(f'hand_{s}', 'X', bend)
        if side:
            self.l(f'hand_{s}', 'Z', dict(SIDES)[s] * side)
        return self

    def curl(self, s, amount, thumb=None):
        for f in FINGERS:
            for j, k in (('01', 0.8), ('02', 1.0), ('03', 0.8)):
                self.l(f'{f}_{j}_{s}', 'X', amount * k)
        t = amount * 0.5 if thumb is None else thumb
        for j in ('02', '03'):
            self.l(f'thumb_{j}_{s}', 'X', t)
        return self

    def shoulder(self, s, up):
        self.w(f'clavicle_{s}', 'Y', -dict(SIDES)[s] * up)
        return self

    def spine(self, bend=0.0, turn=0.0, tilt=0.0):
        for b, k in (('spine_01', 0.3), ('spine_02', 0.35), ('spine_03', 0.35)):
            if bend:
                self.w(b, 'X', bend * k)
            if turn:
                self.w(b, 'Z', turn * k)
            if tilt:
                self.w(b, 'Y', tilt * k)
        return self

    def head(self, nod=0.0, turn=0.0, tilt=0.0):
        for b, k in (('neck_01', 0.4), ('head', 0.6)):
            if nod:
                self.w(b, 'X', nod * k)
            if turn:
                self.w(b, 'Z', turn * k)
            if tilt:
                self.w(b, 'Y', tilt * k)
        return self

    def knee(self, s, bend):
        self.w(f'thigh_{s}', 'X', -bend * 0.5)
        self.l(f'calf_{s}', 'X', bend)
        self.l(f'foot_{s}', 'X', -bend * 0.5)
        return self


def relaxed():
    """The idle base: arms down by the sides, soft elbows and fingers."""
    p = Pose()
    for s, _ in SIDES:
        p.arm(s, down=33).elbow(s, 10).curl(s, 14, thumb=6)
    return p


def P(fn=None):
    p = relaxed()
    return fn(p) or p if fn else p


# ------------------------------------------------------------------ the clips
# Each clip: list of (time in seconds, Pose).

def idle():
    keys = []
    for t in (0, 1.0, 2.0, 3.0, 4.0):
        b = math.sin(t / 4.0 * 2 * math.pi)
        p = relaxed().spine(bend=-1.2 * b).head(nod=1.0 * b, turn=2.0 * math.sin(t / 4.0 * math.pi * 2 + 1))
        p.shoulder('l', 0.8 * (b + 1)).shoulder('r', 0.8 * (b + 1))
        keys.append((t, p))
    return keys


def wave():
    def up(swing):
        p = relaxed()
        p.reach('r', -0.40, -0.08, 1.60, pole=(-0.65, 0.25, 1.05)).hand('r', side=swing, bend=-8).curl('r', 4, thumb=2)
        return p.head(tilt=-6, turn=-8)
    keys = [(0, relaxed()), (0.3, up(0))]
    t = 0.3
    for i in range(6):
        t += 0.2
        keys.append((t, up(24 if i % 2 == 0 else -24)))
    keys += [(t + 0.25, up(0)), (t + 0.65, relaxed())]
    return keys


def clap():
    def pose(gap):
        p = relaxed()
        for s, sg in SIDES:
            p.reach(s, sg * (0.032 + gap), -0.27, 1.10, pole=(sg * 0.55, 0.15, 0.90)).hand(s, side=-12).curl(s, 6, thumb=4)
        return p.head(nod=5)
    keys = [(0, relaxed()), (0.3, pose(0.10))]
    t = 0.3
    for i in range(4):
        keys += [(t + 0.12, pose(0.0)), (t + 0.26, pose(0.10))]
        t += 0.26
    keys += [(t + 0.5, relaxed())]
    return keys


def cheer():
    def pose(lift, bounce):
        p = relaxed()
        for s, _ in SIDES:
            p.arm(s, down=-lift, fwd=10).elbow(s, 18).curl(s, 85, thumb=40)
        return p.head(nod=-10).loc(z=bounce)
    keys = [(0, relaxed()), (0.25, pose(125, 0))]
    t = 0.25
    for i in range(3):
        keys += [(t + 0.15, pose(132, 0.025)), (t + 0.3, pose(125, 0))]
        t += 0.3
    keys += [(t + 0.45, relaxed())]
    return keys


def thumbs_up():
    def pose(nod):
        p = relaxed()
        p.reach('r', -0.17, -0.33, 1.13, pole=(-0.55, 0.2, 0.85)).curl('r', 92, thumb=-20).hand('r', side=-30)
        return p.head(nod=nod, tilt=-4)
    return [(0, relaxed()), (0.35, pose(0)), (0.6, pose(8)), (0.8, pose(-2)), (1.0, pose(8)), (1.25, pose(0)),
            (1.6, pose(0)), (2.0, relaxed())]


def shrug():
    def pose(k):
        p = relaxed()
        for s, sg in SIDES:
            p.shoulder(s, 14 * k).curl(s, 8, thumb=2)
            if k > 0:
                p.reach(s, sg * 0.31, -0.21, 0.99, pole=(sg * 0.35, 0.45, 0.95)).hand(s, bend=-20)
                p.l(f'lowerarm_{s}', 'Y', -sg * 70)
        return p.head(tilt=8 * k, nod=-3 * k)
    return [(0, relaxed()), (0.35, pose(1)), (0.8, pose(1)), (1.0, pose(1)), (1.15, pose(1)), (1.6, relaxed())]


def dance():
    keys = []
    for i in range(9):
        t = i * 0.4
        s = 1 if i % 2 == 0 else -1
        p = relaxed()
        p.loc(x=0.035 * s, z=-0.015 if i % 2 else 0.0)
        p.w('pelvis', 'Y', 5 * s).spine(tilt=-7 * s, turn=10 * s)
        p.reach('l', 0.16, -0.24 - 0.07 * s, 1.08 + 0.05 * s, pole=(0.55, 0.15, 0.85)).curl('l', 70, thumb=30)
        p.reach('r', -0.16, -0.24 + 0.07 * s, 1.08 - 0.05 * s, pole=(-0.55, 0.15, 0.85)).curl('r', 70, thumb=30)
        p.knee('l' if s > 0 else 'r', 20)
        p.head(nod=5 if i % 2 else -3, tilt=6 * s)
        keys.append((t, p if 0 < i < 8 else relaxed()))
    return keys


def bow():
    def pose(k):
        p = relaxed().spine(bend=42 * k).head(nod=14 * k)
        for s, _ in SIDES:
            p.arm(s, down=6 * k, fwd=-6 * k)
        return p
    return [(0, relaxed()), (0.5, pose(1)), (1.2, pose(1)), (1.8, relaxed())]


def salute():
    def pose():
        p = relaxed()
        p.reach('r', -0.075, -0.115, 1.535, pole=(-0.55, -0.05, 1.30)).hand('r', bend=-5, side=-15).curl('r', 2, thumb=0)
        return p.head(nod=-4)
    return [(0, relaxed()), (0.35, pose()), (1.4, pose()), (1.9, relaxed())]


def heart_hands():
    def pose(k):
        p = relaxed()
        for s, sg in SIDES:
            p.reach(s, sg * 0.035, -0.25, 1.19 + 0.01 * k, pole=(sg * 0.6, 0.1, 1.0)).hand(s, bend=-30).curl(s, 55, thumb=15)
        return p.head(tilt=-6)
    return [(0, relaxed()), (0.45, pose(1)), (1.0, pose(1)), (1.2, pose(0)), (1.4, pose(1)), (1.65, pose(1)), (2.1, relaxed())]


def laugh():
    keys = [(0, relaxed())]
    for i in range(8):
        t = 0.2 + i * 0.18
        k = 1 if i % 2 == 0 else 0.6
        p = relaxed().spine(bend=-8 * k).head(nod=-18 * k, tilt=4 * k)
        p.reach('l', 0.06, -0.17, 1.00, pole=(0.55, 0.2, 1.0)).curl('l', 20)
        p.shoulder('l', 6 * k).shoulder('r', 6 * k).loc(z=0.006 * k)
        keys.append((t, p))
    keys.append((0.2 + 8 * 0.18 + 0.4, relaxed()))
    return keys


EMOTES = {
    'idle': idle, 'wave': wave, 'clap': clap, 'cheer': cheer, 'thumbs_up': thumbs_up, 'shrug': shrug,
    'dance': dance, 'bow': bow, 'salute': salute, 'heart_hands': heart_hands, 'laugh': laugh,
}


# ------------------------------------------------------------------ baking

def _ik_constraint(rig, s):
    pb = rig.pose.bones[f'lowerarm_{s}']
    c = pb.constraints.get('phlio_ik')
    if c is None:
        tgt = bpy.data.objects.get(f'phlio_ik_{s}') or bpy.data.objects.new(f'phlio_ik_{s}', None)
        pole = bpy.data.objects.get(f'phlio_pole_{s}') or bpy.data.objects.new(f'phlio_pole_{s}', None)
        for o in (tgt, pole):
            if o.name not in bpy.context.scene.collection.objects:
                bpy.context.scene.collection.objects.link(o)
        c = pb.constraints.new('IK')
        c.name = 'phlio_ik'
        c.target, c.pole_target = tgt, pole
        c.chain_count = 2
        c.pole_angle = math.radians(-90)
    return c


def apply_pose(rig, pose, scale=1.0):
    for pb in rig.pose.bones:
        pb.rotation_mode = 'QUATERNION'
        ops = pose.get(pb.name)
        q = mathutils.Quaternion()
        if ops:
            q = _world_q(pb, ops['w']) @ _local_q(ops['l'])
        pb.rotation_quaternion = q
        pb.location = (0, 0, 0)
    root = rig.pose.bones['Root']
    x, y, z = pose.get('_loc', (0.0, 0.0, 0.0))
    ml = root.bone.matrix_local.to_3x3()
    root.location = ml.inverted() @ mathutils.Vector((x, y, z))
    for s, _ in SIDES:
        c = _ik_constraint(rig, s)
        c.mute = True
    ik = pose.get('_ik', {})
    if not ik:
        bpy.context.view_layer.update()
        return
    mw = rig.matrix_world
    for s, (t, pole) in ik.items():
        c = _ik_constraint(rig, s)
        c.mute = False
        c.target.location = mw @ (mathutils.Vector(t) * scale)
        c.pole_target.location = mw @ (mathutils.Vector(pole) * scale)
    bpy.context.view_layer.update()
    # Read the solved arm back as plain rotations, then switch IK off.
    solved = {}
    for s in ik:
        for b in (f'upperarm_{s}', f'lowerarm_{s}'):
            pb = rig.pose.bones[b]
            solved[b] = rig.convert_space(pose_bone=pb, matrix=pb.matrix, from_space='POSE', to_space='LOCAL')
    for s in ik:
        _ik_constraint(rig, s).mute = True
    for b in (f'upperarm_{s}' for s in ik):
        rig.pose.bones[b].matrix_basis = solved[b]
        bpy.context.view_layer.update()
    for b in (f'lowerarm_{s}' for s in ik):
        pb = rig.pose.bones[b]
        extra = pose.get(b, {'l': []})['l']
        pb.matrix_basis = solved[b]
        if extra:  # forearm twist etc. on top of the solve
            pb.rotation_quaternion = pb.rotation_quaternion @ _local_q([e for e in extra if e[0] == 'Y'])
    bpy.context.view_layer.update()


def action_name(rig, emote):
    return f'{rig.name}|{emote}'


def build_actions(rig, names=None):
    """One action per emote, every bone keyed at every key time. Hand
    targets are written at the female size and scaled by head height."""
    made = []
    scale = rig.data.bones['head'].head_local.z / 1.45
    if rig.animation_data is None:
        rig.animation_data_create()
    for name in (names or EMOTES):
        old = bpy.data.actions.get(action_name(rig, name))
        if old:
            bpy.data.actions.remove(old)
        act = bpy.data.actions.new(action_name(rig, name))
        act.use_fake_user = True
        rig.animation_data.action = act
        for t, pose in EMOTES[name]():
            f = 1 + round(t * FPS)
            apply_pose(rig, pose, scale)
            for pb in rig.pose.bones:
                pb.keyframe_insert('rotation_quaternion', frame=f)
                if pb.name == 'Root':
                    pb.keyframe_insert('location', frame=f)
        made.append((name, act.frame_range[1]))
    rig.animation_data.action = None
    apply_pose(rig, relaxed(), scale)
    for s, _ in SIDES:
        pb = rig.pose.bones[f'lowerarm_{s}']
        c = pb.constraints.get('phlio_ik')
        if c:
            pb.constraints.remove(c)
    for n in ('phlio_ik_l', 'phlio_ik_r', 'phlio_pole_l', 'phlio_pole_r'):
        o = bpy.data.objects.get(n)
        if o:
            bpy.data.objects.remove(o, do_unlink=True)
    return made
