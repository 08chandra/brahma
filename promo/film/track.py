"""Finds the screens in the filmed clips, frame by frame, so that the real app can be laid into them: plate/quads.json {name: [[4 corners] per frame]} (TL TR BR BL, pixels).
   Lit screens (blue on a black bezel): every side is sampled across its edge, a line is fitted to the half-way crossings, the lines are intersected. The phone (black on dark) is followed with an affine fit of the picture around it. Then a smooth curve in time."""
import cv2, json, numpy as np, os, sys
sys.path.insert(0, os.path.dirname(__file__)); from plates import load, N
f32 = np.float32
LIT = dict(boot=[(217, 1078), (861, 1076), (864, 1471), (216, 1473)], reel=[(123, 1541), (423, 1587), (392, 1833), (81, 1770)], okra=[(123, 1541), (423, 1587), (392, 1833), (81, 1770)], cash_mac=[(366, 1440), (647, 1441), (653, 1613), (360, 1608)])
PHONE = [(319, 1041), (498, 1033), (521, 1412), (327, 1421)]
def line(p):                                                  # total least squares with outliers thrown away
    k = np.ones(len(p), bool)
    for _ in range(6): c = p[k].mean(0); n = np.linalg.svd(p[k] - c)[2][1]; r = np.abs((p - c) @ n); k = r < max(.35, 2.2 * np.median(r[k]))
    return n, n @ c, r[k].mean()
def meet(a, b): return np.linalg.solve(np.stack([a[0], b[0]]), [a[1], b[1]])
def fit(img, q, reach=9, n=90, skip=.07):
    q = np.asarray(q, float); L = []; c = q.mean(0)
    for i in range(4):
        a, b = q[i], q[(i + 1) % 4]; d = (b - a) / np.linalg.norm(b - a); m = np.array([d[1], -d[0]]); m = m if m @ (a - c) > 0 else -m
        s = a + np.linspace(skip, 1 - skip, n)[:, None] * (b - a); o = np.linspace(-reach, reach, 8 * reach + 1); P = (s[:, None] + o[None, :, None] * m).astype(f32); v = cv2.remap(img, P[..., 0], P[..., 1], cv2.INTER_LINEAR); v = cv2.GaussianBlur(v, (0, 0), 2)
        hi, lo = np.median(v[:, :8 * 3], 1), v[:, -8 * 4:].min(1); h = (hi + lo) / 2; pts = []
        for k in range(n):
            if hi[k] - lo[k] < 12: continue
            j = np.nonzero((v[k, :-1] >= h[k]) & (v[k, 1:] < h[k]))[0]
            if len(j): j = j[np.argmin(np.abs(o[j]))]; t = (v[k, j] - h[k]) / (v[k, j] - v[k, j + 1]); pts.append(s[k] + (o[j] + t * (o[1] - o[0])) * m)
        L.append(line(np.array(pts)))
    return np.array([meet(L[3], L[0]), meet(L[0], L[1]), meet(L[1], L[2]), meet(L[2], L[3])]), [round(l[2], 2) for l in L]
def smooth(Q, w):                                             # local straight-line fit in time, wide window: the camera glides
    Q = np.array(Q); T = np.arange(len(Q)); out = np.empty_like(Q)
    for i in T: k = np.exp(-.5 * ((T - i) / w) ** 2); A = np.stack([np.ones(len(T)), T - i, (T - i) ** 2], 1); out[i] = np.linalg.lstsq(A * k[:, None] ** .5, Q.reshape(len(Q), -1) * k[:, None] ** .5, rcond=None)[0][0].reshape(4, 2)
    return out
if __name__ == "__main__":
    out = {}
    for n, q in LIT.items():
        a = load("cash" if n == "cash_mac" else n); Q, bad = [], []; still = n != "boot"
        for f in range(len(a)): q, r = fit(a[f][..., 2].astype(f32), q); Q.append(q); bad.append(max(r))
        S = np.repeat(np.median(np.array(Q), 0)[None], len(Q), 0) if still else smooth(Q, 9); out[n] = S.round(3).tolist(); d = np.linalg.norm(np.array(Q) - S, axis=2)
        print(n, "first", S[0].round(1).tolist(), "last", S[-1].round(1).tolist(), "| raw against smooth: mean %.2f, worst %.2f px, line fit %.2f" % (d.mean(), d.max(), max(bad)))
    a = load("cash"); x0, y0, x1, y1 = 285, 1000, 600, 1440; g = lambda f: cv2.GaussianBlur(cv2.cvtColor(a[f][y0:y1, x0:x1], cv2.COLOR_RGB2GRAY), (0, 0), 1.2).astype(f32); m = np.zeros((y1 - y0, x1 - x0), np.uint8); cv2.fillPoly(m, [(np.array([(300, 1050), (560, 1050), (580, 1360), (520, 1432), (300, 1432)]) - (x0, y0)).astype(np.int32)], 255); M = np.eye(2, 3, dtype=f32); A, cc = [], []
    for f in range(len(a)): c, M = cv2.findTransformECC(g(0), g(f), M, cv2.MOTION_AFFINE, (cv2.TERM_CRITERIA_EPS | cv2.TERM_CRITERIA_COUNT, 200, 1e-6), m, 5); cc.append(c); A.append(M.copy())
    p = np.array(PHONE, float) - (x0, y0); Q = [p @ M[:, :2].T + M[:, 2] + (x0, y0) for M in A]; S = smooth(Q, 6); out["phone"] = S.round(3).tolist(); d = np.linalg.norm(np.array(Q) - S, axis=2)
    e = load("end"); ecl = []                                  # the last clip tilts up: the eclipse tells how far, the laptop is measured where nothing stands before it, the phone while it is still held up
    for f in range(len(e)): g = cv2.GaussianBlur(cv2.cvtColor(e[f][380:760, 380:720], cv2.COLOR_RGB2GRAY), (0, 0), 2); n, l, st, c = cv2.connectedComponentsWithStats((g < 30).astype(np.uint8)); k = 1 + np.argmin([abs(st[i, 4] - np.pi * 93 ** 2) for i in range(1, n)]); ecl.append(c[k] + (380, 380))
    ecl = np.array(ecl); q, M_ = [(354, 1574), (635, 1578), (639, 1748), (347, 1743)], {}
    for f in range(len(e) - 1, 53, -1): q, r = fit(e[f][..., 2].astype(f32), q); M_[f] = q
    a0, lo = np.array(out["cash_mac"][-1]), min(M_); u = lambda f: (ecl[f, 1] - ecl[0, 1]) / (ecl[lo, 1] - ecl[0, 1]); Q = [M_[f] if f in M_ else a0 + (M_[lo] - a0) * u(f) for f in range(len(e))]; S = smooth(Q, 4); out["end_mac"] = S.round(3).tolist(); print("end: eclipse", ecl[0].round(1).tolist(), "->", ecl[-1].round(1).tolist(), "laptop", S[-1].round(1).tolist(), "raw against smooth %.2f px" % np.linalg.norm(np.array([Q[f] for f in M_]) - np.array([S[f] for f in M_]), axis=2).max())
    x0, y0, x1, y1 = 285, 990, 620, 1560; g = lambda f: cv2.GaussianBlur(cv2.cvtColor(e[f][y0:y1, x0:x1], cv2.COLOR_RGB2GRAY), (0, 0), 1.6).astype(f32); m = np.zeros((y1 - y0, x1 - x0), np.uint8); cv2.fillPoly(m, [(np.array([(296, 1030), (575, 1030), (585, 1360), (525, 1432), (300, 1432)]) - (x0, y0)).astype(np.int32)], 255); M = np.eye(2, 3, dtype=f32); base = np.array(out["phone"][-1]); A = [M.copy()]; cc = [1.]
    for f in range(1, 16): c, M = cv2.findTransformECC(g(0), g(f), M, cv2.MOTION_AFFINE, (cv2.TERM_CRITERIA_EPS | cv2.TERM_CRITERIA_COUNT, 300, 1e-6), m, 5); cc.append(c); A.append(M.copy())
    out["end_phone"] = smooth([(base - (x0, y0)) @ M[:, :2].T + M[:, 2] + (x0, y0) for M in A], 2).round(3).tolist(); print("end: phone sinks to", np.round(out["end_phone"][-1], 1).tolist(), "likeness %.3f" % min(cc))
    print("phone last", S[-1].round(1).tolist(), "moves at most %.1f px, raw against smooth %.2f, likeness %.4f" % (np.linalg.norm(S - S[0], axis=2).max(), d.max(), min(cc))); json.dump(out, open(N + "plate/quads.json", "w"))
