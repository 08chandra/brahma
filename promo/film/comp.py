"""Puts the night film together: filmed clips + empty plates + live windows + lettering + finish.
   python comp.py [--frames 145-247,300] [--out DIR] [--jobs 8]          PNG per film frame, 1080 x 1920, default $PROMO_WORK/film/night/out

How a window opens: the clip shows a scene with all its windows, the empty plate (win/*_c.png) the same place without any. Until its beat a window's place shows the empty
plate; then the window's own pixels, taken from the running clip, fly out of the laptop, overshoot, settle, and from then on the picture simply is the clip, so whatever is in
the window can step out of it. The light the windows throw on grass and fog comes with them, by distance. Everything is mixed in linear light."""
import argparse, functools, json, math, os, sys
import cv2, numpy as np
from scipy.interpolate import PchipInterpolator
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import clock as C, letters as L
from letters import smooth, blur, wide
from plates import load, N
W, H = 1080, 1920; f32 = np.float32
_v = np.arange(256) / 255; S2L = np.where(_v <= .04045, _v / 12.92, ((_v + .055) / 1.055) ** 2.4).astype(f32)
def lin(a): return S2L[a]
def enc(a): a = np.clip(a, 0, 1); return np.where(a <= .0031308, a * 12.92, 1.055 * np.maximum(a, 1e-8) ** (1 / 2.4) - .055)
LUM = f32([.2126, .7152, .0722]); BONE, AIR, GOLD = f32([1.12, 1.06, .98]), f32([.74, .84, 1.]), f32([1.18, .86, .46])
def lerp(a, b, k): return a + (b - a) * k

# ---------------------------------------------------------------- time: film frame -> clip frame
MAP = {"vigil": [(0, 13), (61, 74)], "boot": [(0, 2), (122, 94)], "reel": [(0, 39), (81, 120)], "okra": [(0, 18), (102, 120)], "bird": [(0, 10), (102, 112)], "cash": [(0, 15), (81, 96)], "end": [(0, 1), (30, 46), (52, 78), (122, 95)]}
@functools.lru_cache(2)
def _pair(n, i): a, b = load(n)[i], load(n)[i + 1]; g = [cv2.resize(cv2.cvtColor(x, cv2.COLOR_RGB2GRAY), (W // 2, H // 2), interpolation=cv2.INTER_AREA) for x in (a, b)]; d = cv2.DISOpticalFlow_create(cv2.DISOPTICAL_FLOW_PRESET_MEDIUM); up = lambda q: cv2.resize(q, (W, H)) * 2; return up(d.calc(*g, None)), up(d.calc(*g[::-1], None))
GX, GY = np.meshgrid(np.arange(W, dtype=f32), np.arange(H, dtype=f32))
def clip(n, x, tween=False):
    """The clip's picture at clip frame x, linear. tween: when the clip runs slower than the film, the picture in between is made from both neighbours."""
    a = load(n); x = min(max(x, 0), len(a) - 1); i = int(x); k = x - i
    if not tween or k < .08 or k > .92 or i + 1 >= len(a): return lin(np.asarray(a[int(round(x))]))
    p, q = _pair(n, i); r = lambda im, fl, t: cv2.remap(lin(np.asarray(im)), GX - fl[..., 0] * t, GY - fl[..., 1] * t, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE); return r(a[i], p, k) * (1 - k) + r(a[i + 1], q, 1 - k) * k
def moment(s, i): p = MAP[s]; return float(np.interp(i, [a for a, _ in p], [b for _, b in p]))

# ---------------------------------------------------------------- the empty plates, laid exactly under the clips
def sun(a, c=(379, 491), r=104):                              # centre and radius of the eclipse, from the free upper part of its edge
    g = cv2.GaussianBlur(cv2.cvtColor(a, cv2.COLOR_BGR2GRAY).astype(f32), (0, 0), 1.2); t = np.radians(np.arange(195, 345, 2))
    for _ in range(4): d = np.arange(r - 26, r + 26, .25); v = cv2.remap(g, f32(c[0] + np.cos(t)[:, None] * d), f32(c[1] + np.sin(t)[:, None] * d), cv2.INTER_LINEAR); e = d[np.gradient(v, axis=1).argmax(1)]; P = np.c_[c[0] + e * np.cos(t), c[1] + e * np.sin(t)]; q = np.linalg.lstsq(np.c_[2 * P, np.ones(len(P))], (P ** 2).sum(1), rcond=None)[0]; c = q[:2]; r = math.sqrt(q[2] + c @ c)
    return c, r
def match(a, b, name, keep=None, sky=True):                   # homography that lays picture a over picture b (BGR), from all common points and the edge of the eclipse
    sf = cv2.SIFT_create(9000, contrastThreshold=.008); (ka, da), (kb, db) = (sf.detectAndCompute(cv2.cvtColor(x, cv2.COLOR_BGR2GRAY), keep) for x in (a, b)); g = [m for m, n in cv2.BFMatcher().knnMatch(da, db, k=2) if m.distance < .7 * n.distance]
    A, B = f32([ka[m.queryIdx].pt for m in g]), f32([kb[m.trainIdx].pt for m in g]); M, ok = cv2.findHomography(A, B, cv2.USAC_MAGSAC, 1.5); ok = ok.ravel() > 0; A, B = A[ok], B[ok]
    if sky: t = np.linspace(0, 2 * np.pi, 90)[:, None]; (ca, ra), (cb, rb) = sun(a), sun(b); A2, B2 = (np.concatenate([p, f32(c + r * np.c_[np.cos(t), np.sin(t)])]) for p, c, r in ((A, ca, ra), (B, cb, rb))); M, _ = cv2.findHomography(A2, B2, 0); print(f"{name}: the eclipse sat {np.linalg.norm(ca - cb):.1f} px apart, now {np.linalg.norm(cv2.perspectiveTransform(f32([[ca]]), M)[0, 0] - cb):.2f}", end="; ")
    print(f"{len(A)} points agree, off by {np.median(np.linalg.norm(cv2.perspectiveTransform(A[None], M)[0] - B, axis=1)):.2f} px"); return M
def lay_plate(name, src):
    out = f"{N}plate/{name}_c.png"
    if os.path.exists(out): return
    a = cv2.imread(f"{N}win/{src}.png"); h, w = a.shape[:2]; s = max(W / w, H / h); a = cv2.resize(a, None, fx=s, fy=s, interpolation=cv2.INTER_AREA); h, w = a.shape[:2]; a = a[(h - H) // 2:(h - H) // 2 + H, (w - W) // 2:(w - W) // 2 + W]; b = np.asarray(load(name)[0])[..., ::-1]
    cv2.imwrite(out, cv2.warpPerspective(a, match(a, b, name + " empty plate"), (W, H), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE))
JOIN = C.SHOTS["okra"][0]                                                    # the first two companies are one take: same place, same camera; here one clip hands over to the other
def lay_join():
    if os.path.exists(N + "plate/join.npy"): return
    np.save(N + "plate/join.npy", match(cv2.imread(N + "plate/okra_c.png"), cv2.imread(N + "plate/reel_c.png"), "second company over first"))
@functools.lru_cache(1)
def join(): return np.load(N + "plate/join.npy")
@functools.lru_cache(4)
def empty(n): return lin(cv2.imread(f"{N}plate/{n}_c.png")[..., ::-1])

# ---------------------------------------------------------------- windows
Q = lambda *p: f32(p).reshape(4, 2)
GROUPS = {   # what opens on which beat of clock.POPS, near ones first; corners TL TR BR BL in the clip
    "reel": [[Q(960, 318, 1081, 369, 1081, 1123, 949, 1153)], [Q(-1, 606, 97, 596, 101, 1024, -1, 1013)], [Q(747, 521, 903, 563, 900, 1036, 744, 1054)], [Q(97, 671, 159, 666, 161, 990, 100, 985)], [Q(648, 621, 748, 640, 746, 1002, 648, 1009)],
             [Q(159, 710, 200, 708, 200, 976, 161, 976), Q(593, 675, 650, 683, 650, 987, 593, 986)], [Q(282, 627, 504, 636, 504, 1031, 283, 1035)], [Q(200, 731, 228, 730, 228, 966, 200, 966), Q(556, 713, 594, 718, 594, 969, 556, 969)],
             [Q(228, 752, 248, 751, 248, 948, 228, 948), Q(531, 738, 557, 741, 557, 956, 531, 956), Q(248, 768, 283, 768, 283, 946, 248, 946), Q(503, 758, 531, 758, 531, 946, 503, 946)]],
    "okra": [None, [Q(12, 588, 249, 618, 251, 1179, 8, 1181)], [Q(750, 612, 1051, 582, 1058, 1177, 751, 1177)], [Q(260, 507, 728, 510, 733, 1233, 260, 1229)]]}
ROUND = {"reel": 6, "okra": 13}; SOURCE = {"reel": (252, 1690), "okra": (249, 1690), "cash": (662, 1210), "end": (610, 1650)}         # where a window comes from: the middle of the laptop's screen (the phone's, for the money)
def frame_of(s, k): return C.hit(C.POPS[s][k])

def poly(q, r=0, grow=.6, ss=2):                              # soft-edged mask of a four-cornered window with round corners, and its box
    x0, y0 = np.floor(q.min(0)).astype(int) - 4; x1, y1 = np.ceil(q.max(0)).astype(int) + 4; c = q.mean(0); d = q - c; q = c + d * (1 + grow / np.maximum(np.abs(d), 1)); m = np.zeros(((y1 - y0) * ss, (x1 - x0) * ss), np.uint8)
    cv2.fillPoly(m, [np.round(((q - (x0, y0)) * ss - .5) * 16).astype(np.int32)], 255, cv2.LINE_AA, 4)
    if r: k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r * ss + 1,) * 2); m = cv2.morphologyEx(np.pad(m, 2 * r * ss), cv2.MORPH_OPEN, k)[2 * r * ss:-2 * r * ss, 2 * r * ss:-2 * r * ss]
    return cv2.resize(m, (x1 - x0, y1 - y0), interpolation=cv2.INTER_AREA).astype(f32) / 255, (x0, y0, x1, y1)
def cut(img, q, r):                                           # a window's pixels out of a picture: premultiplied RGBA and its corners in the cutting
    m, (x0, y0, x1, y1) = poly(q, r); a = np.zeros((y1 - y0, x1 - x0, 4), f32); X0, Y0, X1, Y1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H); a[Y0 - y0:Y1 - y0, X0 - x0:X1 - x0, :3] = img[Y0:Y1, X0:X1]; a[Y0 - y0:Y1 - y0, X0 - x0:X1 - x0, 3] = 1; return a * m[..., None], q - f32([x0, y0])

LEAD = 5.4                                                    # frames a window is on its way before its beat
def spring(t): return 1 - math.exp(-.30 * t) * math.cos(.291 * t) if t > 0 else 0.     # reaches 1 exactly on the beat (t = 5.4), shoots 5 % over, settles
def where(q, src, tau, turn=0., bow=130., small=.04):         # corners of a window tau frames after its beat
    u = spring(tau + LEAD); c = q.mean(0); s = f32(src); e = min(u, 1.); mid = (c + s) / 2 + f32([0, -bow]); p = (1 - e) ** 2 * s + 2 * e * (1 - e) * mid + e * e * c; k = small + (1 - small) * u ** 1.25 if u > 0 else 0; a = turn * (1 - e); r = f32([[math.cos(a), -math.sin(a)], [math.sin(a), math.cos(a)]]); return p + (q - c) @ r.T * k
def stamp(img, tex, tq, quads, gain=1., frost=False):
    """Lays a picture with four corners tq over the frame, averaged over the places in quads (motion blur)."""
    allq = np.concatenate(quads); x0, y0 = np.maximum(np.floor(allq.min(0)).astype(int) - 3, 0); x1, y1 = np.minimum(np.ceil(allq.max(0)).astype(int) + 3, (W, H))
    if x1 - x0 < 2 or y1 - y0 < 2: return img
    size = lambda q: max(1e-3, (np.linalg.norm(q[1] - q[0]) + np.linalg.norm(q[2] - q[3])) / 2); ratio = size(tq) / max(size(q) for q in quads); tq = tq.copy()
    while ratio > 1.7: h, w = tex.shape[:2]; tex = cv2.resize(tex, (max(w // 2, 2), max(h // 2, 2)), interpolation=cv2.INTER_AREA); tq *= f32([tex.shape[1] / w, tex.shape[0] / h]); ratio /= 2
    acc = np.zeros((y1 - y0, x1 - x0, 4), f32)
    for q in quads: acc += cv2.warpPerspective(tex, cv2.getPerspectiveTransform(tq, q - f32([x0, y0])), (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR if len(quads) > 1 else cv2.INTER_CUBIC)
    acc = np.clip(acc / len(quads), 0, None); a = np.minimum(acc[..., 3:], 1); bg = img[y0:y1, x0:x1]
    if frost: solid = np.minimum(a * 1.08, 1); back = blur(bg, 14) * .55; img[y0:y1, x0:x1] = bg * (1 - solid) + back * np.maximum(solid - a, 0) + acc[..., :3] * gain       # frosted glass
    else: img[y0:y1, x0:x1] = bg * (1 - a) + acc[..., :3] * gain
    return img
def path(q, src, tau, **k):                                   # the places during the time the shutter is open
    a, b = (where(q, src, tau + d, **k) for d in (-.34, .34)); d = np.linalg.norm(a - b, axis=1).max(); n = int(np.clip(d / .8, 16, 150)); return [where(q, src, tau, **k)] if d < 2.6 else [where(q, src, tau + d, **k) for d in np.linspace(-.34, .34, n)]
def heat(tau): return 1 + (.9 if tau < 0 else .75 * math.exp(-tau / 3.2))           # a window that has just opened is brighter

@functools.lru_cache(4)
def reach(s):                                                 # how much of the light in every place belongs to each group of windows, and the ground no window touches
    w = []
    for g in GROUPS[s]:
        if g is None: continue
        m = np.full((H // 4, W // 4), 255, np.uint8)
        for q in g: cv2.fillPoly(m, [np.round(q / 4).astype(np.int32)], 0)
        size = math.sqrt(sum(cv2.contourArea(q) for q in g)); w.append(np.exp(-.5 * (cv2.distanceTransform(m, cv2.DIST_L2, 5) * 4 / (.38 * size + 26)) ** 2) + 1e-4 * size / 100)
    t = sum(w); return [cv2.resize((x / t).astype(f32), (W, H), interpolation=cv2.INTER_LINEAR) for x in w]
@functools.lru_cache(4)
def desk(s): return smooth(1400, 1500, GY[:, :1])      # hands and desk are always the running clip
def gloom(s, now): small = lambda a: blur(cv2.resize(a[1360:], (W // 4, 140), interpolation=cv2.INTER_AREA), 11); return cv2.resize(np.clip(small(empty(s)) / (small(now) + 1e-4), .35, 1.5), (W, 560))
def opening(s, f, now, src, own=None):
    """The scene s at film frame f with the windows that are open by then."""
    ks = [k for k, g in enumerate(GROUPS[s]) if g is not None]; tau = {k: f - frame_of(s, k) for k in ks}
    if min(tau.values()) > 26: return now.copy()
    lit = sum(r * float(smooth(-2.5, 3., tau[k])) for k, r in zip(ks, reach(s))); C_ = empty(s)
    now = now.copy(); now[1360:] *= lerp(gloom(s, now), 1, lit[1360:, :, None])          # what is on the desk moves as filmed, but the windows only light it once they are open
    lit = lit * (1 - desk(s)) + desk(s)
    shut, there = np.zeros((H, W), np.uint8), np.zeros((H, W), np.uint8)
    for k in ks:
        for q in GROUPS[s][k]: d = q - q.mean(0); cv2.fillPoly(*((shut, [np.round((q + np.sign(d) * 24) * 16).astype(np.int32)]) if tau[k] < 0 else (there, [np.round((q - np.sign(d) * 3) * 16).astype(np.int32)])), 255, cv2.LINE_AA, 4)
    shut = 1 - blur(shut.astype(f32) / 255, 13) * (1 - blur(there.astype(f32) / 255, .8))
    out = lerp(C_, now, (lit * shut)[..., None])
    for k in ks:
        if -LEAD < tau[k] < 26 and not (s == "okra" and k == 3):
            for j, q in enumerate(GROUPS[s][k]):
                tex, tq = cut(now, q, ROUND[s]); out = stamp(out, tex, tq, path(q, f32(src), tau[k], turn=.35 if q.mean(0)[0] > src[0] else -.35), heat(tau[k]))
    return out
def launch(img, src, taus, size=95):                          # the screen flares when a window leaves it
    k = sum(math.exp(-((t + LEAD - 1.2) / 1.5) ** 2) for t in taus)
    return img if k < .02 else img + (np.exp(-((GX - src[0]) ** 2 + ((GY - src[1]) * 1.15) ** 2) / size ** 2) * min(k, 1.4) * .16)[..., None] * AIR

# ---------------------------------------------------------------- live screens
@functools.lru_cache(64)
def picture(p): a = cv2.imread(p, cv2.IMREAD_UNCHANGED); assert a is not None, p; rgb = lin(a[..., 2::-1]); al = a[..., 3:].astype(f32) / 255 if a.shape[2] == 4 else np.ones(a.shape[:2] + (1,), f32); return np.concatenate([rgb * al, al], -1)
def ui(name, k): n = len(_listing(f"{N}ui/{name}")); return picture(f"{N}ui/{name}/{min(max(int(k), 0), n - 1):04d}.png")
@functools.lru_cache(64)
def _listing(d): return [x for x in os.listdir(d) if x[0].isdigit()]
def app(f): return picture(f"{N}app/{max(f, C.SHOTS['cash'][0]) if f >= C.SHOTS['cash'][0] - 2 else f:04d}.png")
@functools.lru_cache(1)
def quads(): return {k: f32(v) for k, v in json.load(open(N + "plate/quads.json")).items()}
def quad(n, x): q = quads()[n]; i = min(int(x), len(q) - 1); return lerp(q[i], q[min(i + 1, len(q) - 1)], x - int(x)).astype(f32)          # a screen's corners at clip frame x, also between two pictures
def corners(a): h, w = a.shape[:2]; return f32([[0, 0], [w, 0], [w, h], [0, h]])
def on_screen(img, now, tex, q, gain=.62, hold=None, keep=.35):
    """Lays an app on a lit, empty laptop screen of the clip. What stands in front of the screen stays in front; reflections stay."""
    h = q.max(0) - q.min(0); tex = cv2.resize(tex, (max(8, int(h[0] * 1.35)), max(8, int(h[1] * 1.35))), interpolation=cv2.INTER_AREA) if tex.shape[1] > h[0] * 1.6 else tex
    m, (x0, y0, x1, y1) = poly(q, 0, .3); x0, y0, X1, Y1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H); m = m[:Y1 - y0, :X1 - x0]; box = now[y0:Y1, x0:X1]; mid = np.median(box[(m > .9) if hold is None else (m > .9) & (hold[y0:Y1, x0:X1] < .1)], 0); blue = box[..., 2] / max(1e-4, mid[2]); blue = blur(blue, .7); k = m * (smooth(.14, .30, blue) if hold is None else smooth(.36, .58, cv2.morphologyEx(blue, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (15, 15)))) * (1 - cv2.erode(hold[y0:Y1, x0:X1], np.ones((11, 11)))))          # hold: phone and thumb, which move in front of the screen; the glints on the fingertips are no holes
    u = cv2.warpPerspective(tex[..., :3], cv2.getPerspectiveTransform(corners(tex), q - f32([x0, y0])), (X1 - x0, Y1 - y0), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE); shine = np.clip(box - mid * 1.25, 0, None) * keep
    img[y0:Y1, x0:X1] = lerp(img[y0:Y1, x0:X1], u * gain + shine + f32([.0012, .0016, .0026]), k[..., None]); return img
CRT = Q(670, 1491, 945, 1568, 940, 1803, 665, 1698)
def monitor(img, now, f):                                     # amber letters on the old tube: they are light, the reflections of the room stay
    u = ui("crt", f - C.SHOTS["reel"][0])[..., :3]; m, (x0, y0, x1, y1) = poly(CRT, 5, -3.); w = cv2.warpPerspective(cv2.resize(u, (420, 345), interpolation=cv2.INTER_AREA), cv2.getPerspectiveTransform(f32([[0, 0], [420, 0], [420, 345], [0, 345]]), CRT - f32([x0, y0])), (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR); w = blur(w, .6)
    flick = .92 + .08 * math.sin(f * 2.1); g = (w * .95 + blur(w, 7) * .45 + blur(w, 26) * .22 + f32([.007, .0032, .0006])) * m[..., None] * flick; img[y0:y1, x0:x1] += g; spill = np.zeros((H, W, 3), f32); spill[y0:y1, x0:x1] = w; s = cv2.resize(blur(cv2.resize(spill, (W // 8, H // 8), interpolation=cv2.INTER_AREA), 9), (W, H)); img *= 1 + s * 7.; return img
SLIT = f32([[764, 1396.5], [958, 1440.5]]); TILL = (400, 640, 1080, 1460)          # the slot in the top of the old monitor; the part of the picture that stream.py filled
def paid(): return [C.hit(b) for b, *_ in C.BANK if b >= C.CUTS["reel"]]          # frames on which money comes in while the first two companies work
def till(img, f):
    """Every payment pushes a banknote out of the old monitor. It tips back and breaks into gold dust that flies to the black sun."""
    p = f"{N}till/{f:04d}.npy"; x0, y0, x1, y1 = TILL; y1 += 80; box = (slice(y0, y1), slice(x0, x1)); X, Y = GX[box], GY[box]; hot = min(1.15, sum(math.exp(-((f - k + 1.5) / (2.0 if f < k - 1.5 else 6.5)) ** 2) for k in paid())); d = SLIT[1] - SLIT[0]; L_ = float(np.hypot(*d)); u = ((X - SLIT[0, 0]) * d[0] + (Y - SLIT[0, 1]) * d[1]) / L_; v = (-(X - SLIT[0, 0]) * d[1] + (Y - SLIT[0, 1]) * d[0]) / L_
    ends = smooth(-1, 2, u) * (1 - smooth(L_ - 2, L_ + 1, u)); c = img[box]; plastic = smooth(-9, -5, v) * (1 - smooth(60, 130, v)); a = np.pad(np.load(p).astype(f32), ((0, 80), (0, 0), (0, 0))) if os.path.exists(p) else np.zeros((*X.shape, 4), f32)
    c = c * (1 + hot * plastic * 1.7 * np.exp(-(np.maximum(np.abs(u - L_ / 2) - L_ * .40, 0) / 46) ** 2 - (np.maximum(v, 0) / 40) ** 2))[..., None] ** f32([1.25, .80, .30]); c = c * (1 - .45 * smooth(-11, -3, v) * (1 - smooth(-3, -2.4, v)) * ends)[..., None]          # its light on the plastic round the slot; the far lip falls away into the dark
    core = ends * smooth(-3.2, -2.4, v) * (1 - smooth(2.6, 3.4, v)); inner = np.exp(-((v + 1.8) / 1.7) ** 2) * hot; c = c * (1 - .96 * core[..., None]) + (core * inner)[..., None] * f32([1.25, .60, .15]) * .9; lip = ends * np.exp(-((v - 4.1) / .75) ** 2); c = c + lip[..., None] * (f32([.050, .058, .070]) + hot * f32([.40, .20, .055]))          # an opening six pixels wide: black, lit only from inside, and light only on the lip that is nearer to us
    c = pour(c, a, (1 - smooth(1.2, 2.2, v)) if a.any() else 1., 26); img = img.copy(); img[box] = c; return img
def pour(c, a, keep=1., spread=60, gain=1.3):                 # money from stream.py over a picture: less yellow than the lamps made it, a little of the sky's light round its edges, and its own light in the haze
    rgb, al = a[..., :3] * gain, np.clip(a[..., 3:], 0, 1); rgb = lerp(rgb, (rgb @ LUM)[..., None] * f32([1.18, .96, .66]), .24); k = np.broadcast_to(np.asarray(keep, f32), al.shape[:2])[..., None]; rgb, al = rgb * k, al * k
    wrap = wide(c, 14, 4) * al * (1 - wide(al, 3.2)[..., 0:1] if al.shape[2] > 1 else 1 - blur(al[..., 0], 3.2)[..., None]) * .55; return c * (1 - al) + rgb + wrap + wide(rgb, spread, 8 if spread > 40 else 4) * .24
THUMB = f32([(296, 1158), (320, 1172), (333, 1194), (347, 1191), (376, 1203), (407, 1214), (421, 1229), (420, 1237), (406, 1243), (396, 1256), (378, 1264), (340, 1267), (324, 1268), (300, 1290)])
def bank(img, now, tex, q, k=1., q0=None):                    # the phone in his hand: black glass, so the app is simply its light; the steel thumb lies over it
    M = cv2.getPerspectiveTransform(corners(tex), f32(q)); a = cv2.resize(tex, (429, 898), interpolation=cv2.INTER_AREA); mask = np.zeros((898, 429), np.uint8); cv2.rectangle(mask, (13 + 44, 13), (429 - 14 - 44, 884), 255, -1); cv2.rectangle(mask, (13, 13 + 44), (429 - 14, 884 - 44), 255, -1)
    for x in (57, 371): [cv2.circle(mask, (x, y), 44, 255, -1, cv2.LINE_AA) for y in (57, 840)]
    a = np.dstack([a[..., :3], mask.astype(f32) / 255]); x0, y0 = np.floor(f32(q).min(0)).astype(int) - 3; x1, y1 = np.ceil(f32(q).max(0)).astype(int) + 3; w = cv2.warpPerspective(a, cv2.getPerspectiveTransform(f32([[0, 0], [429, 0], [429, 898], [0, 898]]), f32(q) - f32([x0, y0])), (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR)
    T = cv2.getPerspectiveTransform(quads()["phone"][0] if q0 is None else q0, f32(q)); th = cv2.perspectiveTransform(THUMB[None], T)[0] - f32([x0, y0]); t = np.zeros((y1 - y0, x1 - x0), np.uint8); cv2.fillPoly(t, [np.round(th * 16).astype(np.int32)], 255, cv2.LINE_AA, 4); al = w[..., 3] * (1 - blur(t.astype(f32) / 255, 1.1)) * k; steel = smooth(.02, .06, now[y0:y1, x0:x1] @ LUM); al = al * (1 - steel * (GY[y0:y1, x0:x1] > q[0][1] + 100) * (GX[y0:y1, x0:x1] < q[0][0] + 110))
    img[y0:y1, x0:x1] = lerp(img[y0:y1, x0:x1], w[..., :3] * .8 + f32([.002, .003, .005]), al[..., None]); spill = np.zeros((H // 8, W // 8, 3), f32); c = ((q[0] + q[2]) / 16).astype(int); spill[c[1] - 18:c[1] + 18, c[0] - 9:c[0] + 9] = f32([.5, .42, .30]) * .06 * k; img *= 1 + cv2.resize(blur(spill, 9), (W, H)) * 14; return img

# ---------------------------------------------------------------- lettering
@functools.lru_cache(32)
def name(*a, **k): return L.Name(*a, **dict(k))
def grass(img, y0, y1): l = img @ LUM; hp = np.clip((l - blur(l, 9)) * 26, 0, 1); return 1 - .92 * smooth(.12, .5, blur(hp, .8)) * smooth(y0, y1, GY[:, :1])     # blades that stand in front of the letters' feet
def write(img, core, glow, small=None, hide=None, tint=BONE, air=AIR, k=1.):
    if hide is not None: core = core * hide
    img *= 1 + (1.7 * k * glow)[..., None] * air; img += (core * k)[..., None] * tint + (glow * .30 * k)[..., None] * air
    if small is not None: img += small[..., None] * f32([1, .95, .86]) * .80
    return img
def title(img, f, text, size, at, on, off, small, small_at, small_size=47, hide=None, seed=3, late=15, still=None, **k):
    """A company's name, struck on beat `on`, gone after beat `off`, and its plain line."""
    t, o = f - C.frame(on), C.frame(off) - C.frame(on); n = name(text, size, at, seed=seed, **k)
    if t < 0 or t > o + 14: return img
    c, g = n.light(t, o, f); s = L.plain(small, small_size, small_at, t - late, o - late, align=k.get("align", "left"))
    if still is not None: c, g, s = (cv2.warpPerspective(z, still, (W, H)) for z in (c, g, s))          # the lettering does not take part in the camera's move
    return write(img, c, g, s, hide)
def money(img, f, dollars, size, at, hot, k=1., seed=11):     # the balance as lettering: always filled, golden while it runs
    n = name("$" + f"{dollars:,}", size, at, seed=seed, draw=1, stagger=0, wire=1.6, foot=.30); c, g = n.light(40, None, f); return write(img, c, g, tint=lerp(BONE, GOLD * 1.25, .55 + .45 * hot), air=lerp(AIR, f32([1, .78, .45]), .6), k=k * (1 + .5 * hot))
def dollars_at(b, table, dur=.55):                            # like the phone in windows.html: it runs up to the beat and stands on it
    i = max(0, max((j for j, r in enumerate(table) if b >= r[0] - dur), default=0)); v, w = table[i][1], table[i - 1][1] if i else table[i][1]; p = min(1., (b - table[i][0] + dur) / dur); return int(round(w + (v - w) * (1 - (1 - p) ** 2.2))), (p if p < 1 else math.exp(-(b - table[i][0]) / .5)) if i else 0.

# ---------------------------------------------------------------- the shots
def vigil(f, i):
    img = clip("vigil", moment("vigil", i)); y = 1.6 * i / 61
    for text, on, base, sd in (("One person.", .35, 352, 2), ("Three companies.", 1.7, 494, 4), ("No employees.", 3.05, 636, 6)):
        t = f - C.frame(on)
        if t > 0: c, g = name(text, 136, (540, base), align="center", seed=sd, wire=1.6, stagger=.62, draw=9, foot=.30).light(t, None, f); img = write(img, c, g)
    return img
AGENTS = [Q(88, 424, 522, 458, 522, 690, 88, 702), Q(558, 458, 992, 424, 992, 702, 558, 690), Q(88, 730, 522, 722, 522, 954, 88, 1008), Q(558, 722, 992, 730, 992, 1008, 558, 954)]
def boot(f, i):
    x = moment("boot", i); now = clip("boot", x, True); now = lerp(now[:, ::-1], now, smooth(1425, 1465, GY)[..., None]); q = f32([W, 0]) + quad("boot", x)[[1, 0, 3, 2]] * f32([-1, 1])          # above the keys the picture is mirrored: the old monitor stands on his right, as in the other shots
    img = on_screen(now.copy(), now, app(f), q, .74, keep=.8); up = -.95 * i; src = q.mean(0); n = name("Brahma", 330, (540, 872), align="center", seed=5, wire=2.0, stagger=2.0, draw=14); t, o = f - C.frame(6.35), C.frame(10.65) - C.frame(6.35)
    M = f32([[1, 0, 0], [0, 1, up]]); free = 1 - smooth(q[0][1] - 26, q[0][1] - 14, GY[:, :1]) * (GX > q[0][0] - 18) * (GX < q[1][0] + 18)
    if 0 <= t <= o + 14: c, g = (cv2.warpAffine(z, M, (W, H)) for z in n.light(t, o, f)); img = write(img, c, g, None, free)
    for k, b in enumerate(C.POPS["boot"]):
        tau = f - C.hit(b)
        if tau > -LEAD: a = ui(f"agent{k + 1}", tau); d = f32([0, 2.2 * math.sin(f * .09 + k * 1.9) - .32 * max(0, i - 46)]); img = stamp(img, a, corners(a), path(AGENTS[k] + d, src, tau, bow=60, turn=.2 * (-1) ** k), .82 * heat(tau), True)
    s = cv2.warpAffine(L.plain("Runs whole companies with AI agents", 56, (540, 962), f - 66, 46, align="center"), M, (W, H)) * free; zone = wide(np.minimum(s * 3, 1), 22)[..., None]; img = lerp(img, np.minimum(img, blur(img, 7) * 1.1), np.clip(zone * 2.4, 0, 1)); img *= 1 - .55 * zone          # behind the line it is dark, and no drop of dew shines between the words
    return write(img, s * 0, s * 0, s)
def genie(img, base, f, end, src, n=12.):
    """The last frames before the next company: everything that came out of the laptop is drawn back into it. The sun stays where it is."""
    u = (f - (end - n)) / n
    if u <= 0: return img
    d = np.abs(enc(img) - enc(base)).max(-1); m = smooth(.035, .12, blur(d, 3.)) * (1 - desk("reel")) * (1 - smooth(585, 625, GX) * smooth(1330, 1372, GY)); m = m * (1 - (1 - smooth(215, 250, np.hypot(GX - 379, GY - 491))) * (GY < 626)); D = desk("reel")[..., None]; lit = 1 - float(smooth(.35, 1., u)); rest = (img - base) * (1 - m)[..., None]; rest = lerp(rest, wide(rest, 26, 4), float(smooth(0., .3, u))); calm = lerp(base + rest * lit, img, D)          # their light stays a little longer than they do, but only as a glow without edges
    z = 1 if u < .5 else 2; w, h = W // z, H // z; tex = np.dstack([img * m[..., None], m]); tex = tex if z == 1 else cv2.resize(tex, (w, h), interpolation=cv2.INTER_AREA); gx, gy = GX[:h, :w] * z + (z - 1) / 2 - src[0], GY[:h, :w] * z + (z - 1) / 2 - src[1]; R = np.hypot(gx, gy); r = np.linspace(0, 1900, 800); steps = 40 if z == 1 else 150; acc = np.zeros((h, w, 4), f32)
    for v in np.linspace(max(0., u - .5 / n), u + .5 / n, steps):
        s = np.clip(v * 1.75 - .75 * r / 1900, 0, 1) ** 2.6; r2 = np.maximum.accumulate(r * (1 - s) + r * 1e-3); k = np.interp(R, r2, r).astype(f32) / np.maximum(R, 1e-3); t = cv2.remap(tex, (gx * k + src[0] - (z - 1) / 2) / z, (gy * k + src[1] - (z - 1) / 2) / z, cv2.INTER_LINEAR, borderValue=0); t[R > r2[-1]] = 0; acc += t / steps
    if z == 2: acc = cv2.resize(acc, (W, H), interpolation=cv2.INTER_LINEAR)
    out = calm * (1 - acc[..., 3:]) + acc[..., :3] * (1 + .8 * u); glow = np.exp(-(np.hypot(GX - src[0], GY - src[1]) / (90 + 240 * (1 - u))) ** 2) * (u ** 3) * .5; return np.maximum(out, 0) + glow[..., None] * AIR
ORDERS = Q(596, 252, 1006, 278, 1006, 536, 596, 520)
def calmed(now, f):                                           # what the film got wrong: the whale grins until it moves, and the wet ground glitters before any water has fallen
    k = 1 - float(smooth(209, 218, f))
    if k > 0: x, y = GX[730:890, 290:510], GY[730:890, 290:510]; g = sum(np.exp(-((x - cx) / 21) ** 2 - ((y - 803) / 21) ** 2) for cx in (350, 449)); now = now.copy(); now[730:890, 290:510] = cv2.remap(now, x, y - 14 * k * g, cv2.INTER_CUBIC)
    k = 1 - float(smooth(225, 233, f))
    if f > 214 and k > 0: now = lerp(now, clip("reel", moment("reel", 214 - C.SHOTS["reel"][0])), (k * smooth(118, 140, GX) * (1 - smooth(272, 280, GX)) * smooth(1020, 1036, GY) * (1 - smooth(1076, 1094, GY)))[..., None])
    return now
def pane(g, x, y):                                            # the picture in a standing window at the places x, y of the frame; g: the corners of its glass. What would lie outside is mirrored back in
    (ax, ay), (bx, by), (cx, cy), (dx, dy) = g; t = ay + (x - ax) * (by - ay) / (bx - ax) + 2; y = t + np.abs(y - t); l, r = ax + (y - ay) * (dx - ax) / (dy - ay) + 2, bx + (y - by) * (cx - bx) / (cy - by) - 2; x = l + np.abs(x - l); x = r - np.abs(r - x); return x, y
def flowing(o, b, g, x, y, v, t, P=16.):                       # a still picture that streams along v (pixels a frame) for ever: two copies on their way, each fading out before it jumps back
    n = 0
    for q in (0., .5): u = (t / P + q) % 1; mx, my = pane(g, x - v[..., 0] * P * (u - .5), y - v[..., 1] * P * (u - .5)); n = n + cv2.remap(o, (mx - b[0]).astype(f32), (my - b[1]).astype(f32), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT_101) * (1 - abs(2 * u - 1))
    return n
def shaped(p, box, r): m = np.zeros((box[3] - box[1], box[2] - box[0]), np.uint8); cv2.fillPoly(m, [np.round((f32(p).reshape(-1, 2) - box[:2]) * 16).astype(np.int32)], 255, cv2.LINE_AA, 4); return blur(m.astype(f32) / 255, r)
@functools.lru_cache(1)
def moves():                                                  # where in the five largest films something moves: the part of the picture, the glass it may not leave, and the shape of what moves
    B = dict(volcano=(746, 560, 906, 1000), fire=(98, 684, 164, 850), jelly=(0, 614, 98, 992), octopus=(650, 660, 748, 990), stag=(956, 360, 1080, 1100)); G = dict(volcano=(753, 560, 900, 590, 898, 950, 751, 965), fire=(102, 690, 157, 688, 158, 850, 104, 850), jelly=(-9, 629, 93, 620, 95, 986, -9, 978), octopus=(654, 668, 743, 682, 742, 968, 654, 976), stag=(966, 366, 1090, 420, 1090, 1090, 962, 1080))
    S = dict(volcano=(758, 556, 902, 580, 900, 700, 850, 812, 800, 812, 786, 700, 760, 640), fire=(98, 680, 160, 684, 160, 826, 100, 832), jelly=(-40, 600, 84, 600, 86, 990, -40, 990), octopus=(662, 640, 734, 640, 734, 990, 662, 990), stag=(950, 360, 1090, 360, 1090, 960, 950, 960)); return {k: (B[k], f32(G[k]).reshape(4, 2), shaped(G[k], B[k], 1.2)[..., None], shaped(S[k], B[k], 9 if k == "volcano" else 6)) for k in B}
def alive(now, f):
    """The films in the standing windows run: blossoms pour out of the volcano, fire climbs, jellyfish beat, eight arms curl, light runs through the glass stag."""
    now = now.copy(); t = f - 186.
    for k, (b, g, glass, m) in moves().items():
        o = now[b[1]:b[3], b[0]:b[2]]; x, y = GX[b[1]:b[3], b[0]:b[2]], GY[b[1]:b[3], b[0]:b[2]]; warp = lambda dx, dy: (lambda q: cv2.remap(o, (q[0] - b[0]).astype(f32), (q[1] - b[1]).astype(f32), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT_101))(pane(g, x + dx * m, y + dy * m))
        if k == "volcano": n = flowing(o, b, g, x, y, np.stack([(x - 824) / 62 * 1.9 * m + .7 * np.sin(y / 21 + t * .3) * m, -3.6 * m - .5 * smooth(850, 800, y)], -1).astype(f32), t)
        elif k == "fire": n = flowing(o, b, g, x, y, np.stack([1.3 * np.sin(y / 15 + t * .5) * m, -5.2 * m], -1).astype(f32), t, 9.) * (1 + .16 * math.sin(t * 1.7) * m + .10 * math.sin(t * 2.9 + 1) * m)[..., None]
        elif k == "jelly": beat_ = np.sin(t * .27 - (y - 640) / 95); n = warp(2.5 * np.sin(y / 27 - t * .30) * smooth(660, 800, y) * 2.2 + (x - 62) * .09 * beat_, 7 * np.sin(t * .27 - x / 60) + 4.5 * beat_)
        elif k == "octopus": n = warp(4.6 * np.sin(y / 34 + t * .24) + 2.6 * np.sin(y / 15 - t * .33 + x / 31), 4.4 * np.sin(x / 25 + t * .21 + y / 58) + 2. * np.sin(x / 12 - t * .3))
        else: l = o @ LUM; run = np.exp(-((y + .5 * (x - 960) - 1080 + (t * 15) % 900) / 46) ** 2) + .6 * np.exp(-((y - .4 * (x - 960) - 420 - (t * 11 + 300) % 760) / 30) ** 2); n = warp(4.2 * np.sin(t * .13) * smooth(860, 640, y), 2.6 * np.sin(t * .13 + .8) * smooth(860, 640, y)); n = n * (1 + 2.3 * run * smooth(.03, .16, l))[..., None]
        now[b[1]:b[3], b[0]:b[2]] = o * (1 - glass) + np.maximum(n, 0) * glass
    return now
def push(f): k = 1 + .17 * float(smooth(204, 256, f)) * (1 - float(smooth(258, 267.5, f))); return np.array([[k, 0, 540 * (1 - k)], [0, k, 1300 * (1 - k)], [0, 0, 1]])          # the camera goes in while the whale comes out, and springs back with the windows
def reel(f, i):
    now = alive(calmed(clip("reel", moment("reel", i)), f), f); src = SOURCE["reel"]; k = float(smooth(JOIN - 9, JOIN - 1, f))
    if k > 0: o = clip("okra", 18 + f - JOIN).copy(); o[1360:] *= gloom("okra", o); now = lerp(now, cv2.warpPerspective(o, join(), (W, H), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE), (desk("reel") * k)[..., None])                 # hands and desk already belong to the next clip
    img = opening("reel", f, now, src); img = on_screen(img, now, app(f), quads()["reel"][0], .66); img = monitor(img, now, f); img = genie(img, empty("reel"), f, C.SHOTS["okra"][0], src); img = till(launch(img, src, [f - frame_of("reel", k) for k in range(9)]), f)
    S = shake("reel", f, i, 1); return title(img, f, "Nightreel", 196, (76, 1284), 17.8, 24.7, "Makes films all night long", (82, 1362), 57, late=9, hide=grass(now, 1190, 1300), still=np.linalg.inv(S) @ np.linalg.inv(push(f)) @ S)
DESIGN = Q(260, 507, 728, 510, 733, 1233, 260, 1229); ART = f32([[50, 210], [610, 210], [610, 829.5], [50, 829.5]])       # the window of the hooded man; the drawing inside a window of 660 x 1010
@functools.lru_cache(1)
def art(): a = picture(f"{N}ui/_src/art_knight.png"); al = a[..., 3]; ys, xs = np.nonzero((al > .2).sum(1) > 6)[0], np.nonzero((al > .2).sum(0) > 12)[0]; return a, f32([[xs[0], ys[0]], [xs[-1], ys[-1]]])
def printed(x):                                               # where the print on his chest lies at clip frame x, as corners of the whole drawing
    d = x - 43; p0, p1 = f32([475 + 2.7 * d, 750 + .6 * d]), f32([601 + 2.7 * d, 975 + .95 * d]); a, box = art(); k = (p1 - p0) / (box[1] - box[0]); o = p0 - box[0] * k; e = o + f32([a.shape[1], a.shape[0]]) * k; return f32([[o[0], o[1]], [e[0], o[1]], [e[0], e[1]], [o[0], e[1]]])
@functools.lru_cache(1)
def his(): m, (x0, y0, x1, y1) = poly(DESIGN, 13); a = np.zeros((H, W), f32); a[y0:y1, x0:x1] = m; return a
def okra(f, i):
    x = moment("okra", i); now = clip("okra", x); src = SOURCE["okra"]
    if 47 <= i <= 62: now = lerp(now, clip("okra", moment("okra", 45)), (smooth(372, 412, GX) * (1 - smooth(508, 548, GX)) * smooth(484, 490, GY) * (1 - smooth(509, 511, GY)))[..., None])          # the tip of his hood was filmed above the bar of the window that he is still behind
    own = C.hit(C.POPS["okra"][3]); img = opening("okra", f, now, src); t0 = f - C.hit(C.POPS["okra"][0]) - 5; tau = f - own      # the first window is on its way when the shot begins
    if t0 > -LEAD and tau < -3: a = ui("design", t0); img = stamp(img, a, corners(a), path(DESIGN, src, t0), .9 * heat(t0), True)
    elif -3 <= tau < 9:                                       # the finished drawing leaves its window, shrinks and lands on the beat as the print on his chest, while the man appears behind it
        q = GROUPS["okra"][3][0]; tex, tq = cut(now, q, ROUND["okra"]); k = float(smooth(-2.5, 3.5, tau)); a = ui("easel", 0)
        if tau < 5: img = stamp(img, a, corners(a), [DESIGN], .9, True); img = stamp(img, tex * k, tq, [q], 1 + .5 * k * (tau < 0))          # the old window stays solid until the new one stands in it
        d, _ = art(); start = cv2.perspectiveTransform(ART[None], cv2.getPerspectiveTransform(corners(a), DESIGN))[0]; e = lambda t: float(np.clip((t + 3) / 4.2, 0, 1)) ** 2.0; al = 1 - float(smooth(1.5, 5.5, tau)); img = stamp(img, d * al, corners(d), [lerp(start, printed(x), e(tau + z)) for z in np.linspace(-.3, .3, 9)], .62 * (1 + 1.1 * math.exp(-abs(tau - 1) / 2.2)))
    img = on_screen(img, now, app(f), quads()["okra"][0], .66); img = monitor(img, now, f); tau = f - C.hit(C.POPS["okra"][4]); img = launch(img, src, [t0, tau] + [f - frame_of("okra", k) for k in (1, 2)]); img = img + (np.exp(-(np.hypot(GX - src[0], GY - src[1]) / 106) ** 2) * .36 * math.exp(-(f - JOIN) / 2.2))[..., None] * AIR; img = till(img, f)
    if tau > -LEAD: a = ui("orders", tau); over = stamp(img.copy(), a, corners(a), path(ORDERS, (640, 660), tau, bow=20, small=.5), .85 * heat(tau), True); img = lerp(over, img, his()[..., None])          # it slides out from behind his window
    return title(img, f, "Okra Club", 160, (84, 1416), 27.1, 35.2, "Designs and sells clothes", (90, 1486), 55, late=10, hide=grass(now, 1350, 1450), seed=9)
def wing(side, y): t, d = y + (780 - y) * .05, 1 if side < 0 else -1; q = Q(14, y - 105, 332, t - 93, 332, t + 93, 14, y + 105); return q if side < 0 else f32([W, 0]) + q[[1, 0, 3, 2]] * f32([-1, 1])          # left or right of him, the outer edge nearer to us
WING = [wing(k, y) for y in (490, 708, 926) for k in (-1, 1)]
@functools.lru_cache(2)
def front(j):                                                 # his helm and the spikes of his crown: the windows hang behind them
    from clean import HELM, SPIKES
    go = lambda q, M: [np.round((f32(q).reshape(-1, 2) @ M[:, :2].T + M[:, 2]) * 16).astype(np.int32)]; m, r = np.zeros((H, W), np.uint8), np.zeros((H, W), np.uint8); cv2.fillPoly(m, go(HELM, np.load(N + "plate/helm.npy")[j]), 255, cv2.LINE_AA, 4)
    for k, (q, M) in enumerate(zip(SPIKES, np.load(N + "plate/spikes.npy")[:, j])): k in (1, 9) or cv2.fillPoly(r, go(q, M), 255, cv2.LINE_AA, 4)          # two of them would cross the answers: there the window hangs in front
    return np.maximum(blur(m.astype(f32) / 255, 1.), blur(r.astype(f32) / 255, .7))
def pool(x, y, sx, sy): z = 8; return cv2.resize(np.exp(-((GX[:H // z, :W // z] * z - x) / sx) ** 2 - ((GY[:H // z, :W // z] * z - y) / sy) ** 2).astype(f32), (W, H), interpolation=cv2.INTER_LINEAR)
@functools.lru_cache(1)
def flock(): return np.load(N + "plate/doves.npy", mmap_mode="r"), json.load(open(N + "plate/doves.json"))
@functools.lru_cache(160)
def feathers(b, k): a = np.asarray(flock()[0][b, k]); al = a[..., 3:].astype(f32) / 255; c = lin(a[..., :3]); feet = smooth(.10, .22, (c[..., 2] - c[..., 1]) / (c.max(-1) + .02))[..., None]; c = lerp(c, (c @ LUM)[..., None] * f32([1.25, .95, .92]), feet); return np.concatenate([c * al * f32([.70, .78, .92]), al], -1)          # their feet came out violet
def fly(img, place, t, b, flip, phase, lean, on, gain, open_=.26, solid=0., keep=None, rate=C.FLAP, under=0.):       # one bird, averaged over the open shutter; place(t) -> middle of its breast, size; under: how much of the laptop's light it gets from below
    lo, hi = flock()[1][b]; (pa, sa), (pb, sb) = place(t - open_), place(t + open_); r = 340 * max(sa, sb); x0, y0 = np.maximum(np.floor(np.minimum(pa, pb) - r), 0).astype(int); x1, y1 = np.minimum(np.ceil(np.maximum(pa, pb) + r), (W, H)).astype(int)
    if x1 - x0 < 4 or y1 - y0 < 4: return img
    z = 1 if sb < 1.3 else 2 if sb < 3 else 4; n = int(np.clip((np.linalg.norm(pb - pa) + 200 * abs(sb - sa) + 34 * sb) / (1.7 * z), 6, 60)); w_, h_ = (x1 - x0) // z, (y1 - y0) // z; acc = np.zeros((h_, w_, 4), f32)
    def wings(v): v = v % (hi - lo); k = int(v); return lerp(feathers(b, lo + k), feathers(b, lo + (k + 1) % (hi - lo)), v - k)          # between two pictures of the wingbeat both show: no steps in the blur
    for d in np.linspace(-open_, open_, n):
        p, s_ = place(t + d); c, sn = math.cos(lean) * s_ / z, math.sin(lean) * s_ / z; m = -1 if flip else 1; A = f32([[c * m, -sn, 0], [sn * m, c, 0]]); A[:, 2] = (p - (x0, y0)) / z - A[:, :2] @ f32([270, 200]); acc += cv2.warpAffine(wings(phase + (t + d) * rate), A, (w_, h_), flags=cv2.INTER_LINEAR)
    acc = blur(acc / n, max(0, (sb - .95) * 2.6) / z); acc = acc if z == 1 else cv2.resize(acc, (x1 - x0, y1 - y0), interpolation=cv2.INTER_LINEAR); acc = acc if solid <= 0 else lerp(acc, acc * (smooth(.04, .42, acc[..., 3:]) / np.maximum(acc[..., 3:], .04)), solid); acc = acc if keep is None else acc * keep[y0:y1, x0:x1, None]
    if under > 0: p, s_ = place(t); g = smooth(p[1] - 70 * s_, p[1] + 165 * s_, GY[y0:y1, x0:x1])[..., None]; acc[..., :3] *= lerp(1, lerp(f32([.50, .56, .68]), f32([1.05, 1.42, 1.80]), g), under); acc[..., :3] += acc[..., 3:] * wide(img[y0:y1, x0:x1], 16, 4) * (1 - wide(acc[..., 3:].repeat(3, -1), 5)) * .5 * under
    a = acc[..., 3:] * on; img[y0:y1, x0:x1] = img[y0:y1, x0:x1] * (1 - a) + acc[..., :3] * on * gain + (wide(acc[..., :3], 18, 4) * .10 * on if min(acc.shape[:2]) > 40 else 0); return img
def born(img, t, p0, p, s, w):                                # a bird comes up from inside the glass: the window flares, the bird darkens it a little, and for some frames it is only seen inside
    img = img * (1 - .55 * float(smooth(1, 5, t) * (1 - smooth(8, 14, t))) * pool(p[0] + 14, p[1] + 26, 250 * s, 150 * s))[..., None] + (pool(*p0, 105, 42) * .34 * math.exp(-max(t, 0) / 2.2))[..., None] * AIR if t < 14 else img; keep = None
    if t < 6: m, (x0, y0, x1, y1) = poly(WING[w], 12, -3.); keep = np.zeros((H, W), f32); X, Y = max(x0, 0), max(y0, 0); keep[Y:y1, X:min(x1, W)] = m[Y - y0:, X - x0:min(x1, W) - x0]; keep = lerp(keep, 1., float(smooth(3, 6, t)))
    return img, keep
def dove(img, t, k, way):
    """A small bird on its way out of a window, t frames after its beat: from the free corner of the glass outwards, growing as something grows that flies towards us."""
    _, w, b, flip, p1, p2, big, dur = way; p0 = WING[w].mean(0) + f32([-112 if w % 2 == 0 else 128, 70]); small = .17
    if not 0 <= t < dur * 1.12: return img
    def place(t): u = min(max(t / dur, 0), 1.12); s = small / (1 - u * (1 - small / big)); e = .26 * u + .74 * (s - small) / (big - small); return (1 - e) ** 2 * p0 + 2 * e * (1 - e) * f32(p1) + e * e * f32(p2), s * (.30 + .70 * float(smooth(-1, 6.5, t)))
    img, keep = born(img, t, p0, *place(t), w); return fly(img, place, t, b, flip, k * 17, .16 * math.sin(k * 2.3 + t * .11) + (.10 if p2[0] > p0[0] else -.10), float(smooth(-.5, 1.5, t)), 1.0 + 1.5 * math.exp(-t / 3.), keep=keep, under=.35)
def last(f): k = np.array(C.LAST); g = [PchipInterpolator(k[:, 0], v, extrapolate=True) for v in (k[:, 1], k[:, 2], np.log(k[:, 3]))]; return lambda t: (f32([g[0](t), g[1](t)]), float(np.exp(g[2](t))))
def wipe(img, f, new=None):
    """The large dove. It unfolds from an answer, hangs in front of his breast in the light of the laptop, then sweeps over the lens, and under its wings the next shot appears."""
    if not C.LAST[0][0] <= f <= 457: return img
    place = last(f); p, s = place(f); t = f - C.LAST[0][0]; keep = None; near = 1 - float(smooth(1.3, 2.4, s))
    if new is not None: img = lerp(img, new, smooth(p[1] - 90, p[1] + 90, GY)[..., None])
    if t < 14: img, keep = born(img, t, place(C.LAST[0][0])[0], p, s, 4)
    if near > 0: img = img * (1 - .50 * near * float(smooth(.25, .7, s)) * pool(p[0] + 8, p[1] - 46 * s, 215 * s, 120 * s))[..., None]          # the laptop shines from below, so its shadow climbs his breast
    return fly(img, place, f, 1, 0, 14.8 - 452 * C.WIDE, .05 - .16 * (1 - float(smooth(6, 26, t))), float(smooth(-.5, 2, t)), (1.0 - .35 * float(smooth(1.5, 4, s))) * (1 + 1.2 * math.exp(-t / 3.)), .26 - .12 * float(smooth(1., 3., s)), .85 * float(smooth(.4, .8, s)) + .15 * float(smooth(1.1, 1.4, s)), keep, C.WIDE, near)
def bird(f, i):
    x = moment("bird", i); now = clip("bird", x); taus = [f - C.hit(b) for b in C.POPS["bird"]]; answers = [f - C.frame(w[0]) for w in C.FLIGHTS] + [f - C.frame(C.HERO)]; src = (540, 800); on = [float(smooth(-3, 2, t)) * heat(t) for t in taus]
    now = now * (1 + sum(o * pool(*q.mean(0), 300, 250) for o, q in zip(on, WING)) * .34 + pool(540, 1600, 340, 330) * .42 * sum(math.exp(-t / 3.) for t in answers if t >= 0))[..., None]          # the windows light him, and every answer flashes from the laptop on his breast
    halo = sum(math.exp(-((t + LEAD - 1.6) / 2.4) ** 2) for t in taus); img = now + (pool(540, 770, 270, 250) * (1 - smooth(820, 940, GY)) * .085 * halo)[..., None] * AIR
    for k, (t, q) in enumerate(zip(taus, WING)):
        if t > -LEAD: a = ui(f"chat{k + 1}", t); d = f32([1.2 * math.sin(f * .05 + k * 2.1), 2.4 * math.sin(f * .08 + k * 1.7)]); img = stamp(img, a, corners(a), path(q + d, src, t, bow=30, turn=.12 * (-1) ** k), .80 * heat(t), True)
    img = lerp(img, now, front(int(round(x)))[..., None])
    for k in sorted(range(len(C.FLIGHTS)), key=lambda k: answers[k] / C.FLIGHTS[k][7]): img = dove(img, answers[k], k, C.FLIGHTS[k])          # near ones last
    return title(img, f, "Queuebird", 134, (540, 350), 36.2, 42.9, "Sells support software", (540, 410), 46, seed=8, align="center", wire=1.6)

# ------------------------------------------------------------------ money
@functools.lru_cache(1)
def nomoney(): return lin(cv2.imread(N + "plate/cash_c.png")[..., ::-1])
@functools.lru_cache(2)
def tilt(): return np.load(N + "plate/tilt.npy")            # how far the sky has moved at every clip frame of the last shot
@functools.lru_cache(1)
def corona(): a = load("end"); return lin(np.median(np.stack([np.asarray(a[j])[472:812, 372:712] for j in range(72, 97, 3)]), 0).round().astype(np.uint8))          # the eclipse as most pictures of the clip agree on it: single ones have brown smudges on its edge
@functools.lru_cache(1)
def case():                                                   # the phone in its own units (429 x 898, and 12 around it): distance from its edge, and how squarely the edge faces the light above
    y, x = np.mgrid[-12:910, -12:441].astype(f32) + .5; a, b = np.abs(x - 214.5) - 154.5, np.abs(y - 449) - 389; u, v = np.maximum(a, 0), np.maximum(b, 0); n = np.hypot(u, v); d = n + np.minimum(np.maximum(a, b), 0) - 60; n = np.maximum(n, 1e-3); return d, np.clip((-.38 * u * np.sign(x - 214.5) - .925 * v * np.sign(y - 449)) / n, 0, 1), y
def lay(a, q): return cv2.warpPerspective(a, cv2.getPerspectiveTransform(f32([[12, 12], [441, 12], [441, 910], [12, 910]]), f32(q)), (W, H), flags=cv2.INTER_LINEAR)
def slab(q): return lay(1 - smooth(4.5, 8, case()[0]), q)     # the phone's outline with its rim
def rim(img, q, k, gold):                                     # polished steel round the glass: a dark band with one thin line of light, golden where the money leaves
    d, up, y = case(); a = lay(smooth(-6, -4, d) * (1 - smooth(5, 8, d)) * (1 - smooth(70, 170, y)) * k, q)[..., None]; l = lay(np.exp(-((d - 1.8) / 1.9) ** 2) * (.03 + .40 * up ** 2.2), q)[..., None]; return img * (1 - a) + a * (f32([.010, .011, .013]) + l * lerp(f32([.88, .94, 1.]), f32([1.25, .86, .42]), gold))
def purse(now, f, q=None, d=(0., 0.), k=1., notes=None, hold=None):
    """Filmed land, hand and phone, an empty sky, and between the two the money from stream.py. q: the phone, or hold: (its outline with the hand, its top) once it sinks; d: how far the sky has moved; k: 1 = the empty sky, 0 = the filmed one; notes: how much of this money."""
    notes = k if notes is None else notes
    if max(k, notes) <= 0: return now
    y = GY - d[1]; hand, top = (slab(q), min(q[0][1], q[1][1])) if q is not None else hold or (0., None); stop = 0. if top is None else smooth(top + 24, top + 32, GY); stop = np.where(GX > (q[0][0] + q[1][0]) / 2, smooth(top + 54, top + 62, GY), stop) if q is not None else np.maximum(stop, smooth(1152, 1164, y))
    sky = nomoney() if d == (0., 0.) else cv2.warpAffine(nomoney(), f32([[1, 0, d[0]], [0, 1, d[1]]]), (W, H), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE); m = np.maximum(1 - smooth(966, 990, y), smooth(284, 298, GX) * (1 - smooth(620, 650, GX)) * (1 - stop)) * k; p = f"{N}notes/{f:04d}.npy"; img = lerp(now, sky, (m * (1 - hand))[..., None])
    if os.path.exists(p):
        a = np.load(p).astype(f32); a = a if d == (0., 0.) else cv2.warpAffine(a, f32([[1, 0, d[0]], [0, 1, d[1]]]), (W, 1240), flags=cv2.INTER_LINEAR); edge = 1.; img = img.copy()
        if q is not None and f < 546: edge = 1 - smooth(-3, 7, GY[:1240] - (q[0][1] + (GX[:1240] - q[0][0]) * (q[1][1] - q[0][1]) / (q[1][0] - q[0][0])))          # money leaves the phone only at its upper edge: nothing shows beside it below that line
        img[:1240] = pour(img[:1240], a * notes, edge * (1 if top is None else 1 - hand[:1240]))
    return img
def pays(img, f):                                             # one payment window after another; the older ones move down
    b = C.beats(f)
    for k in range(6):
        tau = f - C.hit(C.POPS["cash"][k])
        if tau <= -LEAD or b > 53: continue
        slot = sum(float(smooth(-3, 4, f - C.hit(C.POPS["cash"][j]))) for j in range(k + 1, 6)); q = Q(84, 1172, 469, 1172, 469, 1262, 84, 1262) + f32([0, 101 * slot]); a = ui(f"pay{k + 1}", tau); fade = (1 - float(smooth(1.6, 2.15, slot))) * (1 - float(smooth(C.frame(51.6), C.frame(52.6), f)))
        if fade > 0: img = stamp(img, a * fade * float(smooth(-LEAD, -LEAD + 2, tau)), corners(a), path(q, SOURCE["cash"], tau, bow=40, turn=.15), .85 * heat(tau), True)
    return img
def balance(img, f):
    b = C.beats(f); v, hot = dollars_at(b, C.BALANCE); big = b >= C.BALANCE[-1][0]; out = 1 - float(smooth(C.frame(52.6), C.frame(53.6), f)); inn = float(smooth(C.frame(44.1), C.frame(44.9), f)); return money(img, f, v, 103, (78, 1138), hot * (1.5 if big else 1), k=out * inn) if out > 0 and inn > 0 else img
def fineprint(img, k): return img + ((L.line("Simulated footage.", 25, (84, 1504)) + L.line("Not real earnings.", 25, (84, 1533))) * .55 * k)[..., None]
def mirrored(a): return cv2.flip(a, 1)                       # the last two shots are shown the other way round, so that the old monitor stands on his right as in all the others; what has letters on it is laid in mirrored
def cash(f, i):
    x = moment("cash", i); now = clip("cash", x); q = quad("phone", x); img = purse(now, f, q); img = on_screen(img, now, mirrored(app(f)), quads()["cash_mac"][0], .5); img = rim(bank(img, now, mirrored(ui("phone", i)), q), q, 1., float(smooth(454, 458, f)) * (.35 + .75 * max(math.exp(-abs(f - C.frame(b) + 1) / 1.8) for b in C.PRINT)))
    return pays(balance(fineprint(mirrored(img), float(smooth(4, 14, i))), f), f)
def dark(img, m, top):                                        # a phone that is switched off is still glass: not black, and one soft sheen of the sky lies across it
    u = (GY - top + .42 * (GX - 410)) / 380; return img + (f32([.0024, .0029, .0038]) * (.75 + 1.5 * np.exp(-((u - .42) / .20) ** 2))[..., None]) * (m * (1 - smooth(.006, .022, blur(img @ LUM, 1.2))))[..., None]
LINK = Q(140, 1407, 940, 1407, 940, 1513, 140, 1513)
def gild(img, f):
    t = f - C.hit(C.LOCK); r = np.hypot(GX - 540, (GY - 640) * .82); gold = blur(smooth(.012, .06, img[..., 0] - img[..., 2]).astype(f32), 1.4) * (1 - smooth(950, 1085, GY)) * smooth(142, 172, np.hypot(GX - 542, GY - 640)); on, lift = float(smooth(-14, 2, t)), float(np.interp(f, [556, 562, 567, 571, 575, 580, 585, 589], [0, .5, 1.4, 2.2, 2.2, 1.6, .7, 0]))          # lift: while the notes get small and spread out, the light they throw must not sink
    if on + lift <= 0: return img
    wave = 1.9 * np.exp(-((r - 95 - 21 * max(t, 0)) / 60) ** 2) * math.exp(-max(t, 0) / 14.) if t > -2 else 0.; flash = 1.1 * math.exp(-t / 2.6) if t >= 0 else 0.; stay = float(smooth(-1, 5, t)); img *= (1 + gold * (.75 * on + lift + 1.15 * stay + wave + flash))[..., None] * lerp(f32([1, 1, 1]), f32([1.06, 1, .90]), .8 * max(on, min(lift, 1)) * gold[..., None]); return img + (wide(img * gold[..., None], 9, 2) * .55 + wide(img * gold[..., None], 34, 8) * .30) * stay * smooth(150, 185, np.hypot(GX - 542, GY - 640))[..., None]          # what the notes throw on one another fills the petals: the finished mark is as bright as the ring was
# phone, thumb and four fingertips as they stand in the finished picture 546; from there they sink without turning
HELD = [(312, 1215), (318, 1195), (334, 1177), (400, 1173), (480, 1172), (500, 1183), (509, 1205), (507, 1400), (506, 1545), (496, 1566), (470, 1574), (400, 1582), (345, 1590), (320, 1582), (307, 1560), (306, 1450)], [(150, 1430), (210, 1350), (290, 1330), (345, 1335), (400, 1365), (414, 1385), (400, 1402), (320, 1420), (306, 1450), (306, 1560), (345, 1600), (250, 1650), (200, 1690)], [((530, 1277), (22, 28)), ((538, 1352), (28, 33)), ((535, 1423), (26, 31)), ((527, 1492), (24, 27))]
SINK = [0, 28, 56, 88, 124, 163, 202, 245, 288, 337, 385]
def held(f):                                                  # the outline of phone and hand, the phone's top, the outline of phone and thumb alone, and that of the phone
    d = SINK[f - 546]; go = lambda p: (f32(p) - (408, 1375)) * (1 + .03 * d / 385) + (408 + .6 * (f - 546), 1375 + d); M = np.linalg.inv(shake("end", f, f - C.SHOTS["end"][0], 100)); go2 = lambda p: go(p) @ M[:2, :2].T + M[:2, 2]; m = np.zeros((H, W), np.uint8); t = np.linspace(0, 2 * np.pi, 40)
    phone = cv2.fillPoly(m.copy(), [np.round(go2(HELD[0]) * 16).astype(np.int32)], 255, cv2.LINE_AA, 4).astype(f32) / 255; [cv2.fillPoly(m, [np.round(go2(q) * 16).astype(np.int32)], 255, cv2.LINE_AA, 4) for q in HELD[:2]]; solid = m.astype(f32) / 255
    [cv2.fillPoly(m, [np.round(go2(np.c_[c[0] + a[0] * np.cos(t), c[1] + a[1] * np.sin(t)]) * 16).astype(np.int32)], 255, cv2.LINE_AA, 4) for c, a in HELD[2]]; return blur(m.astype(f32) / 255, 2.2), float(go2(HELD[0])[:, 1].min()), solid, phone
def end(f, i):
    x = moment("end", i); now = clip("end", x, True); q = quad("end_phone", x) if x <= len(quads()["end_phone"]) - 1 else None; hold = held(f) if 546 <= f <= 556 else None; d = tuple(float(np.interp(x, range(len(tilt())), v)) for v in tilt().T)
    if x > 72: b = now[472:812, 372:712]; now = now.copy(); now[472:812, 372:712] = lerp(b, corona(), (float(smooth(72, 79, x)) * (1 - smooth(150, 166, np.hypot(GX[472:812, 372:712] - 542, GY[472:812, 372:712] - 642))))[..., None])
    img = purse(now, f, q, d, 1 - float(smooth(557, 570, f)), 1 - float(smooth(565, 578, f)), hold and hold[:2]); img = gild(img if img is not now else now.copy(), f)
    img = on_screen(img, now, mirrored(app(C.SHOTS["cash"][1])), quad("end_mac", x), .5, hold and hold[2])
    if q is not None: k = 1 - float(smooth(0, 11, x)); img = rim(bank(dark(img, lay(1 - smooth(-9, -6, case()[0]), q) * (1 - k), min(q[0][1], q[1][1])), now, mirrored(ui("phone", 81)), q, k, quads()["end_phone"][0]), q, k, .5)
    elif hold is not None: img = dark(img, blur(hold[3], 2.) * (1 - float(smooth(551, 557, f))), hold[1])
    img = pays(balance(mirrored(img), f), f)
    img = title(img, f, "Brahma", 214, (540, 1236), 55.4, 99, "Runs whole companies with AI agents", (540, 1300), 47, seed=5, align="center", wire=1.8, foot=.60); img = write(img, 0 * GX, 0 * GX, L.plain("Coming soon to Mac", 62, (540, 1372), f - C.frame(57.9), align="center")); tau = f - C.hit(C.LINK)
    if tau > -LEAD: a = ui("link", tau); img = stamp(img, a, corners(a), path(LINK, SOURCE["end"], tau, bow=60), .95 * heat(tau), True)
    return fineprint(img, 1 - float(smooth(2, 12, i))) if i < 14 else img
SHOW = dict(vigil=vigil, boot=boot, reel=reel, okra=okra, bird=bird, cash=cash, end=end)

# ---------------------------------------------------------------- camera and finish
ZOOM = {"vigil": (1.012, 1.045, 540, 1000), "boot": (1.012, 1.08, 540, 1180), "reel": (1.012, 1.055, 400, 900), "okra": (1.012, 1.055, 500, 860), "bird": (1.0, 1.032, 540, 760), "cash": (1.012, 1.03, 540, 700), "end": (1.03, 1.05, 540, 700)}
TAKE = (C.SHOTS["reel"][0], C.SHOTS["okra"][1])
def shake(s, f, i, n):
    a, b, cx, cy = ZOOM[s]; k = a * (b / a) ** (float(smooth(0, 1, i / max(1, n - 1))) if s not in ("vigil", "reel", "okra") else i / max(1, n - 1)); sway = lambda p, q: 1.5 * math.sin(f * .031 * p + q) + .9 * math.sin(f * .083 * p + 2 * q); dx, dy = sway(1., .4), sway(1.27, 1.9)
    if s in ("reel", "okra"): cx, cy, k = 330, 1000, 1.012 * (1.065 / 1.012) ** ((f - TAKE[0]) / (TAKE[1] - TAKE[0]))
    return np.array([[k, 0, cx * (1 - k) + dx], [0, k, cy * (1 - k) + dy], [0, 0, 1]])
def camera(img, s, f, i, n): M = shake(s, f, i, n); M = push(f) @ M if s == "reel" else M; return cv2.warpPerspective(img, M @ join() if s == "okra" else M, (W, H), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
@functools.lru_cache(8)
def _grain(k): r = np.random.default_rng(900 + k); g = r.normal(size=(H, W)).astype(f32); g = blur(g, .55); g /= g.std(); c = blur(r.normal(size=(H, W, 3)).astype(f32), .8); c /= c.std(); return g[..., None] * .86 + c * .30
VIG = 1 - .34 * smooth(.45, 1.25, np.hypot((GX - 540) / 760, (GY - 880) / 1180))[..., None]
def finish(img, f, cut):
    img = np.maximum(img, 0) * VIG; l = img @ LUM; hot = img * smooth(.35, 1.1, l)[..., None]; img = img + blur(hot, 5) * .10 + wide(hot, 26) * .10 + wide(hot, 90, 16) * .12       # light spreads in the damp air and in the lens
    img = img * (1 + .35 * math.exp(-max(0, f - cut) / 1.6)) if f >= cut and cut > 1 else img                                                                      # every cut lands with a breath of light
    img = np.where(img > .78, .78 + .22 * (1 - np.exp(-(img - .78) / .22)), img); e = enc(img); m = e @ LUM; e = e + _grain(f % 8) * (.0105 * (1 - .55 * m) * smooth(-.02, .10, m))[..., None]
    return np.clip(e * 255 + np.random.default_rng(f).random((H, W, 1), dtype=f32) - .5, 0, 255).round().astype(np.uint8)
def seen(s, f):
    a, b = C.SHOTS[s]; img = camera(SHOW[s](f, f - a).astype(f32), s, f, f - a, b - a + 1)
    if s in ("reel", "okra"): q = img[1196:1324, :60]; x, y = GX[1196:1324, :60], GY[1196:1324, :60]; img[1196:1324, :60] = lerp(q, q[:, ::-1], ((1 - smooth(22, 33, x)) * smooth(1196, 1214, y) * (1 - smooth(1302, 1324, y)))[..., None])          # the tip of a lamp at the edge that nobody could make out
    return img
def render(f):
    s = C.shot_of(f); cut = C.SHOTS["cash"][0]; img = wipe(seen("bird", f), f, seen("cash", f)) if f in (cut - 1, cut) else wipe(seen(s, f), f); return finish(img, f, 0 if s in ("okra", "end") else C.SHOTS[s][0])          # these two carry on from the shot before them
def cover(out):
    """The picture that stands for the film in a profile: frame 50, a little brighter, its three lines lower so that the grid's 3:4 crop (y 240 to 1680) keeps them."""
    f = 50; i = f - 1; img = clip("vigil", moment("vigil", i)); img = img * (1.12 + .38 * np.exp(-(((GX - 540) / 330) ** 2 + ((GY - 1010) / 330) ** 2)))[..., None]
    for text, base, sd in (("One person.", 428, 2), ("Three companies.", 566, 4), ("No employees.", 704, 6)): c, g = name(text, 132, (540, base), align="center", seed=sd, wire=1.6, stagger=.62, draw=9, foot=.30).light(34, None, f); img = write(img, c, g, k=1.35)
    cv2.imwrite(out, finish(camera(img.astype(f32), "vigil", f, i, 62), f, 0)[..., ::-1])
def job(q):
    f, out = q
    try: cv2.imwrite(f"{out}/{f:04d}.png", render(f)[..., ::-1], [cv2.IMWRITE_PNG_COMPRESSION, 1]); return None
    except Exception as e: import traceback; return f"{f}: {traceback.format_exc()[-900:]}"
def prepare(): lay_plate("reel", "reel_c"); lay_plate("okra", "reel_c"); lay_join()
def main():
    a = argparse.ArgumentParser(); a.add_argument("--frames", default=f"1-{C.FRAMES}"); a.add_argument("--out", default=N + "out"); a.add_argument("--jobs", type=int, default=8); a.add_argument("--cover", help="write only the cover picture, to this file"); a = a.parse_args()
    if a.cover: return cover(a.cover)
    os.makedirs(a.out, exist_ok=True); prepare()
    fs = [x for p in a.frames.split(",") for x in (range(int(p.split("-")[0]), int(p.split("-")[-1]) + 1))]
    import multiprocessing as mp, time; t = time.time(); cv2.setNumThreads(1); bad = 0
    with mp.get_context("spawn").Pool(min(a.jobs, len(fs)), initializer=cv2.setNumThreads, initargs=(1,)) as p:
        for e in p.imap_unordered(job, [(f, a.out) for f in fs], chunksize=2):
            if e: bad += 1; print(e, flush=True) if bad < 4 else None
    print(f"{len(fs) - bad} of {len(fs)} frames in {time.time() - t:.0f} s"); sys.exit(bad > 0)
if __name__ == "__main__": main()
