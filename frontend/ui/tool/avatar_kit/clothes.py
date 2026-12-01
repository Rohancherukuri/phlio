"""Tops, bottoms and shoes: soft shells around the body, split so sleeves
move with the arms."""
import numpy as np
from sdf import *
from rig import *
import body as B
from export import Part

TOPS = ['tee', 'hoodie', 'shirt', 'jacket', 'sweater', 'dress', 'kurta']
BOTTOMS = ['shorts', 'trousers', 'joggers', 'skirt']
SHOES = ['sneakers', 'boots', 'sandals']

STEP = 0.0035


def above(y):
    return plane([0, -1, 0], -y)  # inside where y > y0


def below(y):
    return plane([0, 1, 0], y)  # inside where y < y0


def neck_hole(r=0.070):
    return cylinder_y([0, 0.62, -0.008], r, 0.11)


def torso_shell(t=0.017, hem=0.285):
    body = B.torso()
    outer = intersect(offset(body, t), above(hem), k=0.008)
    return subtract(subtract(outer, offset(body, 0.003), k=0.004), neck_hole(), k=0.01)


def sleeve(sx, length, t=0.016, cuff=0.0):
    """Shell over the arm from the shoulder; length 0..1 along shoulder->wrist."""
    a = arm_path(sx)
    arm = B.arm(sx)
    # Cut perpendicular to the arm at the sleeve end.
    total = np.linalg.norm(a[1] - a[0]) + np.linalg.norm(a[2] - a[1])
    d = length * total
    l1 = np.linalg.norm(a[1] - a[0])
    if d <= l1:
        end = a[0] + (a[1] - a[0]) * d / l1
        axis = (a[1] - a[0]) / l1
    else:
        end = a[1] + (a[2] - a[1]) * (d - l1) / np.linalg.norm(a[2] - a[1])
        axis = (a[2] - a[1]) / np.linalg.norm(a[2] - a[1])
    cut = plane(axis, axis @ end)
    shell_ = intersect(offset(arm, t), cut, k=0.007)
    shell_ = subtract(shell_, offset(arm, 0.003), k=0.004)
    out = shell_
    if cuff:
        ring = intersect(offset(arm, t + 0.004), plane(-axis, -(axis @ end) + cuff), cut)
        out = union(out, subtract(ring, offset(arm, 0.002)))
    return out, end


def arm_box(sx):
    return ([min(sx * 0.07, sx * 0.31), 0.16, -0.09], [max(sx * 0.07, sx * 0.31), 0.60, 0.12])


TORSO_BOX = ([-0.24, 0.10, -0.24], [0.24, 0.70, 0.22])


def top_part(kind):
    p = Part()
    add_t = lambda slot, f, target=6000, box=TORSO_BOX: p.add('rig:torso', slot, mesh(f, *box, STEP, target=target, smooth=4), [0, 0, 0])
    sleeves = {'tee': 0.42, 'dress': 0.30}.get(kind, 0.93)
    if kind == 'tee':
        add_t('cloth', torso_shell(0.016, 0.280))
        add_t('accent', subtract(torus([0, 0.578, -0.006], 0.072, 0.010), offset(B.torso(), 0.0)), 1500)
    elif kind == 'hoodie':
        body = torso_shell(0.020, 0.265)
        pocket = intersect(box([0, 0.335, 0.11], [0.085, 0.045, 0.05], r=0.02), offset(B.torso(), 0.030))
        add_t('cloth', union(body, subtract(pocket, offset(B.torso(), 0.012)), k=0.006))
        hood = subtract(intersect(ellipsoid([0, 0.585, -0.075], [0.13, 0.075, 0.10]), above(0.52)),
                        ellipsoid([0, 0.60, -0.050], [0.10, 0.07, 0.085]))
        add_t('cloth', subtract(hood, offset(B.torso(), 0.004)), 3000)
        strings = union(*[round_cone([sx * 0.032, 0.540, 0.105], [sx * 0.036, 0.455, 0.122], 0.006, 0.005) for sx in (-1, 1)])
        add_t('accent', strings, 600)
    elif kind == 'shirt':
        add_t('cloth', torso_shell(0.016, 0.280))
        collar = union(*[intersect(ellipsoid([sx * 0.045, 0.565, 0.065], [0.055, 0.030, 0.045]), above(0.535)) for sx in (-1, 1)])
        add_t('accent', subtract(collar, offset(B.torso(), 0.012)), 1500)
        buttons = union(*[sphere([0, y, B_front(y) + 0.015], 0.0085) for y in (0.49, 0.43, 0.37, 0.31)])
        add_t('accent', buttons, 800)
    elif kind == 'jacket':
        shell_ = torso_shell(0.022, 0.270)
        opening = box([0, 0.40, 0.20], [0.032, 0.20, 0.12], r=0.0)
        add_t('cloth', subtract(shell_, opening, k=0.006))
        add_t('accent', torso_shell(0.010, 0.290), 4000)  # the tee underneath
        lapels = union(*[round_cone([sx * 0.055, 0.540, 0.090], [sx * 0.030, 0.430, 0.130], 0.016, 0.006) for sx in (-1, 1)])
        add_t('cloth', subtract(lapels, offset(B.torso(), 0.012)), 1500)
    elif kind == 'sweater':
        add_t('cloth', torso_shell(0.020, 0.290))
        rib = union(intersect(offset(B.torso(), 0.023), above(0.272), below(0.300)),
                    subtract(torus([0, 0.578, -0.006], 0.068, 0.013), offset(B.torso(), 0.0)))
        add_t('cloth', subtract(rib, offset(B.torso(), 0.002)), 3000)
    elif kind in ('dress', 'kurta'):
        hem = 0.15 if kind == 'dress' else 0.17
        bottom_r = 0.235 if kind == 'dress' else 0.19
        top_ = torso_shell(0.016, 0.33)
        skirt = intersect(round_cone([0, 0.36, 0.0], [0, hem, 0.0], 0.175, bottom_r), above(hem), below(0.37), k=0.012)
        skirt = subtract(skirt, round_cone([0, 0.37, 0.0], [0, hem - 0.02, 0.0], 0.16, bottom_r - 0.012), k=0.004)
        add_t('cloth', union(top_, skirt, k=0.03), 7000)
        if kind == 'kurta':
            placket = intersect(box([0, 0.47, 0.13], [0.014, 0.065, 0.06]), offset(B.torso(), 0.022))
            add_t('accent', subtract(placket, offset(B.torso(), 0.010)), 800)
    else:
        raise ValueError(kind)
    for sx, name, piv in ((-1, 'rig:armL', ARM_L), (1, 'rig:armR', ARM_R)):
        f, _ = sleeve(sx, sleeves, 0.018 if kind in ('hoodie', 'sweater', 'jacket') else 0.015,
                      cuff=0.018 if kind in ('hoodie', 'sweater') else 0.0)
        p.add(name, 'cloth', mesh(f, *arm_box(sx), 0.003, target=2500, smooth=4), piv)
    return p


def B_front(y):
    """z of the torso front at height y (centre line)."""
    return surface_z(B.torso(), [0.0], [y], 0.4, -0.2)[0]


def bottom_part(kind):
    p = Part()
    legs = union(B.leg(-1), B.leg(1), k=0.02)
    hips = intersect(B.torso(), below(0.37))
    lower = union(legs, hips, k=0.02)
    if kind == 'skirt':
        skirt = intersect(round_cone([0, 0.37, 0], [0, 0.17, 0], 0.168, 0.215), above(0.17), below(0.37), k=0.012)
        skirt = subtract(skirt, round_cone([0, 0.375, 0], [0, 0.15, 0], 0.152, 0.203), k=0.004)
        band = subtract(intersect(offset(B.torso(), 0.020), above(0.335), below(0.37)), offset(B.torso(), 0.0))
        p.add('rig:legs', 'pants', mesh(union(skirt, band, k=0.01), [-0.26, 0.12, -0.25], [0.26, 0.40, 0.25], STEP, 6000), [0, 0, 0])
        return p
    end = {'shorts': 0.20, 'trousers': 0.085, 'joggers': 0.10}[kind]
    # Thinner than any top (which covers the waistband).
    t = 0.011 if kind != 'joggers' else 0.013
    shell_ = subtract(intersect(offset(lower, t), above(end), below(0.37), k=0.007), offset(lower, 0.003), k=0.004)
    p.add('rig:legs', 'pants', mesh(shell_, [-0.20, 0.05, -0.17], [0.20, 0.40, 0.17], STEP, 7000), [0, 0, 0])
    if kind == 'joggers':
        cuff = subtract(intersect(offset(lower, 0.022), above(0.075), below(0.105)), offset(lower, 0.002))
        p.add('rig:legs', 'accent', mesh(cuff, [-0.18, 0.05, -0.12], [0.18, 0.13, 0.14], 0.003, 2500), [0, 0, 0])
    return p


def shoe_part(kind):
    p = Part()
    feet = union(B.foot(-1), B.foot(1), *[round_cone(B.leg_path(sx)[2], B.leg_path(sx)[2] + [0, -0.03, 0], 0.054, 0.054) for sx in (-1, 1)])
    box_ = ([-0.18, -0.02, -0.10], [0.18, 0.20, 0.18])
    if kind == 'sandals':
        sole = intersect(offset(feet, 0.010), below(0.016), above(-0.004))
        straps = union(*[torus([sx * 0.084, 0.050, z], 0.058, 0.008, axis='z') for sx in (-1, 1) for z in (0.06,)],
                       *[torus([sx * 0.084, 0.072, -0.01], 0.056, 0.008, axis='y') for sx in (-1, 1)])
        straps = intersect(straps, above(0.012))
        p.add('rig:legs', 'sole', mesh(sole, *box_, 0.003, 3000), [0, 0, 0])
        p.add('rig:legs', 'shoe', mesh(subtract(straps, feet), *box_, 0.0025, 2500), [0, 0, 0])
        return p
    top = 0.105 if kind == 'sneakers' else 0.165
    shoe = subtract(intersect(offset(feet, 0.014), above(0.012), below(top), k=0.007), offset(feet, 0.003), k=0.004)
    if kind == 'boots':
        shaft = subtract(intersect(union(*[round_cone(B.leg_path(sx)[2] + [0, 0.10, 0], B.leg_path(sx)[2], 0.068, 0.068) for sx in (-1, 1)]), below(top), above(0.06)),
                         union(*[round_cone(B.leg_path(sx)[2] + [0, 0.12, 0], B.leg_path(sx)[2], 0.054, 0.054) for sx in (-1, 1)]))
        shoe = union(shoe, shaft, k=0.01)
    sole = intersect(offset(feet, 0.018), below(0.022), above(-0.002))
    p.add('rig:legs', 'shoe', mesh(shoe, *box_, 0.003, 5000), [0, 0, 0])
    p.add('rig:legs', 'sole', mesh(sole, *box_, 0.003, 2500), [0, 0, 0])
    if kind == 'sneakers':
        stripe = intersect(offset(feet, 0.0165), above(0.040), below(0.052), plane([0, 0, -1], -0.0))
        p.add('rig:legs', 'accent', mesh(subtract(stripe, offset(feet, 0.010)), *box_, 0.0025, 2000), [0, 0, 0])
    return p
