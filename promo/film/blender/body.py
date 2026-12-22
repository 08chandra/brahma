"""The knight's body: a real man's proportions (body_make.py), posed joint by joint so that nothing can stretch, and thickened to the bulk of plate armour.

A pose is a set of joint targets. Limbs are solved as two rigid bones with a hinge in the middle: a hand or foot that is out of reach stays out of reach.
Everything is plain numpy; rig.py puts the points into a mesh. World: he looks along +Y, his right side is +X, metres."""
import numpy as np
V = lambda *a: np.array(a, float)
unit = lambda v: v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)

def basis(y, hint):
    """Axes of a bone: y along it, z as close to hint as it gets."""
    y = unit(y); z = unit(hint - y * (hint @ y)); return np.stack([np.cross(y, z), y, z], 1)
def turn(axis, deg):
    a = unit(V(*axis)); c, s = np.cos(np.radians(deg)), np.sin(np.radians(deg)); K = np.array([[0, -a[2], a[1]], [a[2], 0, -a[0]], [-a[1], a[0], 0]]); return np.eye(3) + s * K + (1 - c) * K @ K
def two_bone(a, c, la, lb, pole):
    """Middle joint between a and c for bones of length la and lb, bent towards pole; and where the far end really gets to."""
    d = c - a; L = np.linalg.norm(d); r = min(max(L, abs(la - lb) + .01), (la + lb) * .995); y = d / L; p = unit(pole - y * (pole @ y)); x = (la ** 2 - lb ** 2 + r ** 2) / (2 * r)
    return a + y * x + p * np.sqrt(max(la ** 2 - x ** 2, 0)), a + y * r

class Body:
    def __init__(s, file):
        d = np.load(file); s.co, s.W, s.faces, s.names, s.par = d["co"], d["W"], d["faces"], list(d["bones"]), d["parent"]; s.i = {n: k for k, n in enumerate(s.names)}; s.head, s.tail = d["head"], d["tail"]
        s.co = s.co + s.normals(s.co) * s.bulk()[:, None]
        s.len = {n: np.linalg.norm(s.to(n) - s.head[s.i[n]]) for n in s.i}
    NEXT = {"upperarm": "lowerarm", "lowerarm": "hand", "thigh": "calf", "calf": "foot", "foot": "ball", "clavicle": "upperarm"}
    def to(s, n):
        """Where a bone ends: at the next joint, not at the end of the drawn bone."""
        b, _, side = n.rpartition("_"); return s.head[s.i[f"{s.NEXT[b]}_{side}"]] if b in s.NEXT else s.tail[s.i[n]]
    def normals(s, co):
        q = co[s.faces]; n = np.cross(q[:, 2] - q[:, 0], q[:, 3] - q[:, 1]); N = np.zeros_like(co)
        for k in range(4): np.add.at(N, s.faces[:, k], n)
        return unit(N)
    def bulk(s):
        """How far the plates stand off the body, by body part."""
        t = {"pelvis": .022, "spine_01": .022, "spine_02": .024, "spine_03": .026, "clavicle": .020, "neck": .012, "upperarm": .010, "lowerarm": .009, "thigh": .012, "calf": .011, "foot": .012, "ball": .010}
        return s.W @ np.array([next((v for k, v in t.items() if n.startswith(k)), 0) for n in s.names])
    def pose(s, hip, lean, wrist, foot, elbow, knee, shrug=(0, 0), lift=(0, 0), look=V(0, 1, 0)):
        """hip: where the middle of the pelvis is. lean: degrees forward for (pelvis, lower back, middle back, chest). wrist, foot (ankle), elbow, knee: dicts R / L of targets and bending directions.
        shrug: degrees each collar bone is raised (R, L); lift: degrees it is swung forward. Returns the skin and the joints (dict name -> place)."""
        R = {n: np.eye(3) for n in s.i}; P = {}; chain = ["pelvis", "spine_01", "spine_02", "spine_03"]; a = 0; mid = (s.head[s.i["thigh_l"]] + s.head[s.i["thigh_r"]]) / 2
        for n, g in zip(chain, lean): a += g; R[n] = turn((-1, 0, 0), a)
        P["pelvis"] = hip + R["pelvis"] @ (s.head[s.i["pelvis"]] - mid); at = lambda n, p: P[p] + R[p] @ (s.head[s.i[n]] - s.head[s.i[p]])
        for n, p in zip(chain[1:], chain): P[n] = at(n, p)
        P["neck_01"] = at("neck_01", "spine_03"); up = unit(look); R["neck_01"] = turn((-1, 0, 0), a * .5); J = {"neck": P["neck_01"], "chest": P["spine_03"]}
        for k, side, sx in ((0, "r", 1), (1, "l", -1)):
            K = side.upper(); c, u, f, h = (f"{b}_{side}" for b in ("clavicle", "upperarm", "lowerarm", "hand")); P[c] = at(c, "spine_03"); R[c] = R["spine_03"] @ turn((0, -sx, 0), shrug[k]) @ turn((0, 0, sx), lift[k]); P[u] = P[c] + R[c] @ (s.head[s.i[u]] - s.head[s.i[c]])
            e, w = two_bone(P[u], wrist[K], s.len[u], s.len[f], elbow[K]); s.bone(R, P, u, P[u], e, elbow[K]); s.bone(R, P, f, e, w, elbow[K]); J.update({"shoulder" + K: P[u], "elbow" + K: e, "wrist" + K: w, "collar" + K: P[c]})
            t, q, o, b = (f"{n}_{side}" for n in ("thigh", "calf", "foot", "ball")); P[t] = at(t, "pelvis"); kn, an = two_bone(P[t], foot[K], s.len[t], s.len[q], knee[K]); s.bone(R, P, t, P[t], kn, knee[K]); s.bone(R, P, q, kn, an, knee[K])
            P[o] = an; yaw = np.degrees(np.arctan2(knee[K][0], max(knee[K][1], .2))); R[o] = R[b] = turn((0, 0, -1), yaw); P[b] = an + R[o] @ (s.head[s.i[b]] - s.head[s.i[o]]); J.update({"hip" + K: P[t], "knee" + K: kn, "ankle" + K: an})
        n = len(s.names); RR, T = np.zeros((n, 3, 3)), np.zeros((n, 3))
        for i, name in enumerate(s.names):
            j = i
            while s.names[j] not in P and s.par[j] >= 0: j = s.par[j]
            q = s.names[j]; RR[i] = R[q] if q in P else np.eye(3); T[i] = (P[q] if q in P else 0 * hip) - RR[i] @ s.head[j]
        A = s.W @ np.concatenate([RR.reshape(n, 9), T], 1); x, y, z = s.co.T[:, :, None]; return A[:, [0, 3, 6]] * x + A[:, [1, 4, 7]] * y + A[:, [2, 5, 8]] * z + A[:, 9:], J
    def bone(s, R, P, n, a, b, hint):
        """Turns bone n so that it runs from a to b with its hinge side towards hint."""
        i = s.i[n]; arm = n.startswith(("upperarm", "lowerarm")); rest = V(0, -1, 0) if arm else V(0, 1, 0); P[n] = a; R[n] = basis(b - a, hint) @ basis(s.to(n) - s.head[i], rest).T
