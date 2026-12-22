"""The notebook (module "laptop"): unibody base, backlit keyboard, trackpad, hinge, lid and display.

Textures (key legends, key glow, smudges, dust, display mask) are baked once into WORK/laptop; build() bakes them when they are
missing. To redo them: $PROMO_WORK/../venv/bin/python promo/film/blender/laptop.py bake
phone.py borrows the mesh builder, the shader helper and the grime painter from here.
"""
import os, sys, math, glob, subprocess, importlib.util
import numpy as np

if importlib.util.find_spec("bpy") is None:
    # Baking runs in plain Python (Pillow, scipy). common.py only needs these two names to import there.
    import types
    sys.modules["bpy"], mu = types.ModuleType("bpy"), types.ModuleType("mathutils")
    mu.Vector, mu.Euler, mu.Matrix, mu.Quaternion, mu.noise = (lambda v: np.array(v, float)), (lambda *a: a), None, None, None
    sys.modules["mathutils"] = mu
import bpy
import common as C

OUT = os.path.join(C.WORK, "laptop")
SCREEN_STRENGTH, SCREEN_GAMMA = 2.0, 1.12           # radiance of display white; gamma > 1 keeps a dark UI dark under AgX
LEGEND_STRENGTH, GLOW_STRENGTH = .85, .15           # keyboard backlight: the letters, and what leaks out around the caps
MM = .001

# ---------------------------------------------------------------- keyboard layout (metres, world x/y)
U, ROW, GAP, KB_TOP = 19.03 * MM, 17.65 * MM, 2.5 * MM, -14.0 * MM   # key pitch, row pitch, gap between caps, rear edge
KB_W, KB_H, RIM = 14.5 * U, 6 * ROW, 1.1 * MM
WELL = (-KB_W / 2 - RIM, KB_W / 2 + RIM, KB_TOP - KB_H - RIM, KB_TOP + RIM)     # x0, x1, y0, y1 of the black key well
WELL_DEEP = 1.5 * MM
SPEAKER = (141.6 * MM, 152.2 * MM, -118.0 * MM, -16.0 * MM)                     # |x| from, to, y from, to
_1 = lambda ks: [(k, 1) for k in ks]
ROWS = [[("esc", 1.5)] + _1([f"F{i}" for i in range(1, 13)]) + [("power", 1)],
        _1(["~`", "!1", "@2", "#3", "$4", "%5", "^6", "&7", "*8", "(9", ")0", "_-", "+="]) + [("delete", 1.5)],
        [("tab", 1.5)] + _1("QWERTYUIOP") + _1(["{[", "}]", "|\\"]),
        [("caps lock", 1.75)] + _1("ASDFGHJKL") + _1([":;", "\"'"]) + [("return", 1.75)],
        [("shift", 2.25)] + _1("ZXCVBNM") + _1(["<,", ">.", "?/"]) + [("shift ", 2.25)],
        [("fn", 1), ("control", 1), ("option", 1), ("command", 1.25), ("", 5), ("command ", 1.25), ("option ", 1), ("left", 1), ("updown", 1), ("right", 1)]]

def keycaps():
    """(label, centre x, centre y, width, depth) of all 78 caps."""
    out = []
    for r, row in enumerate(ROWS):
        x, y, d = -KB_W / 2, KB_TOP - (r + .5) * ROW, ROW - GAP; half = (d - .9 * MM) / 2
        for k, u in row:
            c, w = x + u * U / 2, u * U - GAP; x += u * U; low = y - d / 2 + half / 2
            if k == "updown": out += [("up", c, y + d / 2 - half / 2, w, half), ("down", c, low, w, half)]
            elif k in ("left", "right"): out.append((k, c, low, w, half))
            else: out.append((k, c, y, w, d))
    return out

# ================================================================ bake (plain Python)
def ss(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)

def fog(shape, sig, rng):
    """Smooth random field, about 0..1. sig in pixels; built small and enlarged because the blurs are wide."""
    from scipy.ndimage import gaussian_filter, zoom
    k = max(1, int(sig / 3)); a = gaussian_filter(rng.normal(size=(shape[0] // k + 9, shape[1] // k + 9)), sig / k)
    a = zoom(a, k, order=1)[:shape[0], :shape[1]]
    return np.clip(.5 + .22 * (a - a.mean()) / a.std(), 0, 1).astype(np.float32)

def grime(w, h, px, seed, prints=(), drags=(), palms=(), dust=500, hairs=6):
    """What hands and air leave on a surface of w x h mm: RGB = grease, dust, wear. Positions in mm from the top left.
    prints (x, y, angle, strength); drags (centre x, y, radius, from deg, to deg, width, strength); palms (x, y, a, b, angle, strength)."""
    from PIL import Image, ImageDraw
    rng = np.random.default_rng(seed); H, W = round(h * px), round(w * px)
    Y, X = (np.mgrid[:H, :W] / px).astype(np.float32); g = np.zeros((H, W), np.float32)
    blot, skin, broad = fog((H, W), 4 * px, rng), fog((H, W), .45 * px, rng), fog((H, W), 22 * px, rng)
    def add(v, box=slice(None)): g[box] = 1 - (1 - g[box]) * (1 - np.clip(v, 0, 1))
    for x, y, a, b, rot, k in palms:
        c, s = math.cos(math.radians(rot)), math.sin(math.radians(rot)); dx, dy = X - x, Y - y
        add(k * ss(1.15, .1, np.hypot((dx * c + dy * s) / a, (dy * c - dx * s) / b) + .55 * (broad - .5) + .25 * (blot - .5)) * (.72 + .28 * skin))
    for cx, cy, R, a0, a1, width, k in drags:                       # a fingertip leaves streaks along its path, densest where it landed
        r, th = np.hypot(X - cx, Y - cy), np.degrees(np.arctan2(Y - cy, X - cx)); d = (r - R) / width
        s = ((th - a0) % 360) / (a1 - a0) - (1 - np.sqrt(np.clip(1 - 4 * d * d, 0, 1))) * width / 2 / (R * math.radians(a1 - a0))
        streak = np.convolve(rng.random(160), (.25, .5, .25), "same"); streak = np.interp(d, np.linspace(-.5, .5, 160), streak)
        add(k * (s < 1) * ss(0, .05, s) * ss(1, .35, s) * ss(.5, .36, abs(d)) * (.15 + .85 * streak) * (.55 + .45 * blot))
    for x, y, rot, k in prints:                                     # ridges bent around a core, patchy where the skin was dry
        a, b = rng.uniform(6.2, 7.6), rng.uniform(8.0, 10.0); n = 13; x0, y0 = max(0, round((x - n) * px)), max(0, round((y - n) * px))
        box = np.s_[y0:min(H, round((y + n) * px)), x0:min(W, round((x + n) * px))]
        c, s = math.cos(math.radians(rot)), math.sin(math.radians(rot)); dx, dy = X[box] - x, Y[box] - y; u, v = dx * c + dy * s, dy * c - dx * s
        if not u.size: continue
        core = np.hypot(u * 1.1, (v + 1.8) * .75) + 1.6 * broad[box] + .9 * blot[box]
        lean = rng.uniform(0, 2 * math.pi); edge = ss(1.0, .55, np.hypot(u / a, v / b) + .30 * (blot[box] - .5)) * ss(-1.1, .5, (u * math.cos(lean) + v * math.sin(lean)) / a)
        add(k * edge * (.35 + .65 * ss(.25, .6, blot[box])) * (.35 + .65 * (.5 + .5 * np.cos(core * 2 * math.pi / .5))), box)
    grease = np.clip(g + .10 * ss(.45, .8, broad) * skin, 0, 1)     # a thin film everywhere the hand rests now and then
    spots = np.zeros((H, W), np.float32)
    for _ in range(dust):
        x, y, r, k = rng.uniform(1, W - 2), rng.uniform(1, H - 2), px * min(.24, rng.lognormal(-2.6, .55)), rng.uniform(.35, 1); m = int(r + 2)
        yy, xx = np.mgrid[max(0, int(y) - m):min(H, int(y) + m + 1), max(0, int(x) - m):min(W, int(x) + m + 1)]
        spots[yy, xx] = np.maximum(spots[yy, xx], k * np.clip(r + .5 - np.hypot(xx - x, yy - y), 0, 1))
    im, wear = Image.fromarray((spots * 255).astype(np.uint8)), Image.new("L", (W, H)); d, dw = ImageDraw.Draw(im), ImageDraw.Draw(wear)
    for _ in range(hairs):
        p, a, bend = rng.uniform((0, 0), (W, H)), rng.uniform(0, 6.3), rng.normal(0, .12); path = [tuple(p)]
        for _ in range(int(rng.uniform(8, 22))): a += bend + rng.normal(0, .08); p = p + .22 * px * np.array((math.cos(a), math.sin(a))); path.append(tuple(p))
        d.line(path, fill=int(rng.uniform(70, 150)), width=1)
    for _ in range(int(w * h / 500)):                               # hairline scratches, mostly along the way a sleeve slides
        p, a, l = rng.uniform((0, 0), (W, H)), rng.normal(0, .5), px * rng.uniform(4, 45)
        dw.line([tuple(p), (p[0] + l * math.cos(a), p[1] + l * math.sin(a))], fill=int(rng.uniform(25, 90)), width=1)
    b = np.clip(.62 * broad + .25 * blot + np.asarray(wear) / 255 * .55, 0, 1)
    return Image.fromarray((np.dstack((grease, np.asarray(im) / 255, b)) * 255).astype(np.uint8))

def legends(d, S, ox, oy):
    """Draw every key legend on ImageDraw d at S px per mm; ox, oy = keyboard origin (rear left) in mm."""
    from PIL import ImageFont
    path, cache = os.path.join(C.WORK, "fonts", "BrahmaText.ttf"), {}
    def font(cap):                                                  # sized by cap height, the way keyboards are specified
        if cap not in cache:
            b = ImageFont.truetype(path, 1000).getbbox("H", anchor="ls"); cache[cap] = ImageFont.truetype(path, round(cap * S * 1000 / -b[1]))
        return cache[cap]
    lw = round(.27 * S); at = lambda x, y: (x * S, y * S)
    def text(x, y, t, cap, anchor="mm"):
        if anchor == "mm": l, tp, r, b = font(cap).getbbox(t, anchor="ls"); d.text((x * S - (l + r) / 2, y * S - (tp + b) / 2), t, 255, font(cap), "ls")
        else: d.text(at(x, y), t, 255, font(cap), anchor)
    def line(*p): d.line([at(*q) for q in p], 255, lw, "curve")
    def tri(x, y, w, h, dx=1, dy=0):                                # solid arrow pointing along (dx, dy)
        d.polygon([at(x + dx * w / 2, y + dy * w / 2), at(x - dx * w / 2 - dy * h / 2, y - dy * w / 2 - dx * h / 2), at(x - dx * w / 2 + dy * h / 2, y - dy * w / 2 + dx * h / 2)], 255)
    def arc(x, y, r, a0=0, a1=360): d.arc([*at(x - r, y - r), *at(x + r, y + r)], a0, a1, 255, lw)
    def speaker(x, y, n):
        d.polygon([at(x - 1.3, y - .35), at(x - .85, y - .35), at(x - .2, y - .95), at(x - .2, y + .95), at(x - .85, y + .35), at(x - 1.3, y + .35)], 255)
        for i in range(n): arc(x - .35, y, .85 + .6 * i, -48, 48)
        if n == 0: line((x + .35, y - .5), (x + 1.35, y + .5)); line((x + 1.35, y - .5), (x + .35, y + .5))
    def sun(x, y, r):
        arc(x, y, r)
        for i in range(8): a = i * math.pi / 4; line((x + (r + .4) * math.cos(a), y + (r + .4) * math.sin(a)), (x + (r + .85) * math.cos(a), y + (r + .85) * math.sin(a)))
    def loop(x, y, q=.5, r=.42):                                    # the looped square of the command key
        for i in (-1, 1): line((x + i * q, y - q - r), (x + i * q, y + q + r)); line((x - q - r, y + i * q), (x + q + r, y + i * q))
        for sx, sy, a in ((-1, -1, 90), (1, -1, 180), (1, 1, 270), (-1, 1, 0)): arc(x + sx * (q + r), y + sy * (q + r), r + .13, a, a + 270)
    icon = dict(F1=lambda x, y: sun(x, y, .5), F2=lambda x, y: sun(x, y, .75), F6=lambda x, y: (arc(x, y, 1.05, 20, 290), arc(x + .75, y - .45, .95, 75, 205)),
                F3=lambda x, y: [d.rectangle([*at(x + a, y + b), *at(x + a + w, y + b + h)], outline=255, width=round(lw * .8)) for a, b, w, h in ((-1.5, -.9, 1.3, 1.8), (.15, -.9, 1.35, .75), (.15, .15, 1.35, .75))],
                F4=lambda x, y: (arc(x - .2, y - .2, .8), line((x + .4, y + .4), (x + 1.15, y + 1.15))),
                F5=lambda x, y: (d.rounded_rectangle([*at(x - .42, y - 1.25), *at(x + .42, y + .2)], .42 * S, 255), arc(x, y - .2, .85, 0, 180), line((x, y + .65), (x, y + 1.2))),
                F7=lambda x, y: (tri(x - .65, y, 1.2, 1.5, -1), tri(x + .65, y, 1.2, 1.5, -1)), F9=lambda x, y: (tri(x - .65, y, 1.2, 1.5), tri(x + .65, y, 1.2, 1.5)),
                F8=lambda x, y: (tri(x - .7, y, 1.2, 1.5), line((x + .45, y - .75), (x + .45, y + .75)), line((x + 1.15, y - .75), (x + 1.15, y + .75))),
                F10=lambda x, y: speaker(x, y, 0), F11=lambda x, y: speaker(x, y, 1), F12=lambda x, y: speaker(x, y, 2))
    for k, cx, cy, w, h in keycaps():
        x, y = (cx + KB_W / 2) * 1e3 + ox, (KB_TOP - cy) * 1e3 + oy; w, h = w * 1e3, h * 1e3
        l, r, lo, hi = x - w / 2 + 2.1, x + w / 2 - 2.1, y + h / 2 - 2.9, y - h / 2 + 3.6; right = k.endswith(" "); name = k.strip()
        if k in icon: icon[k](x, y - 1.7); text(x, y + 3.6, k, 1.45)
        elif k == "power": arc(x, y, 1.7, -50, 230); line((x, y - 2.3), (x, y - .4))
        elif k in ("left", "right", "up", "down"): tri(x, y, 1.75, 2.2, *dict(left=(-1, 0), right=(1, 0), up=(0, -1), down=(0, 1))[k])
        elif len(k) == 1: text(x, y, k, 3.5)
        elif len(k) == 2 and k != "fn": text(x, y - 3.1, k[0], 2.7); text(x, y + 3.1, k[1], 2.7)
        elif name in ("control", "option", "command"):
            tx, sx = (l, r - 1.1) if not right else (r, l + 1.1); text(tx if name == "command" else x, lo + 1.0, name, 1.65, ("rs" if right else "ls") if name == "command" else "ms")
            if name == "command": loop(sx, hi - .3)
            elif name == "option": line((sx - 1.15, hi - .85), (sx - .5, hi - .85), (sx + .45, hi + .6), (sx + 1.15, hi + .6)); line((sx + .3, hi - .85), (sx + 1.15, hi - .85))
            else: line((sx - .8, hi + .3), (sx, hi - .5), (sx + .8, hi + .3))
        elif k == "fn": text(r, hi + .7, "fn", 1.8, "rs"); gx, gy = l + 1.2, lo; arc(gx, gy, 1.2); line((gx - 1.2, gy), (gx + 1.2, gy)); d.ellipse([*at(gx - .55, gy - 1.2), *at(gx + .55, gy + 1.2)], outline=255, width=lw)
        elif k: far = right or k in ("delete", "return"); text(r if far else l, lo + 1.0, name, 1.95, "rs" if far else "ls")

def bake():
    from PIL import Image, ImageDraw, ImageFilter
    from scipy.ndimage import distance_transform_edt
    os.makedirs(OUT, exist_ok=True); save = lambda im, n: im.save(os.path.join(OUT, n))
    w, h = C.LAP_W * 1e3, C.LAP_D * 1e3; px = 2048 / w; r = np.random.default_rng(7)
    # Lid: opened and closed by the front edge, carried on the right, wiped now and then
    save(grime(w, h, px, 11, [(136, 207, 12, .42), (163, 214, -6, .55), (171, 196, -20, .30), (262, 96, 38, .50), (274, 113, 30, .42), (256, 137, 22, .30), (47, 183, -34, .38), (222, 186, 64, .26), (98, 62, 15, .22)],
               [(40, 420, 300, 262, 306, 74, .16), (150, -190, 330, 62, 104, 62, .13), (330, 330, 210, 200, 246, 24, .22), (190, 340, 165, 236, 262, 12, .24)],
               [(236, 150, 46, 30, 32, .34), (76, 140, 38, 52, -18, .24)], 950, 13), "lid.png")
    # Deck: palms left and right of the trackpad, a trackpad full of short swipes
    swipes = [(r.uniform(110, 210) + 60, r.uniform(140, 195) + 45, r.uniform(50, 95), a := r.uniform(196, 236), a + r.uniform(12, 34), r.uniform(8, 11), r.uniform(.25, .6)) for _ in range(17)]
    save(grime(w, h, px, 23, [(176, 150, 5, .8), (170, 163, -8, .6), (158, 214, 0, .5), (82, 131, 20, .45), (240, 129, -18, .5)], swipes,
               [(46, 176, 40, 52, 14, .50), (267, 174, 40, 52, -14, .58), (178, 158, 24, 20, 0, .4)], 800, 9), "deck.png")
    save(grime(C.SCR_W * 1e3 + 7, C.SCR_H * 1e3 + 20, 2048 / 309, 31, [(292, 24, 30, .5), (284, 40, 20, .4), (18, 60, -25, .4), (150, 8, 0, .5)],
               [(60, 420, 330, 255, 300, 60, .22), (200, -140, 260, 60, 112, 48, .18), (330, 160, 120, 150, 200, 12, .3)], [], 420, 6), "glass.png")
    # Legends and the light leaking around the caps share one map over the key well
    ww, wh = (WELL[1] - WELL[0]) * 1e3, (WELL[3] - WELL[2]) * 1e3; s = 2048 / ww; size = (2048, round(wh * s)); k = 4
    im = Image.new("L", (size[0] * k, size[1] * k)); legends(ImageDraw.Draw(im), s * k, RIM * 1e3, RIM * 1e3); save(im.resize(size, Image.LANCZOS), "legends.png")
    im = Image.new("L", size); d = ImageDraw.Draw(im)
    for _, cx, cy, kw, kh in keycaps():
        x, y = (cx - WELL[0]) * 1e3, (WELL[3] - cy) * 1e3; d.rounded_rectangle([(x - kw * 500) * s, (y - kh * 500) * s, (x + kw * 500) * s, (y + kh * 500) * s], 1.6 * s, 255)
    gap = distance_transform_edt(np.asarray(im) < 128) / s; g = np.exp(-gap / .38) * (.25 + .75 * fog(gap.shape, 11 * s, r))
    save(Image.fromarray((g * 255).astype(np.uint8)), "glow.png")
    # Display mask: rounded corners and the camera notch
    sw, sh = C.SCR_W * 1e3, C.SCR_H * 1e3; s = 2048 / sw; k = 3; im = Image.new("L", (2048 * k, round(sh * s) * k)); d = ImageDraw.Draw(im); s *= k
    d.rounded_rectangle([0, 0, sw * s, (sh + 9) * s], 3.4 * s, 255); d.rounded_rectangle([0, sh / 2 * s, sw * s, sh * s], 1.1 * s, 255)
    d.rounded_rectangle([(sw / 2 - 7.4) * s, -4 * s, (sw / 2 + 7.4) * s, 3.0 * s], 1.3 * s, 0); save(im.resize((2048, round(sh * s / k)), Image.LANCZOS), "mask.png")
    # Stand-in desktop until the real UI sequence exists
    W, H = 1664, 1080; y, x = np.mgrid[:H, :W] / H; a = np.exp(-((x - 1.25) ** 2 + (y - 1.05) ** 2) * 2.6)[..., None]; b = np.exp(-((x - .1) ** 2 + (y + .1) ** 2) * 1.6)[..., None]
    im = Image.fromarray(np.clip(np.array((14, 18, 26)) + a * np.array((200, 96, 22)) + b * np.array((20, 46, 88)), 0, 255).astype(np.uint8)); d = ImageDraw.Draw(im)
    d.rounded_rectangle([150, 110, 1514, 960], 20, "#12161D", "#2B313B", 2); d.rectangle([152, 170, 420, 958], "#0E1217")
    for i in range(7): d.rounded_rectangle([184, 214 + i * 52, 184 + (150, 190, 120, 170, 140, 180, 110)[i], 230 + i * 52], 8, "#FFB224" if i == 1 else "#3A424E")
    for i in range(6): X, Y = 460 + (i % 3) * 344, 220 + (i // 3) * 360; d.rounded_rectangle([X, Y, X + 316, Y + 330], 14, "#1B212A"); d.rounded_rectangle([X + 20, Y + 20, X + 296, Y + 210], 10, ("#7A4A1E", "#24405E", "#5B3350", "#2F5444", "#6A5A2C", "#3D3F6B")[i]); d.rounded_rectangle([X + 20, Y + 236, X + 210, Y + 252], 8, "#E9E2D4")
    save(im, "placeholder.png")

def ensure(folder, script, files):
    """Bake once, with the crew's Python, if any of the files is missing."""
    if all(os.path.exists(os.path.join(folder, f)) for f in files): return
    subprocess.run([os.path.join(C.WORK, "..", "venv", "bin", "python"), script, "bake"], check=True, env=dict(os.environ, PROMO_WORK=C.WORK))

# ================================================================ geometry
def rect(x0, x1, y0, y1, r, seg=10, e=2.0, step=.02, dense=()):
    """Rounded rectangle, counter-clockwise: (points, outward normals). r: one radius or (front left, front right, rear right, rear left).
    e > 2 eases the curvature into the corners, as real enclosures do. dense: extra x positions on the front edge."""
    r = (r,) * 4 if np.isscalar(r) else r; th = np.linspace(0, math.pi / 2, seg + 1); c, s = np.cos(th).clip(0, 1), np.sin(th).clip(0, 1)
    q, n = np.stack((c, s), 1) ** (2 / e), np.stack((c, s), 1) ** (2 - 2 / e); n /= np.linalg.norm(n, axis=1, keepdims=True); P, N = [], []
    cs = ((x1 - r[1], y0 + r[1], r[1], -90), (x1 - r[2], y1 - r[2], r[2], 0), (x0 + r[3], y1 - r[3], r[3], 90), (x0 + r[0], y0 + r[0], r[0], 180))
    for i, (cx, cy, rr, a) in enumerate(cs):
        R = np.round(np.array(((math.cos(math.radians(a)), math.sin(math.radians(a))), (-math.sin(math.radians(a)), math.cos(math.radians(a))))), 9)
        P.append(np.array((cx, cy)) + rr * q @ R); N.append(n @ R); a = P[-1][-1]
        nx = cs[(i + 1) % 4]; b = np.array((nx[0], nx[1])) + nx[2] * np.round((math.cos(math.radians(nx[3])), math.sin(math.radians(nx[3]))), 9)
        t = np.linspace(0, 1, max(2, int(np.linalg.norm(b - a) / step) + 1))[1:-1]
        if i == 3 and len(dense): t = np.unique(np.concatenate((t, (np.asarray(dense) - a[0]) / (b[0] - a[0])))); t = t[(t > 0) & (t < 1)]
        P.append(a + t[:, None] * (b - a)); N.append(np.broadcast_to(n[-1] @ R, (len(t), 2)))
    P, N = np.concatenate(P), np.concatenate(N); keep = np.linalg.norm(P - np.roll(P, 1, 0), axis=1) > 1e-8; return P[keep], N[keep]     # circles have no straight edges

def arc(o, z, a, b, f0, f1, n=5):
    """Profile piece: elliptical radius a x b centred on (o, z), normal angle f0 -> f1 degrees. Returns o, z, do, dz."""
    f = np.radians(np.linspace(f0, f1, n)); s = 1 if f1 < f0 else -1
    return o + a * np.cos(f), z + b * np.sin(f), s * a * np.sin(f), -s * b * np.cos(f)

def join(*parts):
    """Chain profile pieces; plain ones are repeated when another piece varies along the outline."""
    n = max(len(p[0]) if np.ndim(p[0]) == 2 else 0 for p in parts)
    return [np.concatenate([np.broadcast_to(np.asarray(p[i], float), (n, np.shape(p[i])[-1])) if n else np.asarray(p[i], float) for p in parts], -1) for i in range(4)]

class Mesh:
    """Vertices with analytic normals, so hairline radii beside big flat faces shade like machined metal."""
    def __init__(s): s.v, s.n, s.w, s.quads, s.tris, s.k = [], [], [], [], [], 0
    def add(s, v, n, w=0.0):
        i = s.k; s.v.append(np.asarray(v, float)); s.n.append(np.asarray(n, float)); s.w.append(np.full(len(v), w)); s.k += len(v); return np.arange(i, s.k)
    def grid(s, idx, mat=0, wrap=True):
        a = idx if wrap else idx[:-1]; b = np.roll(idx, -1, 0) if wrap else idx[1:]
        q = np.stack((a[:, :-1], b[:, :-1], b[:, 1:], a[:, 1:]), 2).reshape(-1, 4); s.quads.append(np.column_stack((q, np.full(len(q), mat))))
    def band(s, ol, prof, mat=0, side=1, w=0.0, lift=0.0):
        """Sweep a profile (outward offset, height and their tangents; (M,) or per outline point (N, M)) around the outline ol.
        side = -1 when the solid lies outside the outline (holes)."""
        P, N = ol; o, z, do, dz = (np.broadcast_to(np.asarray(a, float), (len(P), np.shape(a)[-1])) for a in prof); z = z + lift
        step = np.linalg.norm(np.roll(P, -1, 0) - np.roll(P, 1, 0), axis=1)[:, None]; along = lambda a: (np.roll(a, -1, 0) - np.roll(a, 1, 0)) / step
        t = np.stack((-N[:, 1], N[:, 0]), 1)[:, None]; a = along(o) * dz - along(z) * do
        v = np.concatenate((P[:, None] + N[:, None] * o[..., None], z[..., None]), 2)
        n = np.concatenate((t * a[..., None] - N[:, None] * dz[..., None], do[..., None]), 2) * side; n /= np.linalg.norm(n, axis=2, keepdims=True)
        idx = s.add(v.reshape(-1, 3), n.reshape(-1, 3), w).reshape(o.shape); s.grid(idx, mat); return idx
    def fill(s, loops, mat=0):
        """Flat face bounded by vertex loops: the outside first, then the holes."""
        from mathutils import Vector; from mathutils.geometry import tessellate_polygon
        v, flat = np.concatenate(s.v), np.concatenate(loops); t = np.array(tessellate_polygon([[Vector(v[i]) for i in l] for l in loops]))
        s.tris.append(np.column_stack((flat[t], np.full(len(t), mat))))
    def plate(s, ol, z, up=1, mat=0, holes=()):
        """Flat face at height z with its own vertices (hard edge)."""
        loops = [s.add(np.column_stack((o[0], np.full(len(o[0]), z))), np.broadcast_to((0, 0, up), (len(o[0]), 3))) for o in (ol, *holes)]; s.fill(loops, mat)
    def rod(s, prof, seg=48, mat=0):
        """Turned part around the X axis: profile x, radius and their tangents."""
        x, r, dx, dr = (np.asarray(a, float) for a in prof); a = np.linspace(0, 2 * math.pi, seg, endpoint=False)[:, None]; c, k = np.cos(a), np.sin(a); f = np.ones_like(a)
        n = np.stack((-dr * f, dx * c, dx * k), 2); idx = s.add(np.stack((x * f, r * c, r * k), 2).reshape(-1, 3), (n / np.linalg.norm(n, axis=2, keepdims=True)).reshape(-1, 3))
        s.grid(idx.reshape(seg, -1), mat)
    def build(s, name, mats, coll, parent=None):
        v, n = np.concatenate(s.v), np.concatenate(s.n); faces, mi = [], []
        for part, k in ((s.quads, 4), (s.tris, 3)):
            if not part: continue
            f = np.concatenate(part); q, m = f[:, :k], f[:, k]                    # wind every face to agree with its normals
            g = np.cross(v[q[:, 2]] - v[q[:, 0]], v[q[:, 3]] - v[q[:, 1]]) if k == 4 else np.cross(v[q[:, 1]] - v[q[:, 0]], v[q[:, 2]] - v[q[:, 0]])
            bad = (g * n[q].sum(1)).sum(1) < 0; q[bad] = q[bad][:, ::-1]; faces += q.tolist(); mi.append(m)
        me = bpy.data.meshes.new(name); me.from_pydata(v.tolist(), [], faces, shade_flat=False)
        for m in mats: me.materials.append(m)
        me.polygons.foreach_set("material_index", np.concatenate(mi).astype(np.int32)); me.normals_split_custom_set_from_vertices(n)
        uv = me.uv_layers.new(name="UVMap"); li = np.empty(len(me.loops), np.int32); me.loops.foreach_get("vertex_index", li); uv.data.foreach_set("uv", v[li][:, :2].astype(np.float32).ravel())
        me.attributes.new("wear", "FLOAT", "POINT").data.foreach_set("value", np.concatenate(s.w).astype(np.float32))
        ob = bpy.data.objects.new(name, me); coll.objects.link(ob); ob.parent = parent; return ob

def hole(e, deep): return join(arc(e, -e, -e, e, 90, 0), ([0], [-deep], [0], [-1]))    # rounded lip, then straight down

def lip(s, e, D, H, M=5, K=8):
    """Front lip of the base: a plain radius e where s = 0, a finger scoop D deep and H high where s = 1."""
    s = np.asarray(s, float)[:, None]; f0 = math.atan2(D, H); d = -.35 + .68 * s; f1, f2 = f0 - d, f0 + d; t = np.linspace(0, 1, M)
    def bow(cx, cz, f): return cx + e * np.cos(f), cz + e * np.sin(f), np.sin(f), -np.cos(f)
    a, b = bow(-e - D * s, -e, math.pi / 2 + (f1 - math.pi / 2) * t), bow(-e, -e - H * s, f2 * (1 - t))
    x1, y1, x2, y2 = a[0][:, -1:], a[1][:, -1:], b[0][:, :1], b[1][:, :1]; L = np.hypot(x2 - x1, y2 - y1); t = np.linspace(0, 1, K + 1)[1:-1]
    h = 2 * t ** 3 - 3 * t ** 2 + 1, t ** 3 - 2 * t ** 2 + t, 3 * t ** 2 - 2 * t ** 3, t ** 3 - t ** 2; g = 6 * t * t - 6 * t, 3 * t * t - 4 * t + 1, 6 * t - 6 * t * t, 3 * t * t - 2 * t
    mix = lambda w, p, m, q, n: w[0] * p + w[1] * m + w[2] * q + w[3] * n
    sx, sy, ex, ey = L * np.sin(f1), -L * np.cos(f1), L * np.sin(f2), -L * np.cos(f2)
    return join(a, (mix(h, x1, sx, x2, ex), mix(h, y1, sy, y2, ey), mix(g, x1, sx, x2, ex), mix(g, y1, sy, y2, ey)), b)

def cap(m, x, y, w, d, top, wear, skirt=1.15 * MM, e=.32 * MM, dish=.15 * MM):
    """One key: sharp little radius, straight skirt, and a shallow dish so every cap catches the light differently."""
    ol = rect(x - w / 2, x + w / 2, y - d / 2, y + d / 2, 1.7 * MM, 4, 2.2, 4 * MM); idx = m.band(ol, join(arc(-e, -e, e, e, 90, 0, 4), ([0], [-skirt], [0], [-1])), w=wear, lift=top)
    edge = ol[0] - ol[1] * e - (x, y); grad = ol[1] / (ol[1] * edge).sum(1, keepdims=True); rings = [idx[:, 0]]
    for s in (.93, .8, .6, .35):
        rings.append(m.add(np.column_stack((edge * s + (x, y), np.full(len(edge), top - dish * (1 - s * s)))), np.column_stack((-2 * dish * s * grad, np.ones(len(edge)))) / np.hypot(1, 2 * dish * s * np.linalg.norm(grad, axis=1))[:, None], wear))
    m.grid(np.stack(rings, 1)); c = m.add([(x, y, top - dish)], [(0, 0, 1)], wear)[0]; r = rings[-1]
    m.tris.append(np.column_stack((r, np.roll(r, -1), np.full(len(r), c), np.zeros(len(r), int))))

# ================================================================ shading
class Shader:
    """Terse wiring around one Principled material."""
    def __init__(s, m): s.m, s.nt = m, m.node_tree; s.p = next(n for n in s.nt.nodes if n.type == "BSDF_PRINCIPLED")
    def feed(s, sock, v):
        if isinstance(v, bpy.types.NodeSocket): s.nt.links.new(v, sock)
        else: sock.default_value = v
    def node(s, kind, inputs=None, **attrs):
        n = s.nt.nodes.new("ShaderNode" + kind)
        for k, v in attrs.items(): setattr(n, k, v)
        for k, v in (inputs or {}).items(): s.feed(n.inputs[k], v)
        return n
    def set(s, **inputs):
        for k, v in inputs.items(): s.feed(s.p.inputs[k.replace("_", " ")], v)
        return s
    def math(s, op, *a, clamp=False):
        return s.node("Math", dict(enumerate(a)), operation=op, use_clamp=clamp).outputs[0]
    def lerp(s, f, a, b): return s.node("Mix", {0: f, 2: a, 3: b}, data_type="FLOAT").outputs[0]
    def mix(s, f, a, b): return s.node("Mix", {0: f, 6: a, 7: b}, data_type="RGBA").outputs[2]
    def plan(s, x0, y0, w, h):
        """Object-space x, y -> 0..1 over a rectangle: everything here is read from above, so no UV unwrapping is needed."""
        return s.node("Mapping", {0: s.node("TexCoord").outputs["Object"], 1: (-x0 / w, -y0 / h, 0), 3: (1 / w, 1 / h, 1)}).outputs[0]
    def image(s, path, uv, data=True):
        im = bpy.data.images.load(path, check_existing=True)
        if data: im.colorspace_settings.name = "Non-Color"
        return s.node("TexImage", {0: uv}, image=im, extension="EXTEND").outputs[0]
    def grime(s, path, uv): return s.node("SeparateColor", {0: s.image(path, uv)}).outputs[:3]
    def bump(s, scale, dist, strength=1.0, detail=1.0, height=None):
        h = height or s.node("TexNoise", {0: s.node("TexCoord").outputs["Object"], 2: scale, 3: detail}).outputs[0]
        return s.node("Bump", {0: strength, 1: dist, 3: h}).outputs[0]
    def value(s, keys):
        """A number animated by (frame, value) keys."""
        o = s.node("Value").outputs[0]
        for f, v in keys: o.default_value = v; o.keyframe_insert("default_value", frame=f)
        return o

ALU, DUST = "#5B5D62", C.hexrgb("#8F887C")

def aluminium(name, tex, area, speakers=False):
    """Bead-blasted, anodised: a broad metal lobe, a tighter one from the oxide layer, darker and slicker where fingers were."""
    s = Shader(C.principled(name, ALU, .4, 1.0, Coat_Weight=.22, Coat_IOR=1.6, Anisotropic=.25)); alu = C.hexrgb(ALU)
    grease, dust, wear = s.grime(os.path.join(OUT, tex), s.plan(*area)); dust = s.math("MULTIPLY", dust, .55)
    col = s.mix(dust, s.mix(grease, alu, tuple(c * .84 for c in alu[:3]) + (1,)), DUST); metal = s.math("SUBTRACT", 1, dust)
    rough = s.math("ADD", s.math("MULTIPLY_ADD", wear, .10, .33), s.math("MULTIPLY_ADD", grease, -.13, s.math("MULTIPLY", dust, .5)), clamp=True)
    if speakers:                                                    # perforation: whole holes only, so the region is tested at each hole's centre
        v = s.node("TexVoronoi", {0: s.node("TexCoord").outputs["Object"], 2: 1 / (1.12 * MM), 8: 0.0}, voronoi_dimensions="2D"); q = s.node("SeparateXYZ", {0: v.outputs["Position"]}).outputs
        box = lambda x, a, b: s.math("COMPARE", x, (a + b) / 2, (b - a) / 2); up = s.math("GREATER_THAN", s.node("SeparateXYZ", {0: s.node("NewGeometry").outputs["Normal"]}).outputs[2], .9)
        inside = s.math("MULTIPLY", s.math("MULTIPLY", box(s.math("ABSOLUTE", q[0]), *SPEAKER[:2]), box(q[1], *SPEAKER[2:])), up)
        pit = s.math("MULTIPLY", s.node("MapRange", {0: v.outputs["Distance"], 1: .33, 2: .25}, interpolation_type="SMOOTHSTEP").outputs[0], inside)
        col, metal, rough = s.mix(pit, col, (.003, .003, .003, 1)), s.math("MULTIPLY", metal, s.math("SUBTRACT", 1, pit)), s.lerp(pit, rough, .9); s.set(Coat_Weight=s.lerp(pit, .22, 0))
    s.set(Base_Color=col, Metallic=metal, Roughness=rough, Coat_Roughness=s.math("MULTIPLY_ADD", grease, -.08, .24), Tangent=s.node("Tangent", direction_type="UV_MAP", uv_map="UVMap").outputs[0])
    s.set(Normal=s.bump(6500, 8e-6, .5)); return s.m

def display(name, area, folder, fallback, strength, gamma, mask, grime, gate=None):
    """Lit pixels under one sheet of glass. The mask cuts rounded corners and camera; grease only roughens the reflection."""
    s = Shader(C.principled(name, "#000000", .04, Specular_IOR_Level=.38, IOR=1.5)); uv = s.plan(*area)
    if len(glob.glob(os.path.join(folder, "[0-9]*.png"))) >= C.F_END: im = C.sequence_node(s.nt, folder); s.feed(im.inputs[0], uv); pic = im.outputs[0]
    else: print("PLACEHOLDER", name, "- no full sequence in", folder, flush=True); pic = s.image(fallback, uv, data=False)
    on = s.math("MULTIPLY", s.image(mask, uv), strength); on = s.math("MULTIPLY", on, gate(s)) if gate else on
    s.set(Emission_Color=s.node("Gamma", {0: pic, 1: gamma}).outputs[0], Emission_Strength=on); smudge(s, *grime); s.m.cycles.emission_sampling = "FRONT"; return s.m

def smudge(s, path, area):
    """Finger marks on glass: invisible head-on, hazy where they cross a reflection."""
    grease, dust, wear = s.grime(path, s.plan(*area)); s.set(Roughness=s.math("MULTIPLY_ADD", grease, .30, s.math("MULTIPLY_ADD", wear, .03, .025)), Base_Color=s.mix(s.math("MULTIPLY", dust, .30), (0, 0, 0, 1), DUST))

# ================================================================ assembly
def build():
    ensure(OUT, os.path.abspath(__file__), ["lid.png", "deck.png", "glass.png", "legends.png", "glow.png", "mask.png", "placeholder.png"])
    c, tex, W, top = C.collection("laptop"), lambda n: os.path.join(OUT, n), C.LAP_W / 2, C.BASE_TOP; deck = (-W, -C.LAP_D, C.LAP_W, C.LAP_D); well = (WELL[0], WELL[2], WELL[1] - WELL[0], WELL[3] - WELL[2])
    alu, lidm = aluminium("LaptopAluminium", "deck.png", deck, True), aluminium("LaptopLidAluminium", "lid.png", (-W, 4 * MM - C.LAP_D, C.LAP_W, C.LAP_D))
    rubber, black = C.principled("LaptopRubber", "#0A0A0B", .62), C.principled("LaptopBlackAnodised", "#0B0B0D", .42, .6)
    f = lambda a, b: [(k, C.ease((k - a) / (b - a))) for k in range(int(a) - 1, int(b) + 2)]; lit = lambda s: s.value(f(17, 33))          # backlight fades up as the lid sensor wakes the machine

    # ---- base: machined block, scoop in the front lip, wells for keys and trackpad, a channel at the back for the hinge
    h, back, scoop = top - 1.0 * MM, -8.8 * MM, 23.5 * MM; x = np.arange(-30, 30.1, .75) * MM
    ol = rect(-W, W, -C.LAP_D, back, (.0118, .0118, .0008, .0008), 14, 2.35, .012, x); s = ss(scoop, scoop - 8 * MM, abs(ol[0][:, 0])) * (abs(ol[0][:, 1] + C.LAP_D) < 1e-6)
    m = Mesh(); outer = m.band(ol, join(lip(s, .38 * MM, 2.7 * MM, 3.3 * MM), arc(-2.6 * MM, 2.6 * MM - h, 2.6 * MM, 2.6 * MM, 0, -90, 7)), lift=top); m.fill([outer[:, -1]])
    tx, ty, g = C.TRACKPAD["x"], C.TRACKPAD["y"], .28 * MM; kw, tp = rect(*WELL, 2.7 * MM, 6), rect(tx[0] - g, tx[1] + g, ty[0] - g, ty[1] + g, 4.6 * MM, 8, 2.3)
    a, b = m.band(kw, hole(.24 * MM, .5 * MM), side=-1, lift=top), m.band(tp, hole(.13 * MM, 1.1 * MM), side=-1, lift=top); m.fill([outer[:, 0], a[:, 0], b[:, 0]])
    m.band(kw, ([0, 0], [-.5 * MM, -WELL_DEEP], [0, 0], [-1, -1]), 1, -1, lift=top); m.plate(tp, top - 1.1 * MM, mat=1)
    ledge = rect(-W, W, back - 2 * MM, 0, (.0005, .0005, .0118, .0118), 10, 2.35); r = m.band(ledge, join(arc(-.4 * MM, 8.6 * MM, .4 * MM, .4 * MM, 90, 0, 4), arc(-2.6 * MM, 3.6 * MM, 2.6 * MM, 2.6 * MM, 0, -90, 6)), 1); m.fill([r[:, 0]], 1); m.fill([r[:, -1]], 1)
    for i in (-1, 1):
        for y in (-22 * MM, 22 * MM - C.LAP_D): fx = i * (W - 26 * MM); r = m.band(rect(fx - 6 * MM, fx + 6 * MM, y - 6 * MM, y + 6 * MM, 6 * MM, 8), ([0, 0], [1.2 * MM, 0], [0, 0], [-1, -1]), 2)
    m.build("LaptopBase", [alu, black, rubber], c)

    # ---- key well floor: dark, with the backlight pooling around each cap
    s = Shader(C.principled("LaptopKeyWell", "#070708", .55)); s.set(Emission_Color=(.86, .93, 1, 1), Emission_Strength=s.math("MULTIPLY", s.math("MULTIPLY", s.image(tex("glow.png"), s.plan(*well)), GLOW_STRENGTH), lit(s)))
    s.m.cycles.emission_sampling = "NONE"; m = Mesh(); m.plate(kw, top - WELL_DEEP); m.build("LaptopKeyWell", [s.m], c)

    # ---- keys: one mesh. Too dim and small to be worth sampling as lights
    s = Shader(C.principled("LaptopKeys", "#0B0B0C", .5)); grease, dust, _ = s.grime(tex("deck.png"), s.plan(*deck)); wear = s.node("Attribute", attribute_name="wear").outputs["Fac"]
    ink = s.image(tex("legends.png"), s.plan(*well)); s.set(Base_Color=s.mix(s.math("MULTIPLY", dust, .5), s.mix(ink, C.hexrgb("#0C0C0D"), C.hexrgb("#B9BCC2")), DUST), Emission_Color=(.88, .94, 1, 1),
        Emission_Strength=s.math("MULTIPLY", s.math("MULTIPLY", ink, LEGEND_STRENGTH), lit(s)), Roughness=s.math("SUBTRACT", s.math("MULTIPLY_ADD", wear, -.20, .56), s.math("MULTIPLY", grease, .08)), Normal=s.bump(5200, 1.2e-5, .5))
    s.m.cycles.emission_sampling = "NONE"; m = Mesh(); rng = np.random.default_rng(3); kt = top + .15 * MM
    for k, x, y, w, d in keycaps(): cap(m, x, y, w, d, kt - rng.uniform(0, .05) * MM, rng.uniform(.35, .8) if k in "ETAOINSRLC" or k == "command" else rng.uniform(0, .4)) if d > .01 else cap(m, x, y, w, d, kt, .1, dish=.07 * MM)
    for k, x, y, w, d in keycaps():                                 # homing bars on F and J
        if k in ("F", "J"): r = m.band(rect(x - 1.9 * MM, x + 1.9 * MM, y - 5.1 * MM, y - 4.6 * MM, .24 * MM, 3), join(arc(-.12 * MM, .0, .12 * MM, .16 * MM, 90, 0, 3), ([0], [-.3 * MM], [0], [-1])), lift=kt); m.fill([r[:, 0]])
    m.build("LaptopKeys", [s.m], c)

    # ---- trackpad: etched glass, slightly slicker than the metal, polished by use
    s = Shader(C.principled("LaptopTrackpad", ALU, .34, .75, Coat_Weight=.35, Coat_Roughness=.2)); grease, dust, wr = s.grime(tex("deck.png"), s.plan(*deck))
    s.set(Base_Color=s.mix(s.math("MULTIPLY", dust, .5), C.hexrgb("#4C4E53"), DUST), Roughness=s.math("MULTIPLY_ADD", grease, -.13, s.math("MULTIPLY_ADD", wr, .06, .33)), Coat_Roughness=s.math("MULTIPLY_ADD", grease, -.10, .24)); m = Mesh()
    r = m.band(rect(*tx, *ty, 4.4 * MM, 8, 2.3), join(arc(-.12 * MM, -.12 * MM, .12 * MM, .12 * MM, 90, 0, 4), ([0], [-1 * MM], [0], [-1])), lift=top - .03 * MM); m.fill([r[:, 0]]); m.build("LaptopTrackpad", [s.m], c)

    # ---- hinge and lid (local space of the hinge: lid closed, display on the plane z = 0 facing down)
    hinge = bpy.data.objects.new("LaptopHinge", None); hinge.location, hinge.empty_display_size = C.HINGE, .02; c.objects.link(hinge)
    for k in range(0, C.F_END + 2): hinge.rotation_euler = (-C.lid_angle(k), 0, 0); hinge.keyframe_insert("rotation_euler", frame=k)
    C.linear(hinge); y0, y1, sy0, sy1 = 4 * MM - C.LAP_D, 1.2 * MM, -C.SCR_OFF - C.SCR_H, -C.SCR_OFF; T = C.LID_T
    body = rect(-W, W, y0, y1, .0118, 14, 2.35, .02); m = Mesh()
    r = m.band(body, join(arc(-1.9 * MM, T - 1.5 * MM, 1.9 * MM, 1.5 * MM, 90, 0, 9), arc(-.3 * MM, .4 * MM, .3 * MM, .3 * MM, 0, -90, 4), ([-1.1 * MM], [.1 * MM], [-1], [0]))); m.fill([r[:, 0]])
    m.band(body, arc(-1.6 * MM, .1 * MM, .52 * MM, .75 * MM, 0, -180, 9), 1); m.build("LaptopLid", [lidm, rubber], c, hinge)
    s = Shader(C.principled("LaptopBezel", "#020203", .04, Specular_IOR_Level=.38)); gl = (tex("glass.png"), (-154.5 * MM, sy0 - 6 * MM, .309, C.SCR_H + .020)); smudge(s, *gl)
    q = np.array(((-C.SCR_W / 2, sy0), (C.SCR_W / 2, sy0), (C.SCR_W / 2, sy1), (-C.SCR_W / 2, sy1))); inner = (body[0] - body[1] * 2.05 * MM, body[1])
    m = Mesh(); m.plate(inner, 0, -1, holes=[(q, q)]); m.build("LaptopBezel", [s.m], c, hinge)
    lens = Shader(C.principled("LaptopCamera", "#05070C", .08, Coat_Weight=1.0, Coat_Roughness=.02)).m; ring = C.principled("LaptopCameraRing", "#0C0D10", .3); m = Mesh(); cy = sy0 - .1 * MM
    for r, z, k in ((1.75, -.02, 0), (1.05, -.04, 1)): m.plate(rect(-r * MM, r * MM, cy - r * MM, cy + r * MM, r * MM, 8), z * MM, -1, k)
    m.plate(rect(3.3 * MM, 3.9 * MM, cy - .3 * MM, cy + .3 * MM, .3 * MM, 5), -.03 * MM, -1, 0); m.build("LaptopCamera", [ring, lens], c, hinge)
    m = Mesh(); R, L = 3.6 * MM, 130 * MM; m.rod(join(([-L, -L], [0, R - .5 * MM], [0, 0], [1, 1]), arc(-L + .5 * MM, R - .5 * MM, .5 * MM, .5 * MM, 180, 90, 4), arc(L - .5 * MM, R - .5 * MM, .5 * MM, .5 * MM, 90, 0, 4), ([L], [0], [0], [-1])))
    m.build("LaptopBarrel", [C.principled("LaptopBarrel", "#0C0C0E", .46)], c, hinge)

    # ---- the display: exactly C.screen_point's rectangle. It stays dark until the lid sensor trips, so no light leaks from a closed lid
    gate = lambda s: s.value([(k, C.ease((math.degrees(C.lid_angle(k)) - 4) / 10)) for k in range(0, 21)])
    me = bpy.data.meshes.new("LaptopScreen"); me.from_pydata([(*p, 0) for p in q], [], [(3, 2, 1, 0)])
    me.materials.append(display("LaptopScreen", (-C.SCR_W / 2, sy1, C.SCR_W, -C.SCR_H), os.path.join(C.WORK, "ui", "laptop"), tex("placeholder.png"), SCREEN_STRENGTH, SCREEN_GAMMA, tex("mask.png"), gl, gate=gate))
    o = bpy.data.objects.new("LaptopScreen", me); c.objects.link(o); o.parent = hinge

if __name__ == "__main__" and "bake" in sys.argv: bake()
