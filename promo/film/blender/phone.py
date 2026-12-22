"""The phone in the left hand (module "phone"): titanium band, glass, display, and PhoneRoot, which carries the hand's motion.

Textures are baked once into WORK/phone; build() bakes them when they are missing.
To redo them: $PROMO_WORK/../venv/bin/python promo/film/blender/phone.py bake
pose(f) is a pure function: anything that must leave the phone exactly where it is can ask it for the phone's place at any frame.
"""
import os, sys, math
import numpy as np
import laptop as L                                  # first: it makes common importable in plain Python for the bake
import common as C
import bpy

OUT, MM = os.path.join(C.WORK, "phone"), .001
PHONE_STRENGTH, PHONE_GAMMA = 2.0, 1.12            # radiance of display white; a white bank app must glow, not burn
BORDER = 2.035 * MM                                 # band edge to picture; gives the UI's 632 : 1364 exactly
SW, SH, T = C.PH_W - 2 * BORDER, C.PH_H - 2 * BORDER, C.PH_T / 2
OUT_FROM, OUT_TO = C.beat(23.2), C.beat(24.2)       # the hand drops away in this window
REACH = C.PHONE_IN - 14                             # the reach starts under the frame, so the phone crosses the edge at PHONE_IN already moving

def bake():
    from PIL import Image, ImageDraw, ImageFont
    os.makedirs(OUT, exist_ok=True); w, h = C.PH_W * 1e3, C.PH_H * 1e3; px = 1024 / w
    # A left thumb sweeps arcs from the lower left corner; the rest is ordinary handling
    L.grime(w, h, px, 41, [(52, 112, 24, .6), (41, 88, 12, .5), (58, 60, 30, .45), (30, 128, -8, .5), (20, 26, -20, .3)],
            [(-6, 168, R, 268 + i * 3, 316 + i * 5, 13, k) for i, (R, k) in enumerate(((58, .5), (74, .6), (84, .4), (98, .35)))] + [(120, 90, 80, 165, 205, 12, .3)],
            [(56, 128, 22, 16, 30, .35)], 260, 3).save(os.path.join(OUT, "glass.png"))
    s = 1024 / (SW * 1e3); k = 3; im = Image.new("L", (1024 * k, round(SH * 1e3 * s) * k), 255); s *= k; cx, cy, a, b = SW * 500, 5.3, 6.7, 2.1
    ImageDraw.Draw(im).rounded_rectangle([(cx - a) * s, (cy - b) * s, (cx + a) * s, (cy + b) * s], b * s, 0); im.resize((1024, im.size[1] // k), Image.LANCZOS).save(os.path.join(OUT, "mask.png"))
    # Stand-in bank app until the real sequence exists
    im = Image.new("RGB", (632, 1364), "#F3F5F7"); d = ImageDraw.Draw(im); f = lambda n, z: ImageFont.truetype(os.path.join(C.WORK, "fonts", f"Brahma{n}.ttf"), z)
    d.text((48, 190), "Business account", "#6B7480", f("Text", 30)); d.text((46, 226), "$48,210.00", "#0E1217", f("Display", 92)); d.rounded_rectangle([48, 372, 584, 640], 28, "#0E1217")
    for i in range(12): v = 60 + 12 * i + (i * 37 % 40); d.rounded_rectangle([82 + i * 40, 606 - v, 108 + i * 40, 606], 8, "#FFB224" if i > 8 else "#3C4653")
    for i in range(6): y = 690 + i * 104; d.rounded_rectangle([48, y, 584, y + 88], 22, "#FFFFFF"); d.ellipse([68, y + 20, 116, y + 68], "#CFE6D6"); d.rounded_rectangle([136, y + 26, 300 + i * 17 % 60, y + 40], 7, "#2A313B"); d.rounded_rectangle([136, y + 52, 250, y + 62], 5, "#B4BBC4"); d.text((564, y + 26), "+$1,200", "#1E8A4C", f("TextBold", 32), "ra")
    im.save(os.path.join(OUT, "placeholder.png"))

# ---------------------------------------------------------------- motion
def kick(d, rise=1.1):
    """Recoil of a hand: there in a frame, back within six, with a little give past the resting point."""
    return 0.0 if d <= 0 else d / rise * math.exp(1 - d / rise) - .13 * math.exp(-((d - 7) / 2.4) ** 2)

def _shots():
    """(frame, strength, sideways bias) of every push: one per banknote, then a sixteenth-note burst for the eruption."""
    r = np.random.default_rng(12); out = [(f, r.uniform(.8, 1.15), r.uniform(-1, 1)) for f in C.PRINTS]
    return out + [(C.beat(20 + i / 4), 2.3 if i == 0 else r.uniform(.9, 1.5) * (1.25 if i % 4 == 0 else 1), r.uniform(-1.6, 1.6)) for i in range(12)]
SHOTS = _shots()

def _bezier(a, b, c, d, t):
    k = 1 - t; return a * k ** 3 + b * 3 * k * k * t + c * 3 * k * t * t + d * t ** 3

def pose(f):
    """(location, quaternion) of the phone, and so of the left hand, at frame f."""
    from mathutils import Vector as V, Euler, noise
    deg = math.radians; m = C.phone_matrix(); home, face = m.translation, m.to_quaternion(); t = f / C.FPS
    n = lambda speed, k: noise.noise(V((t * speed, k * 5.13, 9.2)))
    if f < OUT_FROM:                                # up from the lap: the forearm swings over the desk edge while the palm turns to the face
        u = min(max((f - REACH) / (C.PHONE_SET - 1 - REACH), 0), 1); s = u ** 3 * (u * (6 * u - 15) + 10)      # minimum jerk, like any reach
        turn = min(1, s * .8 + .2 * u); s += .014 * math.exp(-((f - C.PHONE_SET + 1) / 3.0) ** 2)
        p = _bezier(V((-.165, -.520, -.090)), V((-.165, -.500, .080)), V((-.112, -.305, .158)), home, s)
        q = Euler((deg(12), deg(52), deg(-14)), "XYZ").to_quaternion().slerp(face, turn)
    else:                                           # let go of the show: down and away, gathering speed
        s = min((f - OUT_FROM) / (OUT_TO - OUT_FROM), 1) ** 1.9
        p = _bezier(home, V((-.092, -.290, .128)), V((-.165, -.440, .040)), V((-.185, -.560, -.140)), s); q = face.slerp(Euler((deg(8), deg(44), deg(-22)), "XYZ").to_quaternion(), s ** .8)
    live = C.ease((f - C.PHONE_SET + 6) / 14)       # a held phone is never still: slow drift, breath, a trace of tremor
    p = p + V((n(.55, 1) * .0019, n(.5, 2) * .0014, n(.6, 3) * .0018 + math.sin(t * 1.75) * .0005)) * live + V((n(5.2, 7), n(4.7, 8), n(5.6, 9))) * .00016 * live
    a = [n(.5, 4) * 1.0 + n(4.4, 10) * .07, n(.45, 5) * 1.3 + n(5, 11) * .08, n(.5, 6) * .8]; a = [x * live for x in a]; d = V((0, 0, 0))
    for f0, k, side in SHOTS:                       # paper leaves through the top edge, so the hand is pushed down its length and tips back
        if 0 < f - f0 < 16: r = kick(f - f0) * k; d += V((.0003 * side, -.0021, -.0006)) * r; a[0] -= 1.05 * r; a[1] += .35 * side * r; a[2] += .30 * side * r
    storm = C.ease((f - C.beat(20)) / 4) * (1 - C.ease((f - C.beat(22.8)) / 12))
    d += V((n(7.5, 12) * .0008, -.0014 + n(8.3, 13) * .0009, 0)) * storm; a[0] += (-.7 + n(7.1, 14) * .8) * storm; a[2] += n(6.6, 15) * .9 * storm
    return p + q @ d, q @ Euler([deg(x) for x in a], "XYZ").to_quaternion()

# ---------------------------------------------------------------- build
def titanium():
    """Satin titanium with thin plastic breaks for the antennas, warmer and rougher than the laptop's aluminium."""
    s = L.Shader(C.principled("PhoneTitanium", "#8B857B", .34, 1.0, Coat_Weight=.1, Coat_Roughness=.2)); q = s.node("SeparateXYZ", {0: s.node("TexCoord").outputs["Object"]}).outputs
    x, y = s.math("ABSOLUTE", q[0]), s.math("ABSOLUTE", q[1]); near = lambda v, at: s.math("COMPARE", v, at, .5 * MM)
    line = s.math("MAXIMUM", near(y, 58.5 * MM), s.math("MULTIPLY", near(x, 21 * MM), s.math("GREATER_THAN", y, 72.6 * MM)))
    cloud = s.node("TexNoise", {0: s.node("TexCoord").outputs["Object"], 2: 90, 3: 3}).outputs[0]
    s.set(Base_Color=s.mix(line, C.hexrgb("#8B857B"), C.hexrgb("#5E5A54")), Metallic=s.math("SUBTRACT", 1, line), Roughness=s.lerp(line, s.math("MULTIPLY_ADD", cloud, .22, .22), .5), Normal=s.bump(4200, 8e-6, .5)); return s.m

def build():
    L.ensure(OUT, os.path.abspath(__file__), ["glass.png", "mask.png", "placeholder.png"])
    c = C.collection("phone"); rig = bpy.data.objects.new("PhoneRoot", None); rig.empty_display_size = .02; c.objects.link(rig); rig.rotation_mode = "QUATERNION"; last = None
    for f in range(0, C.F_END + 2):
        p, q = pose(f)
        if last and last.dot(q) < 0: q.negate()
        last = q; rig.location, rig.rotation_quaternion = p, q; rig.keyframe_insert("location", frame=f); rig.keyframe_insert("rotation_quaternion", frame=f)
    C.linear(rig); w, h = C.PH_W / 2, C.PH_H / 2; tex = lambda n: os.path.join(OUT, n); area = (-w, -h, 2 * w, 2 * h); parts = []
    ti = titanium(); lipw = 1.1 * MM; ol = L.rect(-w, w, -h, h, 12.2 * MM, 14, 2.4, 12 * MM); inset = lambda d: (ol[0] - ol[1] * d, ol[1])
    m = L.Mesh(); m.band(ol, L.join(([-lipw, -lipw], [T - .6 * MM, T - .16 * MM], [0, .2], [1, 1]), L.arc(-lipw, T - 1.7 * MM, lipw, 1.58 * MM, 90, 0, 8), L.arc(-lipw, 1.7 * MM - T, lipw, 1.58 * MM, 0, -90, 8)))
    parts.append(m.build("PhoneBand", [ti], c, rig))
    # Front: one sheet of glass falling away at its rim. The picture is its own polygon, so only a few triangles emit light
    s = L.Shader(C.principled("PhoneGlass", "#020203", .04, Specular_IOR_Level=.42)); gl = (tex("glass.png"), area); L.smudge(s, *gl); pic = L.rect(-SW / 2, SW / 2, -SH / 2, SH / 2, 10.2 * MM, 9, 2.4, .2)
    m = L.Mesh(); g = m.band(inset(lipw + .05 * MM), L.join(L.arc(-.5 * MM, T - .3 * MM, .5 * MM, .3 * MM, 90, 0, 6), ([0], [T - .9 * MM], [0], [-1]))); up = np.broadcast_to((0, 0, 1), (len(pic[0]), 3))
    m.fill([g[:, 0], m.add(np.column_stack((pic[0], np.full(len(pic[0]), T))), up)]); parts.append(m.build("PhoneGlass", [s.m], c, rig))
    m = L.Mesh(); m.plate(pic, T); parts.append(m.build("PhoneScreen", [L.display("PhoneScreen", (-SW / 2, -SH / 2, SW, SH), os.path.join(C.WORK, "ui", "phone"), tex("placeholder.png"), PHONE_STRENGTH, PHONE_GAMMA, tex("mask.png"), gl)], c, rig))
    lens = C.principled("PhoneLens", "#060911", .06, Coat_Weight=1.0, Coat_Roughness=.02); y = SH / 2 - 5.3 * MM; m = L.Mesh()
    m.plate(L.rect(3.0 * MM, 5.6 * MM, y - 1.3 * MM, y + 1.3 * MM, 1.3 * MM, 7), T + .02 * MM); parts.append(m.build("PhoneFrontCamera", [lens], c, rig))
    # Back: matte glass, a camera bar with two lenses (only glimpsed while the hand rises and falls)
    back, dark = C.principled("PhoneBack", "#3A3835", .42), C.principled("PhoneLensRing", "#1A1A1C", .25, .9); m = L.Mesh()
    b = m.band(inset(lipw + .05 * MM), L.join(L.arc(-.6 * MM, .4 * MM - T, .6 * MM, .4 * MM, 0, -90, 5))); m.fill([b[:, -1]])
    bar = L.rect(-29 * MM, 29 * MM, 48 * MM, 65 * MM, 8.4 * MM, 10, 2.2); b = m.band(bar, L.join(([0], [-T], [0], [-1]), L.arc(-.5 * MM, -T - 1.3 * MM, .5 * MM, .5 * MM, 0, -90, 5))); m.fill([b[:, -1]])
    for x in (-19 * MM, -2 * MM): m.plate(L.rect(x - 6.4 * MM, x + 6.4 * MM, 50.1 * MM, 62.9 * MM, 6.4 * MM, 10), -T - 1.82 * MM, -1, 1); m.plate(L.rect(x - 4.6 * MM, x + 4.6 * MM, 51.9 * MM, 61.1 * MM, 4.6 * MM, 10), -T - 1.84 * MM, -1, 2)
    parts.append(m.build("PhoneBack", [back, dark, lens], c, rig))
    for name, x, y, l in (("Power", w, 24, 17), ("Up", -w, 31, 9.5), ("Down", -w, 19, 9.5), ("Action", -w, 44, 6)):
        o = C.rounded_box("Phone" + name, (.9 * MM, l * MM, 2.7 * MM), .42 * MM, 4, c, ti); o.location = (x - math.copysign(.02 * MM, x), y * MM, 0); o.parent = rig; parts.append(o)
    for o in parts: C.visible(o, C.PHONE_IN - 1, OUT_TO)

if __name__ == "__main__" and "bake" in sys.argv: bake()
