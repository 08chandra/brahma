"""Shared contract for the Brahma promo: units, timing, coordinates, helpers.

Units are metres, Z up, the viewer sits at -Y looking towards +Y. Desk top is z = 0. The clip is 360 frames at
30 fps and is cut to 140 BPM, so it is exactly 28 beats (7 bars).
"""
import bpy, math, os
from mathutils import Euler, Matrix, Quaternion, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.environ["PROMO_WORK"]

# ---------------------------------------------------------------- timing
FPS, BPM, F_END = 30, 140, 360
def beat(b):
    """Frame (float) of beat b; beat 0 is frame 1, beat 28 is the end."""
    return 1 + b * FPS * 60 / BPM

T = dict(
    lid_start=4, lid_open=35,        # lid opens
    tap_boot=beat(3),                # f39.6  tap: Brahma opens, the logo lifts out of the screen
    line1=beat(4),                   # f52.4  "Run a company"
    line2=beat(5),                   # f65.3  "of AI agents"
    line3=beat(6),                   # f78.1  "on your Mac."
    suck=beat(7.5),                  # f97.4  text + agents get pulled into the laptop
    c1=beat(8),                      # f103.9 company 1: Nightreel (AI video studio)
    c2=beat(12),                     # f155.3 company 2: Okra Club (clothing label)
    c3=beat(16),                     # f206.7 company 3: Queuebird (software)
    money=beat(20),                  # f258.1 cash eruption
    cover=beat(23.6),                # f304.4 a note covers the lens
    end=beat(24),                    # f309.6 end card: logo, "Coming soon", GitHub link
)
PHONE_IN, PHONE_SET = 82, 104                       # left hand brings the phone up

PRINTS = [beat(b) for b in range(9, 20)]            # a banknote shoots out of the top of the phone on each of these beats

# ---------------------------------------------------------------- brand
MARIGOLD, EMBER, INK, BONE = "#FFB224", "#F07F13", "#0E1217", "#F3EBDD"

# ---------------------------------------------------------------- laptop geometry
LAP_W, LAP_D = 0.3126, 0.2212
BASE_TOP = 0.0118                                   # top surface of the base (palm rest) above the desk
HINGE = Vector((0.0, -0.004, 0.0128))               # rotation axis (parallel to X)
LID_T = 0.0045
LID_OPEN = math.radians(112)                        # 0 = closed, lying on the base
SCR_W, SCR_H, SCR_OFF = 0.3020, 0.1961, 0.0135      # active display; SCR_OFF = hinge to bottom of display
TRACKPAD = dict(x=(-0.066, 0.066), y=(-0.2085, -0.1255))  # world, on z = BASE_TOP

def lid_angle(f):
    """Lid angle (radians) at frame f, with the slight overshoot of a real hinge."""
    a, b = T["lid_start"], T["lid_open"]
    t = min(max((f - a) / (b - a), 0), 1)
    s = t * t * t * (t * (6 * t - 15) + 10)
    settle = 0 if t < 1 else math.exp(-(f - b) / 5) * math.sin((f - b) / 2.2) * math.radians(0.7)
    return LID_OPEN * s + settle

def screen_axes(angle=LID_OPEN):
    """(origin at the hinge, unit up-the-screen, unit normal facing the viewer) for a lid angle."""
    up = Vector((0, -math.cos(angle), math.sin(angle)))
    n = Vector((0, -math.sin(angle), -math.cos(angle)))
    return HINGE.copy(), up, n

def screen_point(u, v, lift=0.0, angle=LID_OPEN):
    """World point of UI coordinate (u, v), 0..1 from the TOP LEFT of the display, lifted `lift` m towards the viewer."""
    o, up, n = screen_axes(angle)
    return o + Vector(((u - 0.5) * SCR_W, 0, 0)) + up * (SCR_OFF + (1 - v) * SCR_H) + n * lift

# ---------------------------------------------------------------- phone geometry (held in the left hand)
PH_W, PH_H, PH_T = 0.0715, 0.1496, 0.0083
PH_POS = Vector((-0.080, -0.232, 0.120))            # centre of the phone when settled
PH_ROT = Euler((math.radians(40), math.radians(5), math.radians(-6)), "XYZ")  # glass (+Z local) faces the eye, +Y local = top of phone

def phone_matrix():
    return Matrix.Translation(PH_POS) @ PH_ROT.to_matrix().to_4x4()

# ---------------------------------------------------------------- camera (the eyes). lens for a 24 mm wide portrait sensor

def project(scene, cam, co):
    """World point -> (x, y) in final 1080x1920 pixels (origin top left) and depth; call after scene.frame_set."""
    from bpy_extras.object_utils import world_to_camera_view
    c = world_to_camera_view(scene, cam, Vector(co)); return c.x * 1080, (1 - c.y) * 1920, c.z

# ---------------------------------------------------------------- helpers
def visible(ob, f0, f1):
    """Show an object only on frames f0..f1 (inclusive), in renders and in the viewport."""
    f0, f1 = math.floor(f0), math.ceil(f1)
    for path in ("hide_render", "hide_viewport"):
        for f, v in ((0, True), (f0, False), (f1 + 1, True)):
            if f == 0 and f0 <= 0: continue
            setattr(ob, path, v); ob.keyframe_insert(path, frame=f)
    for fc in fcurves(ob):
        if fc.data_path.startswith("hide_"):
            for k in fc.keyframe_points: k.interpolation = "CONSTANT"

def hexrgb(h, a=1.0):
    """#RRGGBB -> scene-linear RGBA."""
    h = h.lstrip("#"); c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in c) + (a,)

def collection(name):
    c = bpy.data.collections.get(name) or bpy.data.collections.new(name)
    if c.name not in bpy.context.scene.collection.children: bpy.context.scene.collection.children.link(c)
    return c

def fcurves(idblock):
    """All F-curves of an ID's action, on Blender 5's layered actions as well as old ones."""
    ad = getattr(idblock, "animation_data", None); act = ad and ad.action
    if not act: return []
    if hasattr(act, "fcurves") and not hasattr(act, "layers"): return list(act.fcurves)
    out = []
    for layer in act.layers:
        for strip in layer.strips:
            for bag in getattr(strip, "channelbags", []): out += list(bag.fcurves)
    return out

def linear(idblock):
    for fc in fcurves(idblock):
        for k in fc.keyframe_points: k.interpolation = "LINEAR"

def principled(name, color="#808080", rough=.5, metal=0.0, **inputs):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    b.inputs["Base Color"].default_value = hexrgb(color) if isinstance(color, str) else color
    b.inputs["Roughness"].default_value, b.inputs["Metallic"].default_value = rough, metal
    for k, v in inputs.items(): b.inputs[k.replace("_", " ")].default_value = v
    return m

def emission(name, color=BONE, strength=1.0):
    m = bpy.data.materials.new(name); m.use_nodes = True; nt = m.node_tree; nt.nodes.clear()
    e, o = nt.nodes.new("ShaderNodeEmission"), nt.nodes.new("ShaderNodeOutputMaterial")
    e.inputs[0].default_value = hexrgb(color) if isinstance(color, str) else color; e.inputs[1].default_value = strength
    nt.links.new(e.outputs[0], o.inputs[0]); return m

def sequence_node(nt, folder, first=1, count=F_END, offset=0, cyclic=False, start=1, ext="png"):
    """Image Texture node playing folder/0001.png ... in sync with the timeline."""
    n = nt.nodes.new("ShaderNodeTexImage")
    img = bpy.data.images.load(os.path.join(folder, f"{first:04d}.{ext}"), check_existing=True); img.source = "SEQUENCE"
    n.image = img; u = n.image_user
    u.frame_duration, u.frame_start, u.frame_offset, u.use_auto_refresh, u.use_cyclic = count, start, offset + first - 1, True, cyclic
    n.extension = "EXTEND"; return n

def rounded_box(name, size, r=.002, seg=3, coll=None, mat=None):
    """Box centred on its origin with bevelled edges (real mesh, smooth shaded)."""
    import bmesh
    me = bpy.data.meshes.new(name); bm = bmesh.new(); bmesh.ops.create_cube(bm, size=1)
    for v in bm.verts: v.co = Vector((v.co.x * size[0], v.co.y * size[1], v.co.z * size[2]))
    bmesh.ops.bevel(bm, geom=list(bm.edges), offset=min(r, min(size) * .49), segments=seg, profile=.5, affect="EDGES")
    bm.to_mesh(me); bm.free(); me.shade_smooth()
    ob = bpy.data.objects.new(name, me); (coll or bpy.context.scene.collection).objects.link(ob)
    if mat: me.materials.append(mat)
    return ob

def ease(t, kind="inout"):
    t = min(max(t, 0), 1)
    if kind == "out": return 1 - (1 - t) ** 3
    if kind == "in": return t ** 3
    if kind == "back": return 1 + 2.70158 * (t - 1) ** 3 + 1.70158 * (t - 1) ** 2
    return t * t * (3 - 2 * t)
