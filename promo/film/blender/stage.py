"""The night stage: the knight's desk on the plain under the eclipse, as a plain grey layout, with one camera per shot.

blender -b -P promo/film/blender/stage.py -- --shot okra --at 0,1 [--size 1080] --out DIR
--at: how far into the shot, 0 = its first frame, 1 = its last. Writes DIR/SHOT_AT.png and, in DIR/SHOT_AT.json, where the corners of both
screens, the eclipse and the horizon are in the picture. Nothing here is about looks: every still is painted over (paint.sh).
World: he looks along +Y at the eclipse, his right is +X, metres, the desk top is z = 0.
"""
import argparse, json, math, os, sys
import bpy, numpy as np
from mathutils import Matrix, Vector
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "..")]
import rig as R, common as C
from rig import V, mat, obj, ball, unit, smooth, GROUND
FILM = os.path.join(os.environ["PROMO_WORK"], "film")

# shot: lens (mm on a 24 mm wide picture), where the eclipse stands (degrees up, degrees to his right), camera (place, look-at) on the first and on the last frame
SHOTS = {
    "vigil": dict(lens=35, sun=(5.6, 0), cam=[((0, -6.2, .03), (0, 0, .60)), ((0, -4.0, .20), (0, 0, .50))]),
    "boot":  dict(lens=36, sun=(3.6, 0), cam=[((0, -.60, .50), (0, .30, .155)), ((0, -.43, .43), (0, .30, .165))]),
    "reel":  dict(lens=30, sun=(16, -23), cam=[((.50, -.84, .63), (-.03, .60, .345)), ((.58, -1.02, .82), (-.06, 1.2, .72))]),
    "okra":  dict(lens=(30, 36), sun=(24, -27), cam=[((.52, -.88, .60), (-.01, .55, .58)), ((.42, -.70, .56), (-.345, .83, .97))]),
    "bird":  dict(lens=(54, 40), sun=(20, 0), cam=[((.02, 1.02, .47), (0, -.55, .47)), ((.05, 1.50, .53), (0, -.55, .62))]),
    "cash":  dict(lens=40, sun=(15.5, 0), cam=[((0, -.53, .46), (0, .5, .49)), ((0, -.56, .45), (0, .5, .47))]),
    "end":   dict(lens=35, sun=(17, 0), cam=[((0, -15, .10), (0, 0, 4.6)), ((0, -14.4, .10), (0, 0, 4.5))]),
}

def sky(sun, disc=4.2):
    """A dark sky with the eclipse as a diagram: a black disc (radius in degrees), a white ring, a glow, and a thin band along the horizon."""
    up, az = map(math.radians, sun); S = V(math.sin(az) * math.cos(up), math.cos(az) * math.cos(up), math.sin(up)); w = bpy.data.worlds.new("Night"); bpy.context.scene.world = w; w.use_nodes = True; nt = w.node_tree; new, link = nt.nodes.new, nt.links.new; bg = nt.nodes["Background"]
    tc = new("ShaderNodeTexCoord"); dot = new("ShaderNodeVectorMath"); dot.operation = "DOT_PRODUCT"; link(tc.outputs["Generated"], dot.inputs[0]); dot.inputs[1].default_value = tuple(S); sep = new("ShaderNodeSeparateXYZ"); link(tc.outputs["Generated"], sep.inputs[0])
    def m(op, a, b=0., c=0.):
        n = new("ShaderNodeMath"); n.operation = op
        for i, v in enumerate((a, b, c)): link(v, n.inputs[i]) if hasattr(v, "node") else setattr(n.inputs[i], "default_value", v)
        return n.outputs[0]
    ang = m("MULTIPLY", m("ARCCOSINE", m("MINIMUM", dot.outputs["Value"], .9999999)), 180 / math.pi); out = m("SUBTRACT", ang, disc); lit = m("GREATER_THAN", out, 0.)
    glow = m("MULTIPLY", lit, m("ADD", m("MULTIPLY", m("EXPONENT", m("MULTIPLY", out, -2.6)), 1.1), m("MULTIPLY", m("EXPONENT", m("MULTIPLY", out, -.22)), .22))); band = m("MULTIPLY", m("EXPONENT", m("MULTIPLY", m("ABSOLUTE", sep.outputs[2]), -45.)), .35)
    mix = new("ShaderNodeCombineColor"); base = m("MULTIPLY", lit, .035)
    for i, (g, b, k) in enumerate(((1., 1., 1.), (1., .45, 1.15), (1.05, .25, 1.9))): link(m("ADD", m("MULTIPLY", base, k), m("ADD", m("MULTIPLY", glow, g), m("MULTIPLY", band, b))), mix.inputs[i])
    link(mix.outputs[0], bg.inputs[0]); lp, st = new("ShaderNodeLightPath"), new("ShaderNodeMapRange"); link(lp.outputs["Is Camera Ray"], st.inputs["Value"]); st.inputs["To Min"].default_value = 5.; link(st.outputs[0], bg.inputs["Strength"]); return S

class Hands(R.Hands):
    """Both hands on the keys: the right one as it was performed, the left one its mirror image. The phone and the hand around it are there only for the money."""
    KEYS = V(.044, .080, .003)
    def __init__(s):
        super().__init__(); s.left = None
        for o in s.later: o.animation_data_clear()
        for n in ("HandL",):
            if n in bpy.data.objects: bpy.data.objects[n].animation_data_clear(); bpy.data.objects[n].hide_render = True
    def rest(s, phone=None):
        H = s; b = 14; t = min(R.f30(b), 318); H.set(b, t, rest=True); H.R.location += Vector(H.KEYS); bpy.context.view_layer.update()
        for o in H.later: o.hide_render = phone is None
        H.held = phone is not None
        if H.held: H.phone.animation_data_clear(); H.phone.rotation_mode = "XYZ"; H.phone.matrix_world = phone; bpy.context.view_layer.update()
        return b, t
    def wrists(s, b):
        w, e = {}, {}; m = s.R.matrix_world; w["R"] = np.array(m.translation); d = unit(np.array(m.to_3x3() @ Vector((0, 1, 0)))); e["R"] = w["R"] - d * .27 - V(.20, -.58, .20); k = V(-1, 1, 1); w["L"], e["L"] = w["R"] * k, e["R"] * k
        if s.held: m = s.G.matrix_world; w["L"] = np.array(m.translation); e["L"] = w["L"] - unit(np.array(m.to_3x3() @ Vector((0, 1, 0)))) * .27 - V(-.10, 0, .25)
        return w, e
    def bend(s, k, b, elbow, most=40): return super().bend(k, b, elbow, most) if k == "R" or s.held else 0
    def mirror(s):
        if s.left: bpy.data.objects.remove(s.left); s.left = None
        if s.held: return
        bpy.context.view_layer.update(); h = bpy.data.objects["HandR"]; me = bpy.data.meshes.new_from_object(h.evaluated_get(bpy.context.evaluated_depsgraph_get())); s.left = bpy.data.objects.new("HandLeft", me); bpy.context.scene.collection.objects.link(s.left); s.left.matrix_world = Matrix.Diagonal((-1, 1, 1, 1)) @ h.matrix_world

def drape(K):
    """The cloak falls from his shoulders over the back of the chair; the wind only has its hem."""
    u, v = np.meshgrid(np.linspace(-1, 1, K.nu), np.linspace(0, 1, K.nv)); nk = K.J["neck"]; w = .21 + .10 * v + .06 * v ** 2; fall = np.stack([u * w - .34 * v ** 2.4 - .02, nk[1] - .16 - .27 * smooth(v / .16) - .02 * u * u - .06 * v + .02 * np.sin(9 * u + 4 * v), nk[2] - .03 - .05 * u * u - .93 * v + .30 * v ** 3], -1); fall[..., 1] += .02 * np.sin(14 * u) * v
    K.cape.data.vertices.foreach_set("co", fall.astype(np.float32).ravel()); K.cape.data.update()

# ---------------------------------------------------------------- what the companies send up
def panes(k):
    """Company 1: tall panes of light, each with a film in it, that rise out of the laptop and line up as a hall leading to the eclipse. k: how much of the hall stands."""
    n, W, H = 13, 2.3, 4.1; im = bpy.data.images.load(os.path.join(FILM, "props", "films.png")); cells = [10, 4, 11, 14, 7, 3, 5, 8, 0, 1, 12, 9, 15]; m = bpy.data.materials.new("Pane"); m.use_nodes = True; nt = m.node_tree; b = nt.nodes["Principled BSDF"]; t = nt.nodes.new("ShaderNodeTexImage"); t.image = im; nt.links.new(t.outputs[0], b.inputs["Emission Color"]); b.inputs["Emission Strength"].default_value = .9; b.inputs["Base Color"].default_value = (0, 0, 0, 1)
    def pane(c, w, h, yaw, cell, pitch=0., name="Pane"):
        u0, v0 = (cell % 4 + .5) / 4, 1 - (cell // 4 + .5) / 4; du, dv = .125 * .66, .125 * .97; Rm = np.array(Matrix.Rotation(yaw, 3, "Z") @ Matrix.Rotation(pitch, 3, "X")); p = np.array([(-w / 2, 0, -h / 2), (w / 2, 0, -h / 2), (w / 2, 0, h / 2), (-w / 2, 0, h / 2)]) @ Rm.T + V(*c); obj(name, p, [(0, 1, 2, 3)], [m], uv=[(u0 - du, v0 - dv), (u0 + du, v0 - dv), (u0 + du, v0 + dv), (u0 - du, v0 + dv)])
    for i in range(n):
        for sx in (-1, 1):
            up = smooth((k * 1.35 + .52 - (n - 1 - i) * .125) / .30); y = 6.5 + 4.2 * i
            if up > .02: pane((sx * 4.0, y, GROUND + .5 + H / 2 + 0 * up), W * (.5 + .5 * up), H * (.5 + .5 * up), sx * .62, cells[(i + (sx > 0) * 5) % 13])
    if k < .6:                                                 # the ones that are still on their way, out of the glass and up
        o, up, nn = (np.array(q) for q in C.screen_axes(C.LID_OPEN)); c = o + up * (C.SCR_OFF + .55 * C.SCR_H)
        for q, cell, dx in ((.10, 10, 0.), (.42, 4, -.10), (.80, 11, .16)): p = c + nn * .02 + V(dx * 2.2 * q, .15 + 1.9 * q ** 1.6, .16 + 1.05 * q); pane(p, .105 + .42 * q ** 1.4, .187 + .75 * q ** 1.4, dx * 1.2, cell, -.18 * (1 - q), "PaneUp")
def whale(at, size, yaw=0., pitch=0.):
    """A humpback, head towards -Y, about size metres long: lofted body, long flippers, flukes."""
    s = np.linspace(0, 1, 40); w = np.interp(s, [0, .03, .10, .22, .36, .5, .65, .8, .92, 1], [.012, .035, .062, .088, .096, .085, .055, .028, .013, .006]); h = np.interp(s, [0, .03, .10, .22, .36, .5, .65, .8, .92, 1], [.012, .030, .055, .080, .092, .084, .060, .035, .020, .008]); mid = .02 * np.sin(np.pi * s) + .05 * s ** 3; a = np.linspace(0, 2 * np.pi, 28, False)
    v = np.stack([np.outer(w, np.cos(a)), np.repeat(s[:, None] - .4, 28, 1), np.outer(h, np.sin(a)) * np.where(np.sin(a) < 0, 1.15, .85) + mid[:, None]], -1).reshape(-1, 3); i = np.arange(40 * 28).reshape(40, 28); f = np.stack([i[:-1], np.roll(i[:-1], -1, 1), np.roll(i[1:], -1, 1), i[1:]], -1).reshape(-1, 4); skin = mat("Whale", "#3A4048", .35)
    M = Matrix.Translation(Vector(at)) @ Matrix.Rotation(yaw, 4, "Z") @ Matrix.Rotation(pitch, 4, "X") @ Matrix.Diagonal((size, size, size, 1)); o = [obj("Whale", v, f, [skin], flat=False)]
    for sx in (-1, 1):
        t = np.linspace(0, 1, 12); c = np.stack([sx * (.07 + .30 * t), -.14 + .13 * t ** 1.4, -.035 - .10 * t + .05 * t ** 2], -1); wd = .038 * (1 - t ** 2.2) + .004; q = np.concatenate([c - V(0, 1, 0) * wd[:, None], c + V(0, 1, 0) * wd[:, None], c + V(0, 0, .008)]); n = 12; o.append(obj("Flipper", q, [(j, j + 1, j + 1 + 2 * n, j + 2 * n) for j in range(n - 1)] + [(j + 2 * n, j + 1 + 2 * n, j + 1 + n, j + n) for j in range(n - 1)] + [(j + n, j + 1 + n, j + 1, j) for j in range(n - 1)], [skin]))
        t = np.linspace(0, 1, 10); c = np.stack([sx * .17 * t, .58 + .06 * t ** 1.5, .065 + .02 * t], -1); wd = .045 * (1 - t ** 1.6) + .003; q = np.concatenate([c - V(0, 1, 0) * wd[:, None], c + V(0, 1, 0) * wd[:, None], c + V(0, 0, .006)]); n = 10; o.append(obj("Fluke", q, [(j, j + 1, j + 1 + 2 * n, j + 2 * n) for j in range(n - 1)] + [(j + 2 * n, j + 1 + 2 * n, j + 1 + n, j + n) for j in range(n - 1)] + [(j + n, j + 1 + n, j + 1, j) for j in range(n - 1)], [skin]))
    for q in o: q.matrix_world = M

class Giant:
    """Company 2: a stone figure dressed in the new collection. The knight's body, bare, scaled up, in a loose hoodie or tee."""
    def __init__(s, at, tall, yaw=0., hood=True, shirt="#1C1D22", print_=None, veil=0., coat=False):
        import body
        d = np.load(os.path.join(C.WORK, "assets", "knight.npz")); B = body.Body(os.path.join(C.WORK, "assets", "knight.npz")); hip = V(0, 0, .96); w = {"R": hip + V(.33, .10, -.16), "L": hip + V(-.33, .10, -.16)}; e = {"R": V(1, -.5, 0), "L": V(-1, -.5, 0)}
        co, J = B.pose(hip, (0, 0, -2, -2), w, {"R": V(.13, .02, .085), "L": V(-.13, -.04, .085)}, e, {"R": V(.15, 1, 0), "L": V(-.15, 1, 0)}); names = np.array(B.names)[B.W.argmax(1)]; k = tall / 1.86; M = Matrix.Translation(Vector(at)) @ Matrix.Rotation(yaw, 4, "Z") @ Matrix.Diagonal((k, k, k, 1)); o = []
        stone, cloth = mat("Stone", "#B9B6AE", .8), mat("Cotton", shirt, .95); o.append(obj("Giant", co, B.faces, [stone], flat=False)); top = np.array([n.startswith(("spine", "clavicle", "upperarm", "pelvis")) or (hood and n.startswith("lowerarm")) for n in names]); N = B.normals(co); q = co.copy(); q += N * .055; q[:, 0] *= 1.06
        low = q[:, 2] < J["hipR"][2] - .02; f = B.faces[top[B.faces].all(1) & ~low[B.faces].all(1)]; o.append(obj("Hoodie", q, f, [cloth], flat=False)); o[-1].modifiers.new("t", "SOLIDIFY").thickness = .02
        leg = np.array([n.startswith(("thigh", "calf", "pelvis")) for n in names]); w_ = co + N * .045; w_[:, 0] *= 1.05; f = B.faces[leg[B.faces].all(1)]; o.append(obj("Trousers", w_, f, [mat("Trousers", "#141518", .95)], flat=False))
        nk = J["neck"]; hd = nk + V(0, .015, .15); o.append(ball("Head", tuple(hd), (.085, .10, .125), stone, 32))
        if hood:
            t, p = np.meshgrid(np.linspace(-.62 * np.pi, .62 * np.pi, 25), np.linspace(-.42 * np.pi, .5 * np.pi, 17)); r = V(.135, .165, .185); c = hd + V(0, -.015, .01); pts = np.stack([r[0] * np.sin(t) * np.cos(p), -r[1] * np.cos(t) * np.cos(p), r[2] * np.sin(p)], -1) + c; i = np.arange(pts.shape[0] * pts.shape[1]).reshape(pts.shape[:2]); o.append(obj("Hood", pts.reshape(-1, 3), np.stack([i[:-1, :-1], i[:-1, 1:], i[1:, 1:], i[1:, :-1]], -1).reshape(-1, 4), [cloth], flat=False)); o[-1].modifiers.new("t", "SOLIDIFY").thickness = .018
        if print_ is not None:                                 # the print lies on the chest like the cloth does
            ch = J["chest"]; u, v = np.meshgrid(np.linspace(-1, 1, 13), np.linspace(1, -1, 13)); pts = np.stack([u * .15, .215 + .030 * np.sqrt(np.clip(1 - .55 * u ** 2, 0, 1)) + 0 * v, ch[2] - .02 + v * .15], -1); i = np.arange(169).reshape(13, 13); m = R.painted("Print", "shirts_tex.png", .95, cut=True); c, r = print_ % 4, print_ // 4; uv = lambda a, b: ((c + .5 + a * .30) / 4, 1 - (r + .52 - b * .30) / 3)
            f = np.stack([i[1:, :-1], i[1:, 1:], i[:-1, 1:], i[:-1, :-1]], -1).reshape(-1, 4); UV = np.array([uv(a, b) for a, b in zip(u.ravel(), v.ravel())]); o.append(obj("Print", pts.reshape(-1, 3), f[:, ::-1], [m], uv=UV[f[:, ::-1].ravel()], flat=False))
        bpy.context.view_layer.update()
        for q in o: q.matrix_world = M @ q.matrix_world
        if veil:                                               # a cloth thrown over the whole figure
            a, z = np.meshgrid(np.linspace(0, 2 * np.pi, 120, False), np.linspace(0, 1, 40)); rad = np.interp(z, [0, .05, .11, .16, .22, .5, 1], [.01, .10, .165, .20, .33, .42, .60]) * (1 + (.03 + .10 * z) * np.sin(9 * a + 2 * np.sin(3 * a)) + .04 * np.sin(17 * a + 4 * z)); pts = np.stack([rad * np.cos(a) * 1.05, rad * np.sin(a) * .8, 1.96 - 1.96 * z], -1); i = np.arange(4800).reshape(40, 120); m = mat("Veil", "#8E949E", .5); next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Alpha"].default_value = veil; m.surface_render_method = "BLENDED"
            v = obj("Veil", pts.reshape(-1, 3), np.stack([i[:-1], np.roll(i[:-1], -1, 1), np.roll(i[1:], -1, 1), i[1:]], -1).reshape(-1, 4), [m], flat=False); v.matrix_world = M

def flock(k, r=np.random.default_rng(23)):
    """Company 3: white homing pigeons. They leave the laptop's screen one after another and rise past him into the dark. k: 0 the first few, 1 the air is full of them."""
    import dove
    D = dove.Dove(); n = 36; pos, fwd, up, ph = [], [], [], []
    for i in range(n):
        t = ((i + .5) / n) ** .8 * 1.05 - (1 - k) * .78
        if t < .02: continue
        sx = -1 if i % 2 else 1; q = r.random(4); a = [V(sx * .06, .02, .17), V(sx * (.12 + .25 * q[0]), -.02 + .12 * q[1], .46), V(sx * (.42 + .40 * q[0]), -.35 + .75 * q[1], .72 + .22 * q[2]), V(sx * (.30 + .75 * q[0]), -1.0 + 1.75 * q[1], 1.02 + .55 * q[2])]; c = R.bezier(a, np.array([min(t, 1), min(t + .03, 1.03)]))
        pos.append(c[0]); fwd.append(unit(c[1] - c[0] + r.normal(0, .008, 3))); up.append(V(-.5 * sx, .8, .6)); ph.append(2 * np.pi * q[3])
    for x, y, z, sx in (((-.36, .62, .60, -1), (.40, .78, .82, 1)) if k > .5 else ()): pos.append(V(x, y, z)); fwd.append(unit(V(.5 * sx, .5, .6))); up.append(V(0, .8, .5)); ph.append(1. + z)         # two close to the lens
    n = len(pos); size = np.array([.40 * min(1, .55 + 2.2 * abs(q[2] - .15)) for q in pos]); s = R.Swarm("Flock", D.pose(np.zeros(1))[0], D.faces, n, [mat("Feather", "#F1EEE8", .8, glow=.12), mat("Down", "#DAD6CF", .8, glow=.08), mat("Beak", "#C98A7C", .6), mat("Eye", "#0B0A0A", .2), mat("Letter", "#8A8D92", .5), mat("Seal", "#8A8D92", .5), mat("Feather2", "#DDD8CF", .8, glow=.1)], D.mi, flat=False)
    F = np.array(fwd); U = np.array(up); Y = unit(F); X = unit(np.cross(Y, U)); s.pose(np.stack([X, Y, np.cross(X, Y)], -1), np.array(pos), size, D.pose(np.array(ph), np.full(n, .95), np.zeros(n)))

def notes(top, axis, S, eye, k, r=np.random.default_rng(12), n=950):
    """The money: notes slide out of the phone's top edge one after another, drift away on one long spiral and circle the eclipse as a ring. k: how much of the ring is there."""
    x, y = np.meshgrid([-.033, .033], np.linspace(-.078, .078, 5)); v = np.stack([x, y, .010 * np.cos(y * 26)], -1).reshape(-1, 3); i = np.arange(10).reshape(5, 2); f = np.stack([i[:-1, 0], i[:-1, 1], i[1:, 1], i[1:, 0]], -1); x_ = unit(np.cross(S, V(0, 0, 1))); z_ = np.cross(x_, S); far, pos, fwd = 9., [], []
    def at(phi, rho, d): a, q = math.radians(phi), math.radians(rho); return eye + d * unit(S * math.cos(q) + math.sin(q) * (x_ * math.cos(a) + z_ * math.sin(a)))
    d0 = top + axis * .02 - eye; L = np.linalg.norm(d0); c = d0 / L; rho0 = math.degrees(math.acos(c @ S)); phi0 = math.degrees(math.atan2(c @ z_, c @ x_))
    for t in [.24, .39, .51, .60, .67] + list(np.linspace(.71, 1, 60)):
        if t > .52 + .6 * k: break
        pos.append(at(phi0 + 170 * t ** 1.2 + r.normal(0, 4 * t * (t > .7)), 12 + (rho0 - 12) * (1 - t) ** 1.3 + r.normal(0, .9 * t * (t > .7)), L * (far / L) ** t)); fwd.append(unit(axis + r.normal(0, 1., 3) * min(1, .1 + 2 * t)))
    for j in range(int(n * k)): pos.append(at(phi0 + 165 + 360 * k * r.random() + r.normal(0, 4), 12 + r.normal(0, .95), far * r.uniform(.9, 1.15))); fwd.append(unit(r.normal(size=3)))
    pos.append(top - axis * .012 + unit(top - eye) * .006); fwd.append(axis); m = len(pos); s = R.Swarm("Notes", v, f, m, [R.painted("Note", "note_night.png", .7, glow=0) if os.path.exists(os.path.join(R.PROPS, "note_night.png")) else mat("Note", "#A07C36", .6, glow=.15)], [0] * len(f), np.stack([v[:, 1] / .156 + .5, v[:, 0] / .066 + .5], -1), (1, 1, np.zeros(m, int))); s.pose(R.frames_from(np.array(fwd), (0, -1, .3)), np.array(pos), np.ones(m))

def main():
    a = argparse.ArgumentParser(); a.add_argument("--shot", required=True); a.add_argument("--at", default="0,1"); a.add_argument("--size", type=int, default=540); a.add_argument("--out", required=True); a.add_argument("--spp", type=int, default=12); a = a.parse_args(sys.argv[sys.argv.index("--") + 1:]); shot, cf = a.shot, SHOTS[a.shot]; os.makedirs(a.out, exist_ok=True)
    for t in map(float, a.at.split(",")):
        bpy.ops.wm.read_factory_settings(use_empty=True); sc = bpy.context.scene; sc.render.engine = "BLENDER_EEVEE"; sc.eevee.taa_render_samples = a.spp; sc.view_settings.view_transform = "Standard"; sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = a.size, a.size * 16 // 9, 100; sc.render.image_settings.file_format = "PNG"
        cam = bpy.data.cameras.new("Cam"); co = bpy.data.objects.new("Cam", cam); sc.collection.objects.link(co); sc.camera = co; cam.sensor_fit, cam.sensor_width, cam.lens, cam.clip_start, cam.clip_end = "HORIZONTAL", 24, 35, .02, 2000
        k = float(smooth(t)); f0, f1 = np.broadcast_to(cf["lens"], 2); cam.lens = float(f0 * (f1 / f0) ** k); (p0, l0), (p1, l1) = cf["cam"]; p, l = V(*p0) * (1 - k) + V(*p1) * k, V(*l0) * (1 - k) + V(*l1) * k; co.matrix_world = Matrix.Translation(Vector(p)) @ Vector(l - p).to_track_quat("-Z", "Y").to_matrix().to_4x4()
        R.rng = np.random.default_rng(11); R.build_plain(); R.build_desk(); H, K = Hands(), R.Knight(); S = sky(cf["sun"]); phone = None
        if shot == "cash": phone = Matrix.Translation((-.015, -.17, .372 + .014 * k)) @ Matrix(((1, 0, 0), (0, 0, -1), (0, 1, 0))).to_4x4() @ Matrix.Rotation(math.radians(-6), 4, "X") @ Matrix.Rotation(math.radians(3), 4, "Z")
        b, t30 = H.rest(phone); sc.frame_set(int(t30)); own = shot in ("boot", "cash"); K.set(b, H, True); H.mirror(); drape(K); H.arms(b, {"R": V(.24, -.60, .10), "L": V(-.24, -.60, .10)}, False)
        for o in K.on_helm: o.hide_render = own                # through his own eyes: no helm in the way
        for m, c in (("ScreenBlue", (.02, .025, .035, 1)),): next(n for n in bpy.data.materials[m].node_tree.nodes if n.type == "EMISSION").inputs[0].default_value = c
        glow = R.screen_glow(); la = C.LID_OPEN; o_, up, nn = (np.array(q) for q in C.screen_axes(la)); glow.location = o_ + up * .11 + nn * .02; glow.rotation_euler = Vector(nn).to_track_quat("-Z", "Y").to_euler(); glow.data.color, glow.data.energy = (.75, .88, 1), 6.
        key = bpy.data.objects.new("Key", bpy.data.lights.new("Key", "SUN")); sc.collection.objects.link(key); key.data.energy, key.data.angle, key.data.color = 1.6, .1, (.85, .92, 1); key.rotation_euler = Vector(S).to_track_quat("Z", "Y").to_euler()
        before = set(bpy.data.objects)
        if shot == "reel": panes(t); whale((.6 * (1 - k), 52 - 33 * k, GROUND + 4.6 - .9 * k), 15, .10 * (1 - k), .05)
        if shot == "okra": Giant((0, 46, GROUND - 11), 32.5, math.pi, print_=2, veil=.72 * (t < .5)); Giant((-15.5, 68, GROUND - 9), 27, math.pi - .18, hood=False, shirt="#26272B", print_=7); Giant((15.5, 70, GROUND - 9), 27, math.pi + .2, hood=False, shirt="#17181B", print_=10)
        if shot in ("reel", "okra"):
            bpy.context.view_layer.update(); turn = Matrix.Translation((p[0], p[1], 0)) @ Matrix.Rotation(-math.radians(cf["sun"][1]), 4, "Z") @ Matrix.Translation((0, -p[1], 0))
            for o in set(bpy.data.objects) - before:
                if not o.name.startswith("PaneUp"): o.matrix_world = turn @ o.matrix_world
        if shot == "bird": flock(t)
        if shot == "cash": pm = H.phone.matrix_world; notes(np.array(pm @ Vector((0, C.PH_H / 2, 0))), unit(np.array(pm.to_3x3() @ Vector((0, 1, 0)))), S, p, t)
        for o in bpy.data.objects:
            if o.name.startswith("Lamp") and shot not in ("vigil", "end"): o.hide_render = True          # its head would hang into the picture
        name = os.path.join(a.out, f"{shot}_{t:g}"); sc.render.filepath = name + ".png"; bpy.context.view_layer.update(); bpy.ops.render.render(write_still=True)
        scr = [C.project(sc, co, C.screen_point(u, v, 0, la))[:2] for u, v in ((0, 0), (1, 0), (1, 1), (0, 1))]; pm = H.phone.matrix_world; bb = np.array(H.scr_Pho.bound_box); (x0, y0, _), (x1, y1, z1) = bb.min(0), bb.max(0)
        json.dump(dict(laptop=scr, phone=[C.project(sc, co, pm @ Vector((x, y, z1)))[:2] for x, y in ((x0, y1), (x1, y1), (x1, y0), (x0, y0))] if phone else None, eclipse=C.project(sc, co, Vector(p + S * 500))[:2], horizon=C.project(sc, co, Vector((0, 900, p[2])))[1]), open(name + ".json", "w"), default=float)
if __name__ == "__main__": main()
