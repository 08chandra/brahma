"""The viewer's own hands: skin, hoodie sleeves and the whole performance (lid, trackpad, phone, recoil)."""
import bpy, os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
from mathutils import Vector, Matrix

OUT = os.path.join(C.WORK, "hands")
FINGERS = range(1, 6)
BONES = ["lowerarm01", "lowerarm02", "wrist"] + [f"metacarpal{i}" for i in range(1, 5)] + [f"finger{f}-{k}" for f in FINGERS for k in (1, 2, 3)]
BI = {n: i for i, n in enumerate(BONES)}

# ---------------------------------------------------------------- rest pose

def euler(a):
    """(..., 3) XYZ Euler angles -> matrices, same convention as Blender."""
    (cx, cy, cz), (sx, sy, sz) = np.moveaxis(np.cos(a), -1, 0), np.moveaxis(np.sin(a), -1, 0)
    return np.stack([np.stack([cy * cz, sx * sy * cz - cx * sz, cx * sy * cz + sx * sz], -1),
                     np.stack([cy * sz, sx * sy * sz + cx * cz, cx * sy * sz - sx * cz], -1), np.stack([-sy, sx * cy, cx * cy], -1)], -2)

class Hand:
    """Forward kinematics and skinning of the right hand in numpy, for any batch of poses."""
    def __init__(s):
        s.d = dict(np.load(os.path.join(OUT, "rest.npz"))); s.head, s.B, s.par = s.d["head"], s.d["frame"], s.d["parent"]
    def fk(s, ang, loc, rot):
        """ang (B, bones, 3) local Euler angles; loc, rot = the wrist joint and the FOREARM frame. Returns R, t per bone."""
        G, P = [None] * len(BONES), [None] * len(BONES); E = euler(ang)
        for i, p in enumerate(s.par):
            if p < 0: G[i] = rot @ s.B[i] @ E[:, i]; P[i] = loc + rot @ s.head[i]
            else: G[i] = G[p] @ (s.B[p].T @ s.B[i]) @ E[:, i]; P[i] = P[p] + G[p] @ (s.B[p].T @ (s.head[i] - s.head[p]))
        G, P = np.stack(G, 1), np.stack(P, 1); R = G @ np.swapaxes(s.B, 1, 2)
        return R, P - np.einsum("bnij,nj->bni", R, s.head)
    @staticmethod
    def skin(R, t, co, W):
        use = np.flatnonzero(W.max(0) > 0); A = W[:, use].astype(np.float32) @ np.concatenate([R[:, use].reshape(len(R), len(use), 9), t[:, use]], -1).astype(np.float32)
        x, y, z = co.astype(np.float32).T[:, :, None]; return (A[..., [0, 3, 6]] * x + A[..., [1, 4, 7]] * y + A[..., [2, 5, 8]] * z + A[..., 9:]).astype(float)

# ---------------------------------------------------------------- performance
# One pose is 30 numbers; angles are radians, flexion positive, abduction and deviation positive towards the thumb.
P_ = {n: i for i, n in enumerate(["x", "y", "z", "yaw", "pitch", "roll", "wext", "wdev", "cup", "tflex", "ttwist", "tabd", "tmcp", "tip"]
                                 + [f"{a}{f}" for f in range(2, 6) for a in ("mcp", "abd", "pip", "dip")])}

def pose_arrays(p):
    """(B, NP) pose numbers -> joint angles (B, bones, 3), wrist position, forearm rotation, hand rotation."""
    z = np.zeros(len(p)); ang = np.zeros((len(p), len(BONES), 3)); g = lambda n: p[:, P_[n]]
    ang[:, BI["wrist"], 0], ang[:, BI["wrist"], 2] = g("wext"), g("wdev")
    ang[:, BI["metacarpal3"], 0], ang[:, BI["metacarpal4"], 0] = -.45 * g("cup"), -g("cup")
    ang[:, BI["finger1-1"]] = np.stack([-g("tflex"), g("ttwist"), g("tabd")], 1)
    ang[:, BI["finger1-2"], 0], ang[:, BI["finger1-3"], 0] = -g("tmcp"), -g("tip")
    for f in range(2, 6):
        ang[:, BI[f"finger{f}-1"], 0], ang[:, BI[f"finger{f}-1"], 2] = -g(f"mcp{f}"), g(f"abd{f}")
        ang[:, BI[f"finger{f}-2"], 0], ang[:, BI[f"finger{f}-3"], 0] = -g(f"pip{f}"), -g(f"dip{f}")
    e = lambda x, y, w: euler(np.stack([x, y, w], 1))
    hand = e(z, z, g("yaw")) @ e(g("pitch"), z, z) @ e(z, g("roll"), z)
    Bw = H_().B[BI["wrist"]]; fore = hand @ (Bw @ np.swapaxes(euler(ang[:, BI["wrist"]]), 1, 2) @ Bw.T)
    return ang, p[:, :3], fore, hand

_hand = None
def H_():
    global _hand
    if _hand is None: _hand = Hand()
    return _hand

# ---------------------------------------------------------------- objects
def make_rig(side, d, coll):
    """Fresh armature with the anatomical frames (mirrored in X for the left hand)."""
    m = np.array([1, 1, 1]) if side == "R" else np.array([-1, 1, 1])
    a = bpy.data.armatures.new("HandRig" + side); o = bpy.data.objects.new("HandRig" + side, a); coll.objects.link(o)
    vl = bpy.context.view_layer; vl.objects.active = o; o.select_set(True); bpy.ops.object.mode_set(mode="EDIT"); eb = []
    for i, n in enumerate(BONES):
        b = a.edit_bones.new(f"{n}.{side}"); b.head, b.tail = Vector(d["head"][i] * m), Vector(d["tail"][i] * m); b.align_roll(Vector(d["frame"][i][:, 2] * m))
        if d["parent"][i] >= 0: b.parent = eb[d["parent"][i]]
        eb.append(b)
    bpy.ops.object.mode_set(mode="OBJECT"); o.select_set(False)
    for p in o.pose.bones: p.rotation_mode = "XYZ"
    o.rotation_mode = "QUATERNION"; return o

def key_rig(rig, side, frames, p):
    """Writes solved poses as plain keyframes: the rig object is the wrist (forearm frame), bones hold the joint angles."""
    ang, loc, fore, _ = pose_arrays(p); m = 1 if side == "R" else -1; last = None
    if m < 0: loc = loc * [-1, 1, 1]; fore = fore * np.outer([-1, 1, 1], [-1, 1, 1]); ang = ang * [1, -1, -1]
    used = [i for i in range(len(BONES)) if np.abs(ang[:, i]).max() > 1e-6]
    for k, f in enumerate(frames):
        q = Matrix(fore[k].tolist()).to_quaternion()
        if last and last.dot(q) < 0: q = -q
        last = q; rig.location, rig.rotation_quaternion = loc[k], q
        rig.keyframe_insert("location", frame=f); rig.keyframe_insert("rotation_quaternion", frame=f)
        for i in used: b = rig.pose.bones[f"{BONES[i]}.{side}"]; b.rotation_euler = ang[k, i]; b.keyframe_insert("rotation_euler", frame=f)

def make_skin(side, d, rig, coll, mats=()):
    """The cage, skinned to our rig, subdivided after the pose so joints stay round."""
    m = 1 if side == "R" else -1; faces = d["f0"] if m > 0 else d["f0"][:, ::-1]
    me = bpy.data.meshes.new("Hand" + side); me.from_pydata((d["co0"] * [m, 1, 1]).tolist(), [], faces.tolist()); me.shade_smooth()
    uv = me.uv_layers.new(name="UVMap"); uv.data.foreach_set("uv", (d["uv0"] if m > 0 else d["uv0"][:, ::-1]).astype(np.float32).ravel())
    o = bpy.data.objects.new("Hand" + side, me); coll.objects.link(o); o.parent = rig
    for i, b in enumerate(BONES):
        g = o.vertex_groups.new(name=f"{b}.{side}"); w = d["W0"][:, i]
        for v in np.where(w > 1e-4)[0]: g.add([int(v)], float(w[v]), "REPLACE")
    for x in mats: me.materials.append(x)
    a = o.modifiers.new("Pose", "ARMATURE"); a.object = rig
    u = o.modifiers.new("Round", "SUBSURF"); u.levels = u.render_levels = 3
    return o

def build(mats=None):
    """Both hands, playing the baked performance: right on lid and trackpad, left on the lid and then round the phone."""
    coll = C.collection("Hands"); d = dict(np.load(os.path.join(OUT, "rest.npz"))); a = dict(np.load(os.path.join(OUT, "anim.npz")))
    mats = mats or [C.principled("Gauntlet", "#B9BDC2", .35, .9)] * 4
    for side, k in (("R", "R"), ("L", "L"), ("L", "G")):
        fr, p = a["fr" + k], a["p" + k]; rig = make_rig(side, d, coll); rig.name = "Rig" + k
        key_rig(rig, side, fr, p); o = make_skin(side, d, rig, coll, mats); o.name = "Hand" + k
        if k == "G":                                       # solved in the phone's own space, so it rides on the phone
            rig.parent = bpy.data.objects.get("PhoneRoot")
        C.visible(o, fr[0], fr[-1])
