"""The pieces the night stage is built from: plain, plank desk with keyboard, old monitor and lamp, the knight, his hands on the laptop, and small mesh tools.

Nothing here is about looks: every picture is painted over it later. Metres; the desk top is z = 0. The laptop, the phone and the hands come from their own modules.
"""
import glob, math, os, sys
import bpy, numpy as np
from mathutils import Matrix, Vector
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "..")]
import clock as K, common as C

GROUND, rng = -.74, np.random.default_rng(11)
V = lambda *a: np.array(a, float)
smooth = lambda t: (lambda u: u * u * (3 - 2 * u))(np.clip(t, 0, 1))
unit = lambda v: v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)
f30 = lambda b: 1 + 30 * K.beat(b)                              # the laptop, phone and hands were solved on a 30 fps clock
PROPS = os.path.join(os.environ["PROMO_WORK"], "film", "props")

# ---------------------------------------------------------------- small tools
def mat(name, color, rough=.6, metal=0.0, glow=0.0, attr=False, through=0.0):
    m = bpy.data.materials.new(name); m.use_nodes = True; nt = m.node_tree; b = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    b.inputs["Base Color"].default_value, b.inputs["Roughness"].default_value, b.inputs["Metallic"].default_value = C.hexrgb(color), rough, metal
    if glow: b.inputs["Emission Color"].default_value, b.inputs["Emission Strength"].default_value = C.hexrgb(color), glow
    if attr:
        a = nt.nodes.new("ShaderNodeAttribute"); a.attribute_name = "Col"; nt.links.new(a.outputs["Color"], b.inputs["Base Color"])
        if glow: nt.links.new(a.outputs["Color"], b.inputs["Emission Color"])
    if through:                                               # thin things, feathers for one, let the sun shine through from behind
        t, x, out = nt.nodes.new("ShaderNodeBsdfTranslucent"), nt.nodes.new("ShaderNodeMixShader"), next(n for n in nt.nodes if n.type == "OUTPUT_MATERIAL"); t.inputs[0].default_value = (1, .90, .76, 1); x.inputs[0].default_value = through
        nt.links.new(b.outputs[0], x.inputs[1]); nt.links.new(t.outputs[0], x.inputs[2]); nt.links.new(x.outputs[0], out.inputs["Surface"])
    return m

def painted(name, file, rough=.6, glow=0.0, cut=False, seq=None):
    """Material that wears a painted texture. With glow, the texture's alpha marks lit glass; with cut, it cuts the shape out."""
    m = mat(name, "#FFFFFF", rough); nt = m.node_tree; b = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    if seq and (k := len(glob.glob(os.path.join(PROPS, seq, "0*.png")))): im = C.sequence_node(nt, os.path.join(PROPS, seq), count=k, cyclic=True)
    else: im = nt.nodes.new("ShaderNodeTexImage"); im.image = bpy.data.images.load(os.path.join(PROPS, file))
    if im.image: im.image.alpha_mode = "CHANNEL_PACKED" if glow else "STRAIGHT"
    nt.links.new(im.outputs[0], b.inputs["Base Color"])
    if glow:
        for op, k_, off, sock in (("MULTIPLY", glow, 0, "Emission Strength"), ("MULTIPLY_ADD", .34 - rough, rough, "Roughness")):
            q = nt.nodes.new("ShaderNodeMath"); q.operation = op; q.inputs[1].default_value = k_; nt.links.new(im.outputs[1], q.inputs[0]); nt.links.new(q.outputs[0], b.inputs[sock])
            if op == "MULTIPLY_ADD": q.inputs[2].default_value = off
        nt.links.new(im.outputs[0], b.inputs["Emission Color"])
    if cut:                                                   # cloth is solid: only the edge of the painted alpha counts, or stray pixels of the background shine through as specks
        q = nt.nodes.new("ShaderNodeMapRange"); q.inputs["From Min"].default_value, q.inputs["From Max"].default_value = .35, .65; nt.links.new(im.outputs[1], q.inputs["Value"]); nt.links.new(q.outputs[0], b.inputs["Alpha"])
    return m

def obj(name, verts, faces, mats, mi=None, flat=True, uv=None):
    me = bpy.data.meshes.new(name); me.from_pydata(np.asarray(verts).tolist(), [], [list(map(int, f)) for f in faces])
    for m in mats: me.materials.append(m)
    if mi is not None: me.polygons.foreach_set("material_index", np.asarray(mi, np.int32))
    if uv is not None: me.uv_layers.new(name="UV").data.foreach_set("uv", np.asarray(uv, np.float32).ravel())
    if not flat: me.shade_smooth()
    o = bpy.data.objects.new(name, me); bpy.context.scene.collection.objects.link(o); return o

def tube(name, a, b, ra, rb, m, n=14):
    """Closed tapered cylinder from a to b."""
    a, b = V(*a), V(*b); d = unit(b - a); u = unit(np.cross(d, V(0, 0, 1) if abs(d[2]) < .9 else V(1, 0, 0))); w = np.cross(d, u); t = np.linspace(0, 2 * np.pi, n, False)
    ring = np.cos(t)[:, None] * u + np.sin(t)[:, None] * w; i = np.arange(n); j = (i + 1) % n
    o = obj(name, np.concatenate([a + ring * ra, b + ring * rb]), [(p, q, q + n, p + n) for p, q in zip(i, j)] + [i[::-1], i + n], [m], flat=False); return o

def ball(name, c, r, m, seg=20):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=seg, ring_count=seg // 2, radius=1, location=c); o = bpy.context.object; o.name = name
    o.scale = r if np.ndim(r) else (r,) * 3; o.data.materials.append(m); o.data.shade_smooth(); return o

def box(name, c, size, m, rot=(0, 0, 0), r=.006):
    o = C.rounded_box(name, size, r, 2, None, m); o.location, o.rotation_euler = c, rot; return o

def empty(name):
    o = bpy.data.objects.new(name, None); bpy.context.scene.collection.objects.link(o); return o

class Swarm:
    """n copies of a small mesh of quads, posed all at once in numpy. verts may differ per copy; uv is per vertex, cells picks each copy's place in a texture atlas (columns, rows, index)."""
    def __init__(s, name, verts, faces, n, mats, mi, uv=None, cells=None, colors=None, flat=True):
        s.v, s.n = np.asarray(verts, float), n; k = s.v.shape[-2]; f = np.asarray(faces); t = None
        if uv is not None:
            t = np.repeat(np.asarray(uv, float)[f.ravel()][None], n, 0)
            if cells: c, r, i = cells; i = np.asarray(i); t = (np.clip(t, .004, .996) + np.stack([i % c, r - 1 - i // c], -1)[:, None]) / [c, r]
        s.o = obj(name, np.zeros((n * k, 3)), (f[None] + np.arange(n)[:, None, None] * k).reshape(-1, 4), mats, np.tile(mi, n), flat, t)
        if colors is not None: s.o.data.color_attributes.new("Col", "FLOAT_COLOR", "POINT").data.foreach_set("color", np.repeat(np.asarray(colors, np.float32), k, 0).ravel())
    def pose(s, R, T, S, verts=None):
        v = np.broadcast_to(s.v if verts is None else verts, (s.n,) + s.v.shape[-2:])
        co = np.einsum("nij,nvj->nvi", R, v) * np.asarray(S, float).reshape(-1, 1, 1) + T[:, None]
        s.o.data.vertices.foreach_set("co", co.astype(np.float32).ravel()); s.o.data.update()

def frames_from(fwd, up=(0, 0, 1)):
    """Rotation matrices whose +Y looks along fwd."""
    y = unit(np.asarray(fwd, float)); x = unit(np.cross(y, np.broadcast_to(np.asarray(up, float), y.shape))); return np.stack([x, y, np.cross(x, y)], -1)
def basis3(y, hint):
    """Axes of something that points along y, with its top (z) towards hint."""
    y = unit(np.asarray(y, float)); z = unit(np.asarray(hint, float) - y * (np.asarray(hint, float) @ y)); return np.stack([np.cross(y, z), y, z], 1)
def spin(axis, ang):
    a = unit(axis); c, s = np.cos(ang)[:, None, None], np.sin(ang)[:, None, None]; z = np.zeros(len(a))
    Kx = np.stack([z, -a[:, 2], a[:, 1], a[:, 2], z, -a[:, 0], -a[:, 1], a[:, 0], z], -1).reshape(-1, 3, 3)
    return np.eye(3) * c + Kx * s + (1 - c) * a[:, :, None] * a[:, None]
def bezier(p, t):
    t = t[:, None]; return (1 - t) ** 3 * p[0] + 3 * (1 - t) ** 2 * t * p[1] + 3 * (1 - t) * t ** 2 * p[2] + t ** 3 * p[3]

# ---------------------------------------------------------------- the plain
def build_plain():
    obj("Plain", [(-400, -400, GROUND), (400, -400, GROUND), (400, 400, GROUND), (-400, 400, GROUND)], [(0, 1, 2, 3)], [mat("Grass", "#7C9A48", .95)])
    n = 90000; r = 60 * rng.random(n) ** 1.45; a = rng.uniform(0, 2 * np.pi, n); h = rng.uniform(.14, .38, n) * (.55 + .45 * smooth((r - .8) / 2)); q = rng.uniform(0, np.pi, n)
    base = np.stack([r * np.cos(a), r * np.sin(a), np.full(n, GROUND)], 1); d = np.stack([np.cos(q), np.sin(q), 0 * q], 1) * (h * .055)[:, None]; tip = base + np.stack([-.45 * h, .06 * h, h], 1)
    g = mat("Tufts", "#A3BF62", .95); obj("Tufts", np.stack([base - d, base + d, tip], 1).reshape(-1, 3), np.arange(3 * n).reshape(-1, 3), [g])
    t = np.linspace(0, 2 * np.pi, 97); hh = 7 + 5 * np.sin(3 * t + 1) + 3 * np.sin(7 * t); hh[-1] = hh[0]; e = np.stack([330 * np.cos(t), 330 * np.sin(t)], 1)
    obj("Hills", np.concatenate([np.column_stack([e, np.full(97, GROUND)]), np.column_stack([e, GROUND + np.maximum(hh, 1)])]), [(i, i + 1, i + 98, i + 97) for i in range(96)], [mat("Hill", "#8A9698", 1)])

# ---------------------------------------------------------------- desk, props, laptop, phone, hands
STEEL, CAPE, BRASS, BLACK, BLUE = "#A9AEB4", "#E07A1F", "#B08A3A", "#15161A", "#0000FF"
def build_desk():
    wood, leg, beige, black = mat("Walnut", "#6B432B", .72), mat("Leg", BLACK), mat("Beige", "#CFC6AE", .6), mat("Black", "#1C1D20", .5)
    next(n for n in wood.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Specular IOR Level"].default_value = .18                     # oiled, not lacquered: a low sun would burn it white
    box("DeskTop", (0, .06, -.0225), (1.56, .78, .045), wood)
    for x in (-.70, .70):
        for y in (-.27, .39): box("DeskLeg", (x, y, (GROUND - .045) / 2), (.05, .05, -GROUND - .045), leg)
    box("OldMonitor", (.52, .22, .20), (.33, .30, .29), beige, (0, 0, math.radians(-16)), .02); box("OldMonitorFoot", (.52, .22, .025), (.20, .20, .05), beige)
    box("OldMonitorGlass", (.478, .075, .205), (.25, .006, .19), mat("Tube", "#2A3438", .15), (0, 0, math.radians(-16)))
    box("Keyboard", (.42, -.12, .016), (.32, .12, .032), mat("Keys", "#8D8875"), (0, 0, math.radians(-12)))
    tube("LampFoot", (-.60, .25, 0), (-.60, .25, .025), .08, .08, black); tube("LampArmA", (-.60, .25, .02), (-.70, .30, .30), .008, .008, black)
    tube("LampArmB", (-.70, .30, .30), (-.50, .24, .47), .008, .008, black); tube("LampHead", (-.50, .24, .49), (-.44, .20, .40), .025, .075, black)
    for x, y, a in ((-.42, -.04, 14), (-.60, -.10, -9)): box("Drive", (x, y, .013), (.10, .147, .026), black, (0, 0, math.radians(a)))
    enamel = mat("Enamel", "#D8D2C4", .4); tube("Mug", (-.29, .13, 0), (-.29, .13, .095), .040, .042, enamel); q = np.linspace(-.5 * math.pi, .5 * math.pi, 21); arc = np.stack([-.329 - .030 * np.cos(q), np.full(21, .13), .049 + .029 * np.sin(q)], 1)
    for a, b in zip(arc[:-1], arc[1:]): tube("MugHandle", a, b, .0058, .0058, enamel, 8)                                                # on his left in every shot
    c, r = V(-.355, .215, .040), .082; q = np.linspace(-.08, math.pi + .08, 15); arc = np.stack([c[0] + r * np.cos(q), c[1] + 1.15 * r * np.sin(q), c[2] - .022 * np.sin(q)], 1)       # over-ear headphones lying on the desk
    for a, b in zip(arc[:-1], arc[1:]): tube("PhonesBand", a, b, .0085, .0085, black, 8)
    for sx in (-1, 1): p = c + V(sx * r, -.012, 0); tube("PhonesCup", p - V(sx * .006, 0, 0), p + V(sx * .022, 0, 0), .042, .036, black, 24); tube("PhonesPad", p - V(sx * .026, 0, 0), p - V(sx * .005, 0, 0), .034, .041, mat("Pad", "#101114", .9), 24)
    for i in range(7):
        x = .60 + .02 * i; y = .36 + .012 * i; tube("Cable", (x, y, .0), (x + .05 * math.sin(i), .47, -.35), .004, .004, black, 6); tube("Cable", (x + .05 * math.sin(i), .47, -.35), (x + .1 * math.cos(i), .55, GROUND), .004, .004, black, 6)

class Hands:
    """The solved performance: right hand on its own warped clock (its taps sit on other beats), left hand on the lid, then round the phone."""
    def __init__(s):
        import hands, laptop, phone
        laptop.build(); phone.build(); steel = mat("Gauntlet", STEEL, .35, .8); hands.build([steel] * 4); flat = C.emission("ScreenBlue", BLUE, 1.0); s.phone = bpy.data.objects["PhoneRoot"]
        for o in bpy.data.objects:
            if o.type == "MESH" and any(k in o.name for k in ("LaptopScreen", "LaptopDisplay", "PhoneScreen")) or (o.type == "MESH" and o.data.materials and o.data.materials[0] and o.data.materials[0].name.startswith(("LaptopScreen", "LaptopDisplay", "PhoneScreen"))):
                o.data.materials.clear(); o.data.materials.append(flat); s.__dict__["scr_" + o.name[:3]] = o
        for o in bpy.data.objects:
            if o.name.startswith("LaptopLid") or o.name.startswith("LaptopBase"): o.data.materials[0] = mat("Alu", "#8E9196", .4, .6)
        s.R, s.G, s.L = (bpy.data.objects["Rig" + k] for k in "RGL"); s.curves, s.act = {}, []
        for k in "RGL": r = s.__dict__[k]; s.curves[k] = C.fcurves(r); s.act.append(r.animation_data.action); s.act[-1].use_fake_user = True; r.animation_data.action = None      # played by set(), so that wrists can be corrected
        s.skin = bpy.data.objects["HandR"]; s.skin.animation_data_clear()
        s.later = [o for o in bpy.data.objects if o.type == "MESH" and (o.name.startswith("Phone") and not o.name.startswith("Phones") or o.name == "HandG")]
        s.arm = {k: [tube(f"{n}{k}", (0, 0, 0), (0, 1, 0), 1, 1, steel) for n in ("Fore", "Upper")] + [ball("Elbow" + k, (0, 0, 0), .058, steel)] for k in "RL"}
    @staticmethod
    def warp(b): return b if b < 6 or b >= 12 else 6 + (b - 6) * 5.4 / 1.4 if b < 7.4 else b + 4
    @staticmethod
    def typing(b):
        """The lean-in: on beats 6, 7 and 8 he taps a key, with the tap he plays on performance beat 12. Two moments of the performance and how far between them."""
        n = min((6, 7, 8), key=lambda x: abs(b - x + .06)); d = b - n
        if d < -.42 and n == 6: return (min(b, 5.2), 11.58, float(smooth((b - 5.0) / .5)))
        return (12 + d, 12 + d, 0.) if -.42 <= d <= .30 else (12.30, 11.58, float(smooth(((d if d > 0 else d + 1) - .30) / .28)))
    def set(s, b, t30, lean=False, rest=False):
        r0, r1, mix = s.typing(b) if lean and b > 4.7 else (12.30, 0, 0.) if rest else (s.warp(b), 0, 0.)                             # rest: the hand lies on the keys as after a tap
        for k, hf in (("R", min(f30(r0), 296)), ("L", t30), ("G", t30)):
            r = s.__dict__[k]
            for q in r.pose.bones: q.location = q.rotation_euler = (0, 0, 0)
            for fc in s.curves[k]:
                v = fc.evaluate(hf); path, i = fc.data_path, fc.array_index
                if k == "R" and mix: v += (fc.evaluate(f30(r1)) - v) * mix
                if path.startswith("pose"): r.pose.bones[path.split('"')[1]].rotation_euler[i] = v
                elif path == "location": r.location[i] = v
                elif path == "rotation_quaternion": r.rotation_quaternion[i] = v
    def bend(s, k, b, elbow, most=40):
        """Turns the forearm of a hand so that it comes from the elbow; the hand itself stays where it is, the wrist takes up the angle. Returns that angle."""
        r = s.R if k == "R" else s.L if f30(b) < 57 else s.G; side = "R" if k == "R" else "L"; m = r.matrix_world.copy(); w = m.translation.copy(); wb = r.pose.bones["wrist." + side]; keep = m @ wb.matrix
        d0 = (m.to_3x3() @ Vector((0, 1, 0))).normalized(); d1 = (w - Vector(elbow)).normalized(); ang = math.degrees(d0.angle(d1, 0)); q = C.Quaternion().slerp(d0.rotation_difference(d1), min(1, most / max(ang, 1e-6)))
        new = Matrix.Translation(w) @ q.to_matrix().to_4x4() @ m.to_3x3().to_4x4(); r.matrix_world = new; wb.matrix = new.inverted() @ keep; return ang
    def wrists(s, b):
        """Both wrists, and for each arm the way its elbow should point."""
        w, e = {}, {}
        for k, rig in (("R", s.R), ("L", s.L if f30(b) < 57 else s.G)):
            m = rig.matrix_world; w[k] = np.array(m.translation); d = unit(np.array(m.to_3x3() @ Vector((0, 1, 0)))); sx = 1 if k == "R" else -1; e[k] = w[k] - d * .27 - V(sx * .20, -.58, .20) if b < 20 else V(sx * .15, -1, -.1) if k == "R" else V(-1, .15, -.55)
        return w, e
    def arms(s, b, shoulders, show=True):
        """Forearm and upper arm plates between each hand and its shoulder."""
        lid = f30(b) < 57
        for k, rig in (("R", s.R), ("L", s.L if lid else s.G)):
            m = rig.matrix_world; w = np.array(m.translation); e = w - unit(np.array(m.to_3x3() @ Vector((0, 1, 0)))) * .265; sh = shoulders[k]
            for o, a, c, r in ((s.arm[k][0], w - unit(e - w) * -.03, e, .045), (s.arm[k][1], e, sh, .060)):
                d = c - a; o.matrix_world = Matrix.Translation(Vector(a)) @ Vector(d).to_track_quat("Y", "Z").to_matrix().to_4x4() @ Matrix.Diagonal((r, np.linalg.norm(d), r, 1)); o.hide_render = not show
            s.arm[k][2].location = e; s.arm[k][2].hide_render = not show

# ---------------------------------------------------------------- the knight, seen from outside
class Knight:
    """A real man's body (body.py) under the plates; helm, shoulder, elbow and knee pieces ride on his joints. Two poses: at the desk, and standing with the phone held up."""
    SIT, STAND = V(0, -.55, .45), V(0, -.56, .955)               # middle of the helm
    def __init__(s):
        import body
        steel, brass, cape, dark = mat("Plate", STEEL, .35, .8), mat("Brass", BRASS, .4, .8), mat("Cape", CAPE, .9), mat("Slit", "#000000", 1); leather = mat("Leather", "#4A3222", .7)
        s.body = body.Body(os.path.join(C.WORK, "assets", "knight.npz")); s.skin = obj("KnightBody", s.body.co, s.body.faces, [steel], flat=False); s.skin.modifiers.new("s", "SUBSURF").render_levels = 1
        before = set(bpy.data.objects); y = V(0, 0, 0)
        tube("Helm", (0, 0, -.155), (0, 0, .055), .112, .118, steel, 24); ball("HelmTop", (0, 0, .055), (.118, .122, .10), steel); tube("Band", (0, 0, .036), (0, 0, .046), .1205, .1205, brass, 24); tube("Gorget", (0, -.008, -.235), (0, 0, -.13), .118, .092, steel, 24)
        s.slit_sit = box("Slit", (0, .113, .008), (.155, .02, .016), dark, r=.002)
        for a in np.radians(np.linspace(-112, 112, 13)): d = V(math.sin(a), 0, math.cos(a)); c = V(0, -.045, .02); tube("Ray", c + d * .12, c + d * (.24 + .035 * (abs(a) < 1.2)), .010, .001, brass, 6)
        s.helm = empty("HelmRoot"); s.on_helm = [o for o in bpy.data.objects if o not in before and o != s.helm]
        for o in s.on_helm: o.parent = s.helm
        s.ride = {}
        for k in "RL":
            s.ride["shoulder" + k] = ball("Pauldron", (0, 0, 0), (.088, .105, .098), steel, 56); s.ride["lame" + k] = tube("Lame", (0, .02, 0), (0, .125, 0), .086, .070, steel, 20)
            s.ride["elbow" + k] = ball("Couter", (0, 0, 0), (.052, .058, .056), steel); s.ride["cuff" + k] = tube("Cuff", (0, -.015, 0), (0, .115, 0), .040, .056, steel, 20); s.ride["knee" + k] = ball("Poleyn", (0, 0, 0), (.066, .075, .072), steel)
        s.ride["fauld"] = tube("Fauld", (0, 0, .115), (0, 0, -.075), 1, 1.16, steel, 28); s.ride["belt"] = tube("Belt", (0, 0, .125), (0, 0, .085), 1.03, 1.03, leather, 28)
        bpy.ops.mesh.primitive_torus_add(major_radius=.135, minor_radius=.042, major_segments=72, minor_segments=24); s.ride["collar"] = o = bpy.context.object; o.name = "Collar"; o.data.materials.append(cape); o.data.shade_smooth()
        s.size = {n: tuple(o.scale) for n, o in s.ride.items()}; black = mat("Chair", "#202226", .7); before = set(bpy.data.objects); sy = -.72; top = GROUND + .40
        box("ChairBack", (0, sy - .25, top + .34), (.47, .05, .60), black, (math.radians(-8), 0, 0), .03); box("ChairSeat", (0, sy, top - .035), (.50, .50, .07), black, r=.03); tube("ChairPole", (0, sy, GROUND + .1), (0, sy, top - .05), .025, .025, black); box("ChairSpine", (0, sy - .25, top + .02), (.07, .04, .16), black)
        for i in range(5): a = i * 2 * math.pi / 5 + .3; tube("ChairLeg", (0, sy, GROUND + .11), (.31 * math.cos(a), sy + .31 * math.sin(a), GROUND + .05), .02, .015, black, 8); ball("Castor", (.31 * math.cos(a), sy + .31 * math.sin(a), GROUND + .028), .028, black, 12)
        s.chair = empty("ChairRoot"); s.seat = [o for o in bpy.data.objects if o not in before and o != s.chair]
        for o in s.seat: o.parent = s.chair
        s.nu, s.nv = 13, 20; i = np.arange(s.nu * s.nv).reshape(s.nv, s.nu)
        s.cape = obj("Cape", np.zeros((s.nu * s.nv, 3)), np.stack([i[:-1, :-1], i[:-1, 1:], i[1:, 1:], i[1:, :-1]], -1).reshape(-1, 4), [cape], flat=False)
    def set(s, b, H, show=True):
        """Seats or stands him so that his head fills the helm, then lets both arms reach for the hands."""
        for o in [s.skin, s.cape] + s.on_helm + s.seat + list(s.ride.values()): o.hide_render = not show
        if not show: return {}
        stand = b >= 20; head = s.STAND if stand else s.SIT; w, e = H.wrists(b)
        if stand: lean, foot, knee, shrug, lift, look = (2, -5, -5, -4), {"R": V(.19, -.62, GROUND + .085), "L": V(-.17, -.50, GROUND + .085)}, {"R": V(.32, 1, 0), "L": V(-.22, 1, 0)}, (0, 24), (0, 8), V(-.10, 1, .16)
        else: lean, foot, knee, shrug, lift, look = (6, 3, 3, 2), {"R": V(.20, -.27, GROUND + .085), "L": V(-.21, -.20, GROUND + .085)}, {"R": V(.16, 1, .5), "L": V(-.18, 1, .5)}, (2, 2), (8, 8), V(0, 1, -.02)
        hip = s.__dict__.setdefault("hips", {}).get(stand)
        def solve(hip, w=w, e=e): return s.body.pose(hip, lean, w, foot, {k: e[k] for k in "RL"}, knee, shrug, lift)
        if hip is None:                                          # the hips go where they must for the head to sit in the helm
            hip = V(0, -.70, -.2)
            for _ in range(3): _, J = solve(hip); hip = hip + (head - V(0, -.012, .148) - J["neck"]) * (1, 1, 1)
            if stand: hip[2] = min(hip[2], GROUND + .085 + (s.body.len["thigh_l"] + s.body.len["calf_l"]) * .985)
            s.hips[stand] = hip
        q, J = solve(hip)
        if stand:                                                # the free arm hangs: its hand follows the forearm
            w = dict(w); sh = J["shoulderR"]; w["R"] = sh + V(.075, .045, -.522); q, J = solve(hip, w); d = unit(J["wristR"] - J["elbowR"]); H.R.matrix_world = Matrix.Translation(Vector(J["wristR"])) @ Matrix(basis3(d + V(-.05, .10, 0), V(1, -.25, 0)).tolist()).to_4x4(); bpy.context.view_layer.update()
        s.wrist = {k: round(H.bend(k, b, J["elbow" + k])) for k in "RL"}; s.J, s.gap = J, {k: float(np.linalg.norm(J["wrist" + k] - w[k])) for k in "RL"}; s.skin.data.vertices.foreach_set("co", q.astype(np.float32).ravel()); s.skin.data.update()
        def ride(n, at, y, z): s.ride[n].matrix_world = Matrix.Translation(Vector(at)) @ Matrix(basis3(y, z).tolist()).to_4x4() @ Matrix.Diagonal((*s.size[n], 1))
        for k, sx in (("R", 1), ("L", -1)):
            sh, el, wr, kn = (J[n + k] for n in ("shoulder", "elbow", "wrist", "knee")); u = unit(el - sh); out = unit(V(sx, 0, .55) - u * (V(sx, 0, .55) @ u)); ride("shoulder" + k, sh + out * .012 + u * .012, u, out); ride("lame" + k, sh, u, out); ride("elbow" + k, el, unit(wr - sh), unit(el - (sh + wr) / 2 + 1e-4)); ride("cuff" + k, wr, unit(el - wr), out)
            ride("knee" + k, kn + unit(V(0, 1, .4)) * .012, unit(J["ankle" + k] - J["hip" + k]), V(0, 1, .4))
        t = math.radians(-lean[0]); pel = (J["hipR"] + J["hipL"]) / 2; tilt = Matrix.Rotation(t, 4, "X"); s.ride["fauld"].matrix_world = Matrix.Translation(Vector(pel + V(0, 0, .03))) @ tilt @ Matrix.Diagonal((.178, .134, .8 if not stand else 1, 1)); s.ride["belt"].matrix_world = Matrix.Translation(Vector(pel + V(0, 0, .03))) @ tilt @ Matrix.Diagonal((.178, .134, 1, 1))
        nk = J["neck"]; s.ride["collar"].matrix_world = Matrix.Translation(Vector(nk + V(0, .004, -.035))) @ Matrix.Rotation(math.radians(-20), 4, "X") @ Matrix.Diagonal((1.12, .95, 1, 1)); s.helm.matrix_world = Matrix.Translation(Vector(head)) @ Matrix(basis3(look, V(0, 0, 1)).tolist()).to_4x4(); s.chair.location = (0, -.34, 0) if stand else (0, hip[1] + .74, 0)
        t = K.beat(b); u, v = np.meshgrid(np.linspace(-1, 1, s.nu), np.linspace(0, 1, s.nv)); L = 1.35 if stand else 1.12; back = nk + V(0, -.135, -.03)
        p = np.stack([u * (.19 + .14 * v), back[1] - .03 * np.cos(u * 1.4) + .05 * u * u - .10 * v, np.full(u.shape, back[2]) - .05 * u * u], -1) + (v * L)[..., None] * unit(V(-.80, -.22, -.52 if not stand else -.62))
        w = np.sin(7 * v - 8.5 * t + 1.6 * u) + .5 * np.sin(13 * v - 13 * t + 3 * u + 1); p += (w * v * .085)[..., None] * V(.25, .75, .55); p[..., 2] = np.maximum(p[..., 2], GROUND + .03)
        s.cape.data.vertices.foreach_set("co", p.astype(np.float32).ravel()); s.cape.data.update(); return s.gap

# ---------------------------------------------------------------- filming
def screen_glow():
    """The light of the laptop's screen on his armour."""
    o = bpy.data.objects.new("Glow", bpy.data.lights.new("Glow", "AREA")); bpy.context.scene.collection.objects.link(o); o.data.shape, o.data.size, o.data.size_y, o.data.color, o.data.energy = "RECTANGLE", .30, .19, (1, .84, .62), 0; o.data.specular_factor = 0; return o
