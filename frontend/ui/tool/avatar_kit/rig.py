"""Proportions and pivots of the Phlio avatar (Y up, +Z forward, feet at 0,
about 1 unit tall). Keep in sync with avatar_kit.dart."""
import numpy as np

HEAD_PIVOT = np.array([0.0, 0.585, 0.0])   # neck: head turns / nods here
SHOULDER = 0.152                           # shoulder pivot x
SHOULDER_Y = 0.515
ARM_L = np.array([-SHOULDER, SHOULDER_Y, 0.0])  # viewer's left
ARM_R = np.array([SHOULDER, SHOULDER_Y, 0.0])

HEAD_C = np.array([0.0, 0.80, 0.0])        # centre of the cranium
EYE_Y = 0.792
EYE_X = 0.074
BROW_Y = 0.862
NOSE_Y = 0.745
MOUTH_Y = 0.688
EAR = np.array([0.183, 0.772, -0.012])


def arm_path(sx):
    """Shoulder -> elbow -> wrist -> hand centre for side sx (-1 / +1)."""
    return [
        np.array([sx * 0.150, 0.515, 0.000]),
        np.array([sx * 0.212, 0.392, 0.008]),
        np.array([sx * 0.243, 0.282, 0.030]),
        np.array([sx * 0.252, 0.228, 0.040]),
    ]


def leg_path(sx):
    return [
        np.array([sx * 0.074, 0.305, 0.000]),
        np.array([sx * 0.080, 0.180, 0.004]),
        np.array([sx * 0.082, 0.072, 0.006]),
    ]
