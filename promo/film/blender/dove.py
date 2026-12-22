"""A white dove built like a real one: a lofted body with head, beak and eyes, two jointed wings (shoulder, elbow, wrist) that carry ten primaries,
ten secondaries and four tertials each under a sheet of coverts, a tail of twelve feathers, and a sealed letter gripped by its feet.
Plain numpy, posed for a whole flock at once. The bird looks along +Y, right is +X, up is +Z; metres, for a span of 70 cm."""
import numpy as np
R = np.radians
WHITE, SKIN, PINK, EYE, PAPER, WAX, SHADE = range(7)          # material slots: flight feathers, body, beak and legs, eyes, letter, seal, every other feather

# body, from the tip of the beak to the root of the tail: y, height of the middle, half width, half height
BODY = np.array([(.176, .0135, .0008, .0010), (.166, .0170, .0034, .0036), (.157, .0195, .0056, .0062), (.150, .0225, .0112, .0118), (.139, .0255, .0156, .0162), (.124, .0265, .0172, .0178), (.108, .0225, .0178, .0180), (.092, .0150, .0205, .0212),
                 (.070, .0040, .0305, .0315), (.042, -.0050, .0405, .0420), (.010, -.0085, .0430, .0440), (-.024, -.0060, .0385, .0380), (-.056, -.0005, .0290, .0275), (-.084, .0045, .0185, .0165), (-.108, .0070, .0115, .0085), (-.130, .0075, .0060, .0035)])
SEG = 10
SHOULDER = np.array([.024, .050, .018]); BONES = .055, .072, .064                                          # upper arm, forearm, hand
U = np.array([0, .34, .68, .90, 1.0]); WIDE = np.array([.55, .95, 1.0, .74, .22])                          # a feather: stations along it, and its width there
# coverts: along the arm, how far back they reach, how thick the front edge is, and which way they point with the wing open and folded
SHEET = np.array([(0, .074, .0130, -100, -104), (.5, .078, .0120, -98, -104), (1, .080, .0105, -96, -106), (1.5, .074, .0092, -90, -106), (2, .062, .0076, -76, -103), (2.5, .044, .0052, -46, -90), (3, .016, .0024, -16, -76)])
PROFILE = np.array([(-.02, 0), (.07, .85), (.30, 1.0), (.66, .55), (1.0, .10), (.62, -.12), (.22, -.55)])  # one closed slice of them: back along the chord, up

def _strip(n, rows, cols, start, flip=False):
    """Quads of n separate sheets of rows x cols points, stored one after another."""
    i = np.arange(rows * cols).reshape(rows, cols); q = np.stack([i[:-1, :-1], i[:-1, 1:], i[1:, 1:], i[1:, :-1]], -1).reshape(-1, 4); q = q[:, ::-1] if flip else q
    return (q[None] + np.arange(n)[:, None, None] * rows * cols + start).reshape(-1, 4)
def _tube(rows, seg, start, flip=False):
    i = np.arange(rows * seg).reshape(rows, seg); j = np.roll(i, -1, 1); q = np.stack([i[:-1], j[:-1], j[1:], i[1:]], -1).reshape(-1, 4); return (q[:, ::-1] if flip else q) + start

class Dove:
    """faces and mi (material per face) never change; pose() gives the points of every bird."""
    def __init__(s):
        a = np.linspace(0, 2 * np.pi, SEG, False); body = np.concatenate([np.stack([w * np.cos(a), np.full(SEG, y), z + h * np.sin(a)], 1) for y, z, w, h in BODY]); f, mi, k = [], [], 0
        def add(q, m): f.append(q); mi.append(np.full(len(q), m) if np.isscalar(m) else m)
        q = _tube(len(BODY), SEG, 0, True); add(q, np.where(np.arange(len(q)) < 2 * SEG, PINK, SKIN)); still = [body]; k = len(body)
        b = np.linspace(0, 2 * np.pi, 6, False)
        for sx in (-1, 1):                                    # eyes
            still.append(np.concatenate([np.stack([np.full(6, sx * (.0135 + x)), .1395 + r * np.cos(b), .0290 + r * np.sin(b)], 1) for x, r in ((0, .0030), (.0016, .0026), (.0024, .0012))])); add(_tube(3, 6, k, sx < 0), EYE); k += 18
        for sx in (-1, 1):                                    # legs, down to the top edge of the letter
            c = np.array([(1, 1), (-1, 1), (-1, -1), (1, -1)]) * .0024; still.append(np.concatenate([np.stack([sx * x + c[:, 0], y + c[:, 1], np.full(4, z)], 1) for x, y, z in ((.014, -.030, -.034), (.012, -.050, -.066), (.012, -.058, -.082))])); add(_tube(3, 4, k), PINK); k += 12
        up, back = np.array([0, -.30, -.954]), np.array([0, .954, -.30]); o = np.array([0, -.056, -.074]); still.append(np.stack([o + np.array([x, 0, 0]) + up * y for x, y in ((-.056, 0), (.056, 0), (.056, .078), (-.056, .078))])); add(np.array([[k, k + 1, k + 2, k + 3]]), PAPER); k += 4
        for d in (-1, 1):                                     # the seal shows on both sides
            t = np.linspace(0, 2 * np.pi, 8, False) * d; still.append(o + up * .039 + back * .0016 * d + np.stack([.0105 * np.cos(t), 0 * t, 0 * t], 1) + np.outer(.0105 * np.sin(t), up)); add(np.array([[k, k + 1, k + 2, k + 3], [k, k + 3, k + 4, k + 7], [k + 4, k + 5, k + 6, k + 7]]), WAX); k += 8
        s.still = np.concatenate(still); s.nt = 12; add(_strip(12, len(U), 2, k), np.repeat(np.where(np.arange(12) % 2, SHADE, WHITE), len(U) - 1)); k += 12 * len(U) * 2
        # flight feathers, from the wingtip to the body: how far along the arm the root sits (0 shoulder, 1 elbow, 2 wrist, 3 fingertip), direction open and folded, length, half width
        p, q, r = np.linspace(1, 0, 10), np.linspace(0, 1, 10), (np.arange(4) + .5) / 4
        s.root = np.concatenate([2 + p, 2 - q, 1 - r]); s.open = R(np.concatenate([-76 + 64 * p ** .9, -80 - 17 * q, -98 - 5 * r])); s.shut = R(np.concatenate([-103 + 28 * p, -104 - 4 * q, -108 - 2 * r]))
        s.len = np.concatenate([.120 + .050 * (1 - ((p - .82) / .82) ** 2), .114 - .018 * q, .092 - .018 * r]); s.half = np.concatenate([.0118 - .0022 * p, .0122 + 0 * q, .0125 + 0 * r]); s.hand = np.concatenate([.35 + .65 * p, .35 * (1 - q) ** 2, 0 * r]); s.nf = len(s.root)
        for flip in (False, True):
            add(_strip(s.nf, len(U), 2, k, flip), np.repeat(np.where(np.arange(s.nf) % 2, SHADE, WHITE), len(U) - 1)); k += s.nf * len(U) * 2; add(_tube(len(SHEET), len(PROFILE), k, not flip), SKIN); k += len(SHEET) * len(PROFILE)
        s.faces, s.mi, s.nv = np.concatenate(f), np.concatenate(mi).astype(int), k
    def pose(s, ph, amp=1., fan=0.):
        """ph: where each bird is in its wing beat (radians; 0 wings highest, pi lowest). amp: how deep it beats. fan: 0 tail closed, 1 spread to brake."""
        ph = np.asarray(ph, float); n = len(ph); amp, fan = np.broadcast_to(amp, n), np.broadcast_to(fan, n); c, dn, up = np.cos(ph), np.clip(np.sin(ph), 0, 1), np.clip(-np.sin(ph), 0, 1); dn2, up2 = np.clip(np.sin(ph - .45), 0, 1), np.clip(-np.sin(ph - .45), 0, 1)
        el = R(15) + R(49) * amp * c; droop = R(15) * dn2 * amp - R(40) * up2 * amp; fold = .80 * up ** 1.2 * np.clip(amp, 0, 1); twist = np.tan(R(13) * dn - R(20) * up) * amp; load = .11 * dn2 - .07 * up2 - .035
        mix = lambda a, b: a + (b - a) * fold[:, None]                                                      # open to folded, per bird
        ang = mix(R(np.array([-15., 24., -8.]))[None], R(np.array([-42., 56., -58.]))[None]); seg = np.stack([np.cos(ang), np.sin(ang)], -1) * np.array(BONES)[None, :, None]; J = np.concatenate([np.zeros((n, 1, 2)), np.cumsum(seg, 1)], 1)      # joints in the plane of the wing
        def at(t):
            """Points along the arm (n, len(t), 3) in space: past the wrist they follow the hand."""
            t = np.asarray(t, float); i = np.minimum(t.astype(int), 2); g = (t - i)[None, :, None]; p = J[:, i] * (1 - g) + J[:, i + 1] * g; w = J[:, 2:3]; far = (t > 2)[None, :]; e2 = (el + droop)[:, None]; e = el[:, None]; x = np.where(far, w[..., 0], p[..., 0]); h = np.where(far, p[..., 0] - w[..., 0], 0)
            return np.stack([x * np.cos(e) + h * np.cos(e2), p[..., 1], x * np.sin(e) + h * np.sin(e2)], -1), p[..., 1]
        def axes(a, e): ca, sa, ce, se = np.cos(a), np.sin(a), np.cos(e), np.sin(e); return np.stack([ca * ce, sa, ca * se], -1), np.stack([-sa * ce, ca, -sa * se], -1), np.stack([-se, 0 * se, ce], -1)
        o, yr = at(s.root); a = mix(s.open[None], s.shut[None]); e = el[:, None] + droop[:, None] * s.hand[None]; d, side, nrm = axes(a, e); L = s.len[None] * (1 - .06 * fold[:, None]); k = np.arange(s.nf)
        f = o[:, :, None] + d[:, :, None] * (L[..., None] * U)[..., None]; back = -(yr[..., None] + np.sin(a)[..., None] * L[..., None] * U); lift = L[..., None] * U ** 2 * load[:, None, None] + twist[:, None, None] * np.maximum(back, 0) + (.0011 * (k % 2) + .00035 * k)[None, :, None]
        wd = (s.half[:, None] * WIDE)[None]; f = f + nrm[:, :, None] * lift[..., None]; f = np.stack([f - side[:, :, None] * wd[..., None] - nrm[:, :, None] * (.16 * wd)[..., None], f + side[:, :, None] * wd[..., None] + nrm[:, :, None] * (.16 * wd)[..., None]], 3).reshape(n, -1, 3)
        o, yr = at(SHEET[:, 0]); a = mix(R(SHEET[:, 3])[None], R(SHEET[:, 4])[None]); e = el[:, None] + droop[:, None] * np.clip(SHEET[:, 0] - 1.6, 0, 1)[None]; d, side, nrm = axes(a, e); cb = PROFILE[:, 0]; ch = SHEET[:, 1][None, :, None] * cb; th = SHEET[:, 2][:, None] * PROFILE[:, 1]
        g = o[:, :, None] + d[:, :, None] * ch[..., None] + side[:, :, None] * (SHEET[:, 2][:, None] * .55 * (1 - cb))[None, ..., None] + nrm[:, :, None] * (th[None] + twist[:, None, None] * np.maximum(-(yr[..., None] + np.sin(a)[..., None] * ch), 0) + .0016)[..., None]; w = np.concatenate([f, g.reshape(n, -1, 3)], 1) + SHOULDER
        t = np.linspace(-1, 1, 12); a = R(-90) + R(15 + 34 * fan)[:, None] * t; d = np.stack([np.cos(a), np.sin(a), 0 * a - .04], -1); sd = np.stack([-np.sin(a), np.cos(a), 0 * a], -1); L = (.112 - .008 * t ** 2)[None, :, None] * U; wd = (.0125 * WIDE)[None, None]
        c0 = np.stack([.0045 * t, 0 * t - .102, .0085 - .0025 * t ** 2 + .0008 * np.abs(np.arange(12) - 5.5)], 1)[None, :, None] + d[:, :, None] * L[..., None] - np.array([0, 0, .010]) * (t ** 2)[None, :, None, None] * U[None, None, :, None]; tail = np.stack([c0 - sd[:, :, None] * wd[..., None], c0 + sd[:, :, None] * wd[..., None] + np.array([0, 0, .0012])], 3).reshape(n, -1, 3)
        return np.concatenate([np.broadcast_to(s.still, (n,) + s.still.shape), tail, w, w * np.array([-1, 1, 1])], 1)
