"""Takes out of the filmed clips what the model painted and the film does not want.
   python clean.py knight    the portrait (clip/knight_1.mp4): a second sun stood behind him, although his helm shows that the sun is behind the camera. Writes plate/bird.npy (the
                             clean clip) and plate/crown.npy (matte of the spikes, rows 380 to 900), so that windows can hang behind his crown
   python clean.py helm      plate/helm.npy: where his helm is in every picture (affine, against picture 60)
   python clean.py money     the money shot without any money: plate/cash_c.png, and plate/tilt.npy, how far the sky has moved in every picture of the last clip"""
import cv2, numpy as np, sys
from multiprocessing import Pool
from plates import frames, load, N
np.seterr(divide="ignore", over="ignore", invalid="ignore")          # Apple's matrix code raises false alarms
Y0, Y1 = 380, 900; EL = lambda n: cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (n, n)); smooth = lambda a, b, x: (lambda t: t * t * (3 - 2 * t))(np.clip((x - a) / (b - a), 0, 1)); lum = lambda a: a.astype(np.float32) @ np.float32([.2126, .7152, .0722])
def thin(l): l = cv2.GaussianBlur(l, (0, 0), .9); return l - cv2.morphologyEx(l, cv2.MORPH_OPEN, EL(47))          # bright things narrower than 47 px: spikes, not dawn or fog
def job(a):
    i, k, sky = a; l = lum(k); X, Y = np.meshgrid(np.arange(1080), np.arange(1920)); r = np.hypot(X - 540, Y - 305); s0 = lum(sky)
    free = (Y < 640) & (thin(l) < 5) & (r > 88); g = np.array([np.median((l - s0)[free & (abs(r - q) < 9)]) if (free & (abs(r - q) < 9)).sum() > 200 else np.nan for q in range(90, 420, 14)]); g = np.interp(np.arange(420), np.arange(90, 420, 14), np.nan_to_num(np.maximum.accumulate(np.nan_to_num(g[::-1], nan=0.))[::-1])); glow = g[np.minimum(r, 419).astype(int)] * (r > 80)
    a = smooth(5, 17, l - s0 - glow) * (Y > 440); a = np.maximum(a, smooth(5, 17, thin(l)) * (Y > 440)); w = 1 - smooth(610, 690, Y.astype(np.float32)); m = (w * (1 - a))[..., None]; out = k * (1 - m) + sky * m; crown = smooth(5, 16, thin(l)) * (abs(X - 540) > 60)
    return i, np.clip(out, 0, 255).round().astype(np.uint8), (np.clip(cv2.GaussianBlur(crown.astype(np.float32), (0, 0), .6)[Y0:Y1], 0, 1) * 255).astype(np.uint8)
def knight():
    K = list(frames(f"{N}clip/knight_1.mp4")); a = K[0].astype(np.float32); m = cv2.dilate((thin(lum(a)) > 4).astype(np.uint8), EL(9)); m[:440] = 0; m[720:] = 0; op = np.dstack([cv2.GaussianBlur(cv2.morphologyEx(a[..., c], cv2.MORPH_OPEN, EL(61)), (0, 0), 9) for c in range(3)]); f = cv2.GaussianBlur(m.astype(np.float32), (0, 0), 3)[..., None]; f = np.clip(f * 1.6, 0, 1); sky = a * (1 - f) + op * f          # the first picture has no sun yet; its sky without the spikes is the sky for all
    B = np.zeros((len(K), 1920, 1080, 3), np.uint8); M = np.zeros((len(K), Y1 - Y0, 1080), np.uint8)
    with Pool(8) as p:
        for i, o, c in p.imap_unordered(job, [(i, k, sky) for i, k in enumerate(K)], chunksize=4): B[i], M[i] = o, c
    np.save(N + "plate/bird.npy", B); np.save(N + "plate/crown.npy", M); print(B.shape, M.shape, "left of the sun:", np.round(lum(B[60])[240:370, 470:610].mean() - lum(B[0])[240:370, 470:610].mean(), 2))
HELM = np.float32([(375, 1030), (364, 940), (358, 850), (364, 790), (381, 740), (405, 705), (440, 678), (485, 657), (540, 648), (595, 655), (645, 680), (685, 725), (705, 770), (714, 820), (712, 880), (702, 960), (688, 1025)])
SPIKES = [(232.5, 833.5, 366, 836, 368, 854), (234, 729, 371, 787.5, 368, 809), (275.5, 638.5, 398, 737, 387, 754), (353.5, 548.5, 438, 690.5, 427, 699), (451, 504.5, 476, 669, 496, 667), (560, 472, 535.5, 657, 557, 657), (670, 500, 594.5, 666, 611, 672), (767, 545, 644.5, 697, 659, 706), (851.5, 631.5, 683.5, 747, 692, 762.5), (887, 738.5, 700, 794.5, 704, 816.5), (868.5, 843, 704, 839, 705, 861)]          # tip and foot of each, in picture 60 of the clip
def spike(q):                                                 # follows one spike through the clip: when he turns his head it moves differently from the helm
    k, T = q; p = np.float32(SPIKES[k]).reshape(3, 2); lo = np.maximum(p.min(0) - 70, 0).astype(int); hi = (p.max(0) + 70).astype(int); B = np.load(N + "plate/bird.npy", mmap_mode="r"); up = lambda M: np.vstack([M, [0, 0, 1]])
    def g(j): a = cv2.cvtColor(np.asarray(B[j][lo[1]:hi[1], lo[0]:hi[0]]), cv2.COLOR_RGB2GRAY).astype(np.float32); return cv2.GaussianBlur(a, (0, 0), 1.2) - cv2.GaussianBlur(a, (0, 0), 14)
    m = np.zeros((hi - lo)[::-1], np.uint8); cv2.fillPoly(m, [np.round(p - lo).astype(np.int32)], 255); cv2.circle(m, tuple(np.round(p[0] - lo).astype(int).tolist()), 4, 255, -1); m = cv2.dilate(m, EL(17)); foot = p[1:].mean(0); mid = (p[0] + foot) / 2; Y, X = np.nonzero(m); tpl = g(60)[Y, X]; tpl = (tpl - tpl.mean()) / tpl.std(); XY = np.stack([X, Y, 0 * X + 1], 1).astype(np.float32) + np.float32([*lo, 0])
    def turned(b, v): c, s_ = np.cos(v[2]), np.sin(v[2]); r = np.float32([[c, -s_], [s_, c]]); o = b[:, :2] @ mid + b[:, 2]; return np.c_[r @ b[:, :2], r @ (b[:, 2] - o) + o + v[:2]].astype(np.float32)          # b, then turned about the middle of the spike and shifted
    def score(im, M): q = XY @ M.T - np.float32(lo); v = cv2.remap(im, q[:, 0].reshape(-1, 1), q[:, 1].reshape(-1, 1), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE).ravel(); return float(((v - v.mean()) * tpl).mean() / (v.std() + 1e-3))
    R = np.zeros((len(B), 3), np.float32); fit = np.ones(len(B))
    for order in (range(60, len(B)), range(60, -1, -1)):
        v = np.zeros(3)
        for j in order:
            im = g(j); best = score(im, turned(T[j], v))
            for st in (4., 2., 1., .5, .25):                     # look around in ever smaller steps
                while True:
                    c = [(score(im, turned(T[j], w)), tuple(w)) for w in (v + np.array(d) * (st, st, st * .012) for d in ((1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)))]; b, w = max(c)
                    if b <= best + 1e-5 or np.abs(w[:2]).max() > 34 or abs(w[2]) > .2: break
                    best, v = b, np.array(w)
            R[j], fit[j] = v, best
    R = np.stack([np.convolve(np.pad(R[:, i], 2, "edge"), np.float32([1, 2, 3, 2, 1]) / 9, "valid") for i in range(3)], 1); return k, np.stack([turned(T[j], R[j]) for j in range(len(B))]), float(fit.min()), np.abs(R).max(0).round(2).tolist()
def helm():
    B = np.load(N + "plate/bird.npy", mmap_mode="r"); g = lambda k: cv2.GaussianBlur(cv2.cvtColor(np.asarray(B[k][440:1100, 200:900]), cv2.COLOR_RGB2GRAY), (0, 0), 2)[::2, ::2]; m = np.zeros((1920, 1080), np.uint8); cv2.fillPoly(m, [HELM.astype(np.int32)], 255); m = cv2.erode(m, EL(9))[440:1100:2, 200:900:2]; T = np.zeros((len(B), 2, 3), np.float32); base = g(60)
    for order in (range(60, len(B)), range(60, -1, -1)):
        w = np.eye(2, 3, dtype=np.float32)
        for k in order: _, w = cv2.findTransformECC(base, g(k), w, cv2.MOTION_AFFINE, (3, 80, 1e-5), m, 5); T[k] = w
    S = np.float32([[2, 0, 200], [0, 2, 440], [0, 0, 1]]); T = np.stack([(S @ np.vstack([t, [0, 0, 1]]) @ np.linalg.inv(S))[:2] for t in T]).astype(np.float32); T = np.stack([np.convolve(np.pad(T[:, i, j], 2, "edge"), np.float32([1, 2, 3, 2, 1]) / 9, "valid") for i in (0, 1) for j in (0, 1, 2)], 1).reshape(-1, 2, 3); np.save(N + "plate/helm.npy", T); c = np.float32([540, 830, 1]); print("the helm moves", (T @ c - T[60] @ c)[::20].round(1).tolist())
    with Pool(8) as p: r = sorted(p.map(spike, [(k, T) for k in range(len(SPIKES))])); np.save(N + "plate/spikes.npy", np.stack([q[1] for q in r])); print("spikes, worst match of each and how far it strays from the helm:", [(round(q[2], 2), q[3]) for q in r])
def money():
    C, E = load("cash"), load("end"); g = lambda a: cv2.cvtColor(np.asarray(a), cv2.COLOR_RGB2GRAY).astype(np.float32); box = (slice(360, 700), slice(400, 710)); win = cv2.createHanningWindow((310, 340), cv2.CV_32F); T = np.zeros((72, 2), np.float32); base = g(C[0]); dy = 0
    for k in range(72):                                       # follow the eclipse down
        m = int(round(dy)); s, _ = cv2.phaseCorrelate(base[box], g(E[k])[360 + m:700 + m, 400:710], win); T[k] = s[0], s[1] + m; dy = 2 * T[k, 1] - T[k - 1, 1] if k else T[k, 1]
    T = np.stack([np.convolve(np.pad(T[:, j], 2, "edge"), np.float32([1, 2, 3, 2, 1]) / 9, "valid") for j in (0, 1)], 1); np.save(N + "plate/tilt.npy", T)
    a = np.asarray(C[0]).astype(np.float32); X, Y = np.meshgrid(np.arange(1080, dtype=np.float32), np.arange(1920, dtype=np.float32)); x0, x1 = 300, 526
    w = smooth(975, 1000, Y[:, 0])[:, None]; r = (x1 + 24) * (1 - w) + 625 * w                 # brightness is matched beside the hole: on the right close to the note in the sky, further out below, where his fingers are
    side = lambda q: (cv2.blur(q, (30, 5))[:, x0 - 24], cv2.blur(q, (30, 5))[:, x1 + 24] * (1 - w) + cv2.blur(q, (30, 5))[:, 625] * w); t = np.clip((X - x0 + 24) / (r - x0 + 24), 0, 1)[..., None]; between = lambda q: side(q)[0][:, None] * (1 - t) + side(q)[1][:, None] * t
    sky = between(a) + (a - cv2.GaussianBlur(a, (0, 0), 3))[:, ::-1] * .8                      # above the land the sky is a plain gradient; it borrows its grain
    k = 36; b = cv2.warpAffine(np.asarray(E[k]).astype(np.float32), np.float32([[1, 0, -T[k, 0]], [0, 1, -T[k, 1]]]), (1080, 1920), flags=cv2.INTER_CUBIC); ratio = cv2.blur(np.clip(between(a) / np.maximum(between(b), 1), .5, 2), (1, 9)); ratio[1160:] = ratio[1160]; b = b * ratio          # the hills and the fog from later, when hand and note are gone
    fill = sky + (b - sky) * smooth(880, 925, Y)[..., None]; xl, xr = np.where(Y > 1150, 262, x0), np.where(Y > 990, 610, x1); m = smooth(xl - 14, xl + 8, X) * (1 - smooth(xr - 8, xr + 14, X)) * smooth(745, 770, Y) * (1 - smooth(1225, 1245, Y)); out = a + (fill - a) * m[..., None]
    l = cv2.GaussianBlur(lum(out), (0, 0), 1); far = np.hypot(X - 555, Y - 504) > 215; dark = (cv2.medianBlur(out.astype(np.uint8), 41).astype(np.float32) @ np.float32([.2126, .7152, .0722]) - l > 3.5) & far & (Y < 930) & (Y > 40); n, lab, st, _ = cv2.connectedComponentsWithStats(dark.astype(np.uint8)); keep = np.isin(lab, [j for j in range(1, n) if 40 < st[j, 4] < 1500]); print("stray notes taken out:", [tuple(st[j, :2]) for j in range(1, n) if 40 < st[j, 4] < 1500])
    out = cv2.inpaint(np.clip(out, 0, 255).round().astype(np.uint8), cv2.dilate(keep.astype(np.uint8), EL(15)), 7, cv2.INPAINT_TELEA); cv2.imwrite(N + "plate/cash_c.png", out[..., ::-1]); print("the sky sinks", np.round(T[[1, 12, 24, 36, 46], 1], 1))
if __name__ == "__main__": [dict(knight=knight, helm=helm, money=money)[n]() for n in sys.argv[1:] or ("knight", "helm", "money")]
