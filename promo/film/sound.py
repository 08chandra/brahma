"""The film's sound: a night plain, glass, sparks, water, wings, paper. Every event sits on the 140 BPM grid of clock.py, so a song at 140 fits on top.

  PROMO_WORK=... python promo/film/sound.py            writes $PROMO_WORK/film/night/audio/film.wav: 48 kHz stereo 24 bit, exactly as long as the picture
Loud at the cuts, thin in between: the low end is short and the highs are soft, so a loud track can run over it. sound_check.py measures and draws it."""
from foley import *
from clock import BANK, FLAP, FLIGHTS, HERO, LAST, LINK, LOCK, POPS, PRINT, WIDE, beats

# ---- instruments of the night
def halo(d, k, lo=220, hi=1800, n=14, slope=.35, rate=.8, q=18, air=.12):
    """The plain sings: wind through a dozen unrelated hollows, each swelling and fading on its own. Heard as a far choir, though nothing in it holds a note."""
    r = R("halo", k); c = np.exp(np.sort(r.uniform(np.log(lo), np.log(hi), n))); g = np.linspace(0, d, max(4, int(d * rate * 3) + 2)); A = [r.random(len(g)) ** 1.8 for _ in c]; ph = r.uniform(0, 6.3, n)
    return norm(np.stack([shape(white(d, "ha", k, ch) * .8 + white(d, "ha", k) * .6, lambda t, f: sum(np.interp(t, g, a) * (lo / ci) ** slope * bell(f, ci * (1 + .012 * np.sin(.9 * t + p)), q) for ci, a, p in zip(c, A, ph)) + air * bell(f, 2600, .8), 4096) for ch in "LR"], 1))
def shimmer(d, k, lo=640, hi=7400, n=90, slope=.6, rate=2.):
    """Glass dust: a hundred unrelated tones, each too short-lived to be a note."""
    r = R("shim", k); t = T(d); out = np.zeros((len(t), 2)); f = np.exp(r.uniform(np.log(lo), np.log(hi), n)); g = np.linspace(0, d, max(4, int(d * rate * 3) + 2))
    for q in f: e = np.interp(t, g, r.random(len(g)) ** 2.4); p = r.uniform(0, np.pi / 2); x = np.sin(2 * np.pi * q * t + r.uniform(0, 6.3)) * e * (lo / q) ** slope; out[:, 0] += x * np.cos(p); out[:, 1] += x * np.sin(p)
    return norm(out)
VOICE = {15: (23, 228, 1292, 11, .47, .42, .31, .154, .10), 50: (34, 349, 2535, 17, .44, .19, .29, .095, .13), 35: (35, 416, 1725, 17, .68, .31, .07, .10, .08)}    # out of 64 tried, the three that are heard as people singing
def bloom(k, size=1., v=15):
    """Letters fill with light: a breath of warm air, the far choir opening its mouth, a little glass dust. v: which voices."""
    q, lo, hi, n, sl, sh, br, at, air = VOICE[v]; d = 2.4 * size; t = T(d); e = (np.minimum(t / at, 1) ** .7 * np.exp(-t / (.60 * size)))[:, None]; a = norm(np.stack([shape(white(d, "bloom", k, c), lambda t, f: bell(f, 520, .9) + .35 * bell(f, 2600, 1.) * np.exp(-t / .12), 1024) for c in "LR"], 1)) * (np.minimum(t / .05, 1) * np.exp(-t / (.16 * size)))[:, None]
    return edges(norm(norm(halo(d, ("b", v), lo, hi, n, sl, 1.6, q, air) * e) + sh * norm(shimmer(d, ("b", k), lo * 2, 8000, 90) * e) + br * a), .002, .3)
def fizz(d, k, p0=-.5, p1=.5, rate=620):
    """White sparks drawing a line: thousands of pinpricks and a thin electric hiss, moving along the word."""
    env = lambda t: np.clip(t / .06, 0, 1) * np.clip((d - t) / (.35 * d), 0, 1); tm = scatter(d, lambda t: rate * env(t) * gusty(d, ("fz", k), 14, .5), ("fizz", k)); r = R("fizz", k); p = np.clip(p0 + (p1 - p0) * tm / d + r.normal(0, .22, len(tm)), -1, 1)
    x = rain(tm, np.exp(r.normal(-.4, .75, len(tm))), d, ("fizz", k), 3600, 14000, (.0002, .0014), pan=p); h = np.stack([band(white(d, "fh", k, c), 5200, 15000) for c in "LR"], 1) * (gusty(d, ("fg", k), 70, .9) * env(T(d)))[:, None]; return edges(norm(norm(x) + .22 * norm(h)), .004, .05)
def rush(k, d=.26, f0=260, f1=2600):
    """A window on its way: air in front of a pane of glass, rising, cut off as it lands."""
    t = T(d); return edges(norm(shape(white(d, "rush", k), lambda t, f: bell(f, f0 * (f1 / f0) ** (np.clip(t / d, 0, 1) ** 1.5), 1.2) + .4 * bell(f, 190, 1.4), 512)) * (t / d) ** 2.4 * gusty(d, ("rg", k), 40, .2), .004, .012)
def pane(k, size=1.):
    """It stands: a slab of glass set down hard. A dozen short glass modes, a click of contact, a dull thud, a push of air."""
    r = R("pane", k); d = .9; t = T(d); n = 12; f0 = 1150 / size; f = np.sort(np.exp(r.uniform(np.log(f0), np.log(min(9500, 9 * f0)), n))); y = norm(ring(f, .058 * size ** .3 * (f0 / f) ** .5, (f[0] / f) ** .15 * r.uniform(.3, 1, n), d, ("pane", k), .00012))
    y = y + (.55 + .35 * size) * norm(band(white(d, "pt", k), 85, 380) * np.exp(-t / (.034 * size))) + .55 * norm(band(white(d, "pc", k), 1500, 9000) * np.exp(-t / .0018)) + .16 * norm(band(white(d, "pa", k), 350, 2400, 1) * np.exp(-t / .07) * np.minimum(t / .01, 1)); return edges(norm(np.tanh(1.2 * norm(y))), .0002, .2)
def window(b, k, side, g=-6., size=1., hall=-14, hills=-20, src=-.45):
    """A window flies out of the laptop (left of the middle) and stands on beat b."""
    d = .225; x = rush(k, d + .035); put(x, b, g - 1, np.linspace(src, side, len(x)) if side is not None else 0, lead=d, hall=-20); put(pane(k, size), b, g, side, part="hit", hall=hall, hills=hills); put(norm(np.sin(2 * np.pi * np.cumsum(58 * (1 + 1.4 * np.exp(-T(.3) / .02))) / SR) * np.exp(-T(.3) / .055)), b, g - 3, part="sub"); push(b, -11, .12)
def drops(d, k, n, lo=260, hi=1500, spread=.9, when=None):
    """Bubbles: each rings at the pitch of its size and rises as it nears the surface."""
    r = R("bub", k); t = T(.11); out = np.zeros((len(T(d)) + int(.15 * SR), 2)); tm = np.sort(r.uniform(0, d, n)) if when is None else when(r, n)
    for u in np.clip(tm, 0, d): f = np.exp(r.uniform(np.log(lo), np.log(hi))); x = np.sin(2 * np.pi * np.cumsum(f * (1 + r.uniform(.05, .5) * t / .06)) / SR) * np.exp(-t / (r.uniform(.006, .03) * (600 / f) ** .4)) * np.minimum(t / .0012, 1); i = int(u * SR); p = (r.uniform(-spread, spread) + 1) * np.pi / 4; out[i:i + len(t)] += (x * r.uniform(.15, 1) ** 1.6)[:, None] * np.array([np.cos(p), np.sin(p)])
    return norm(out)
def pour(d, k):
    """Water running off something huge: a rain of small bubbles under a broad, uneven rush."""
    n = np.stack([shape(white(d, "pr", k, c), lambda t, f: (np.maximum(f, 200) / 700) ** -.55 / (1 + (170 / f) ** 3) / (1 + (f / 9500) ** 4), 1024) * gusty(d, ("pg", k, c), 22, .28) for c in "LR"], 1); return norm(norm(n) + .55 * drops(d, ("po", k), int(330 * d), 420, 3800)[:len(n)])
def splash(k, d=1.9):
    """The surface breaks: a slap, a tower of water, and what falls back."""
    t = T(d); up = np.stack([shape(white(d, "sp", k, c), lambda t, f: 1 / (1 + (f / (9000 * np.exp(-t / .5) + 900)) ** 2) / (1 + (150 / f) ** 2), 1024) * (np.exp(-t / .16) + .55 * np.exp(-((t - .34) / .22) ** 2)) * np.minimum(t / .006, 1) * gusty(d, ("sg", k, c), 30, .35) for c in "LR"], 1); s = norm(band(white(d, "ss", k), 60, 330) * np.exp(-t / .10) * np.minimum(t / .004, 1))
    return edges(norm(norm(up) + .8 * s[:, None] + .5 * drops(d, ("sd", k), 240, 260, 2600, when=lambda r, n: np.sort(.05 + r.exponential(.45, n)))[:len(t)] * np.minimum(t / .1, 1)[:, None]), .001, .5)
def whale(d, k, pts, jit=.13, sub_=.41, air=.65, lp=1150, grit=.74):
    """A humpback, from the throat out: pulses of a rough voice whose pitch never stands still, every second one weaker at the edges of the call, breath in between, all of it dull with distance and water."""
    t = T(d); f = np.exp(curve(d, *[(a, np.log(b)) for a, b in pts])); slow = lambda tag, hz: (lambda n: n / n.std())(band(white(d + .2, tag, k), None, hz)[int(.1 * SR):][:len(t)]); f = f * (1 + jit * .35 * slow("wj", 45) + .03 * slow("wm", 7)); p = np.cumsum(f) / SR; q = p % 1
    g = np.where(q < .6, np.sin(np.pi * np.clip(q / .6, 0, 1)) ** 2 * (q / .6), 0); x = np.diff(g, prepend=0) * SR / f / 20; amp = 1 + sub_ * np.where(np.floor(p) % 2 == 0, 1, -1) * curve(d, (0, 1), (d * .22, .9), (d * .4, .15), (d * .75, .2), (d, 1)); x = (x * amp + white(d, "wb", k) * (.3 + g) * air * np.abs(x).std() * 1.5) * np.exp(grit * .4 * slow("wa", 60))
    ix = lambda u: np.clip((u * SR).astype(int), 0, len(t) - 1); x = shape(x, lambda u, F: (bell(F, 300 + .6 * f[ix(u)], 1.) + .55 * bell(F, 780 + 1.1 * f[ix(u)], 1.6) + .18 * bell(F, 1700, 1.5) + .02) / (1 + (F / lp) ** 4), 1024); return edges(norm(x * curve(d, (0, .1), (d * .12, .7), (d * .45, 1), (d * .8, .6), (d, 0))), .02, .1)
def fire(d, k):
    """Fire: a low flutter of air and wood that snaps."""
    r = R("fire", k); tm = scatter(d, lambda t: 46 + 0 * t, ("fr", k)); x = rain(tm, np.exp(r.normal(-.6, 1.0, len(tm))), d, ("fire", k), 900, 7000, (.0005, .004)); return edges(norm(norm(x) + .5 * norm(band(tilt(d, 4, "fl", k), 70, 700, 1) * gusty(d, ("ff", k), 9, .7))), .01, .1)
def scratch(d, k, rate=8.5):
    """An engraver's pencil: quick strokes to and fro on rough paper."""
    t = T(d); ph = rate * t + .15 * np.sin(2 * np.pi * 1.3 * t); s = np.abs(np.sin(np.pi * ph)) ** .7; o = (np.floor(ph) % 2); x = shape(white(d, "scr", k), lambda u, f: bell(f, np.interp(u, t, 2700 + 1500 * o + 900 * s), 1.1), 512); return edges(norm(x * s * gusty(d, ("sc", k), 320, .8)), .01, .03)
def fwump(k):
    """Heavy cotton lands on a chest."""
    d = .6; t = T(d); f = flap(("fw", k), 1.7); y = norm(band(white(d, "fwa", k), 55, 240) * np.exp(-t / .055) * np.minimum(t / .003, 1)) * 1.1 + norm(band(white(d, "fwb", k), 300, 2600, 1) * np.exp(-t / .035) * np.minimum(t / .004, 1)) * .5; y[:len(f)] += .5 * f; return edges(norm(y), .0005, .2)
def grip(k):
    """A hand closes on the edge of the glass: skin, bone, the pane answering low."""
    r = R("grip", k); d = .7; t = T(d); y = np.zeros(len(t))
    for o, a in ((0, 1), (.018, .5), (.031, .4), (.05, .3)): i = int(o * SR); s = t[:len(t) - i]; y[i:] += a * norm(band(white(d, "ga", k, o), 130, 1100)[:len(s)] * np.exp(-s / .013))
    return edges(norm(norm(y) + .35 * norm(ring(np.sort(r.uniform(180, 1900, 12)), .06, r.uniform(.3, 1, 12), d, ("gr", k), .0012)) + .4 * norm(band(white(d, "gt", k), 60, 190) * np.exp(-t / .04))), .0004, .2)
def blip(k, up=True, f0=430):
    """A chat line arrives: one drop of water, up for an answer, down for a question."""
    t = T(.12); q = np.clip(t / .045, 0, 1); f = f0 * (1 + .85 * q ** 1.3) if up else f0 * (1.25 - .38 * q); return edges(norm(np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / .020) * np.minimum(t / .0015, 1) + .12 * norm(band(white(.12, "bl", k), 900, 5000) * np.exp(-t / .003))), .0006, .03)
def roll(d, k, n=26, lo=1900, hi=5200):
    """Digits running: dry little wheels, quick at first, slower as the number settles."""
    r = R("roll", k); tm = d * (1 - (1 - np.linspace(0, 1, n)) ** .55); return rain(tm, r.uniform(.5, 1, n) * np.linspace(.55, 1, n), d + .05, ("roll", k), lo, hi, (.0006, .0022), tone=.35, kinds=5)
def flutter(k):
    """One banknote turning over in the air: paper that bends, crackles and bends back."""
    r = R("flut", k); d = .136 * r.uniform(.6, 1.8); t = T(d + .02); e = np.sin(np.pi * np.clip(t / d, 0, 1) ** .7) ** 1.5; dens, c, hi = np.exp(r.uniform(np.log(250), np.log(750))), r.uniform(1900, 3100), r.uniform(2.4, 3.8); tm = scatter(d, lambda u: dens * np.interp(u, t, e), ("flut", k))
    return edges(norm(norm(rain(tm, np.exp(r.normal(-.5, .9, len(tm))), d + .02, ("flut", k), c * .6, c * 2.2, (.0002 * hi, .0009 * hi))) + .22 * norm(band(white(d + .02, "flb", k), c * .4, c * 1.5, 1) * e)), .001, .015)
def storm(d, k, n, turn, near=(.4, 2.2), beta=(1.6, 1.0)):
    """Banknotes in a whirl: each flutters a few times, all turning round the head. turn: angle at every sample."""
    r = R("storm", k); K = [flutter((k, j)) for j in range(24)]; o = np.zeros((int((d + .8) * SR), 2)); turn = np.concatenate([turn, np.full(len(o) - len(turn), turn[-1])])
    for i in range(n):
        u = d * r.beta(*beta); off, rr = r.uniform(0, 6.3), r.uniform(*near)
        for q in range(r.integers(1, 4)): j = int((u + q * r.uniform(.09, .17)) * SR); z = turn[min(j, len(turn) - 1)] + off; g = r.uniform(.3, 1) / (rr + .3) * (.7 if np.cos(z) < 0 else 1); a = (np.sin(z) + 1) * np.pi / 4; x = K[r.integers(24)]; x = x[:max(0, len(o) - j)]; o[j:j + len(x)] += (x * g)[:, None] * np.array([np.cos(a), np.sin(a)])
    return norm(o)
def deep(d, k, lo=28, hi=95): return norm(band(tilt(d, 5, "deep", k), lo, hi))
def quiet(x, a=.4, b=.4): return edges(x, a, b)

# ---- the film, scene by scene
def night():
    """The plain itself: dark wind, grass, a far cloud of glass that belongs to the eclipse."""
    for i, (a, z, w, gr, hl, h0) in enumerate(((0, 6, -15, -21, -23, (1, 30, 12, .69)), (6, CUTS["reel"], -24, -30, -26, (15, 32, 16, .47)), (CUTS["reel"], CUTS["bird"], -21, -25, -27, (10, 23, 10, .96)), (CUTS["bird"], CUTS["cash"], -18, -26, -26, (23, 22, 15, .42)), (CUTS["cash"], BEATS, -18, -23, -24, (17, 31, 10, .87)))):          # wind, grass and choir in dB; the choir's voices picked like the letters'
        d = beat(z - a) + .25; put(quiet(wind(d, lambda t: .46 + .13 * np.sin(2 * np.pi * .31 * t + i) + .07 * np.sin(2 * np.pi * .83 * t + 2 * i), i, .55), .15 if a else .5, .2), a, w, part="bed", s=scene(a)); put(quiet(np.stack([rustle(d, ("gr", i, c), 1100, 9000, 5, .55) for c in "LR"], 1), .3, .2), a, gr, part="bed", s=scene(a)); put(quiet(halo(d, ("ha", h0[0]), n=h0[2], q=h0[1], rate=h0[3], air=.1), .9 if a else 1.4, .25), a, hl, hall=-14, part="bed", s=scene(a))
def write(b, d, k, p0, p1, g=-17., light=-11., size=1., v=15): put(fizz(beat(d), k, p0, p1), b, g, hall=-26); put(bloom(k, size, v), b + d * .80, light, hall=-15, hills=-22)       # sparks draw a word from beat b, d beats long, then it fills with light
def vigil():
    s, x = hit(1.5, "open", .05, 42); put(s, 0, -8, part="sub"); put(band(x, None, 1500), 0, -13, hall=-5, hills=-12, part="hit")
    for i, (b, d) in enumerate(((.35, 1.5), (1.7, 1.6), (3.05, 1.5))): write(b, d, ("v", i), -.35, .35, -20, -13 + i, .8, (35, 50, 15)[i])
    d = beat(.75); h = creak(d, lambda t: 44 + 60 * t / d, (1250, 2300, 3500, 5200), .005, "lid", .2) * np.sin(np.pi * T(d) / d) ** .6; put(norm(h), 2.75, -21, -.12, hall=-18, hills=-22); put(plate("arm"), 2.7, -22, -.15, hills=-20); put(tick("lid"), 3.5, -19, -.12, hills=-18)
    put(bloom("screen", .7, 35), 3.5, -15, -.0, hall=-12)                                          # the screen lights his chest
    put(suck(beat(1.5), 1), 4.45, -5)
def boot():
    end = CUTS["reel"]; strike(hit(1.25, 1, .25), 6, -2, -6, -12, -20); put(chunk("on"), 6, -13, hall=-22); d = beat(end - 6); put(hum(d, curve(d, (0, .4), (beat(2), 1), (d - beat(1), .8), (d, .4)), 3, .8), 6, -36, part="bed")
    write(6.35, 2.55, "brahma", -.75, .75, -13, -5.5, 1.35); strike(hit(.8, 2, .1), 8.56, -8, -8, None, -10); put(tap("app"), 8.56, -12, .05, hall=-20)                       # the name burns as the app opens
    for i, b in enumerate((6.5, 6.75, 7.25, 7.5, 7.75, 8.25, 9, 9.5, 9.75)): put(tick(("key", i)), b, -17 - 2 * (i % 3), .25 * (-1) ** i, hall=-24)
    x = fizz(.55, "dust", -.6, .6, 380)[::-1]; put(x, 10.5, -23)
    P, r, sec = POPS["boot"], R("typing"), 140 / 60; [window(b, ("ag", i), (-.55, .55)[i % 2], -5, .85, src=0) for i, b in enumerate(P)]          # four windows, and in each its own work:
    [put(tick(("cut", k)), P[0] + k, -20 - k, -.55, hall=-20) for k in (1, 2, 3, 4, 5, 6)]; put(scratch(2.2, "hoodie"), P[1] + .05 * sec, -19, .55, hall=-24)                   # a film is cut on every beat, a hoodie is drawn,
    [put(key((1, j % 9)), P[2] + (.02 + j * .052 + r.uniform(-.012, .012)) * sec, r.uniform(-27, -21), -.55 + r.uniform(-.1, .1)) for j in range(25)]; put(blip("tests", True, 520), P[2] + 1.5 * sec, -19, -.55, hall=-12)                                  # code is typed,
    put(blip("ask", False, 330), P[3] + .07 * sec, -17, .5, hall=-14); put(blip("yes", True, 420), P[3] + .48 * sec, -14, .5, hall=-12); b = P[3] + 2; put(chunk("sale"), b, -1, .5, hall=-10, hills=-20); put(roll(.34, "sale", 12), b, -13, .5, hall=-20); strike(hit(.6, 4, .1), b, -9, -12, -14); push(b, -8, .12)          # and a sale comes in
    put(suck(beat(1.15), 2), end - 1.2, -4)
def note(b):
    """The old monitor pushes out a banknote: a small motor, paper, and as it falls to gold dust a breath of glitter."""
    put(printer(("till", b)), b - .32, -17, .5, hall=-20); put(flutter(("till", b)), b + .7, -23, .5, hall=-20); g = shimmer(1.1, ("dust", b), 2300, 11000, 70, .25, 6) * (np.minimum(T(1.1) / .12, 1) * np.exp(-T(1.1) / .32))[:, None] * np.array([.55, 1.]); put(g, b + .55, -25, hall=-14)
def moved(o):                                                 # the tools of a scene whose beats are written from another start
    late = lambda f, k=0: lambda *a, **q: f(*[x + o if n == k else x for n, x in enumerate(a)], **q); return late(put, 1), late(strike, 1), late(window), late(write), late(push)
def nightreel():
    """Nine films, each with a second of its own world in it, then the whale."""
    put, strike, window, write, push = moved(CUTS["reel"] - 16)
    strike(hit(1.15, 10, .2), 16, -3, -8, -12, -16)
    for i, (b, p, g, z) in enumerate(((16, .4, -3, .9), (16.08, -.6, -10, .7), (16.5, .3, -6, .7), (17, 0, 0, 1.5), (17.5, .15, -8, .6), (18, .1, -13, .5), (18.12, -.15, -14, .5))): window(b, ("nr", i), p, g, z)
    d = beat(8.4); fade = lambda x, a, z: quiet(x, .05, .5) * 1.
    put(quiet(shimmer(1.6, "stag", 1800, 9500, 60, .3, 5) * np.exp(-T(1.6) / .6)[:, None], .01, .4), 16.05, -17, .6, hall=-14); put(quiet(drops(1.5, "jelly", 34, 190, 800, .3), .01, .3), 16.75, -17, -.5, hall=-10, hills=None)
    s, x = thunder(1.7, "volcano"); put(x * np.exp(-T(1.7) / .6)[:, None] * np.array([.6, 1.1]), 16.3, -14, hills=-14); put(fire(2.4, "fire") * np.exp(-T(2.4) / 1.1), 16.1, -16, -.75, hall=-22); put(plunge("octo", .9), 16.02, -11, .4, hall=-18); put(flap("dress", 1.2), 16.55, -14, .3, hall=-18); put(sheet(.9, "gold", 6, 600), 16.55, -20, .3)
    put(band(whale(beat(1.9), "far", ((0, 165), (.22, 240), (.5, 330), (.81, 190))), None, 620), 17.05, -10, 0, hall=-3, hills=-10)                             # still behind the glass
    write(16.02, 2.25, "nightreel", -.8, .1, -18, -9, v=50)
    strike(hit(1.35, 11, .05, 40), 18.95, -4, -8, -10, -12); put(splash("out"), 18.9, -1, hall=-13, hills=-16); put(whale(beat(3.4), "near", ((0, 389), (.5, 309), (1.0, 365), (1.457, 586))), 19.0, -6, 0, hall=-3, hills=-8); push(18.95, -8, .5)
    d = beat(4.6); put(quiet(pour(d, "run") * curve(d, (0, .5), (.4, 1), (1.2, .7), (d, .35))[:, None], .1, .4), 19.1, -14, hall=-20, part="bed"); put(whale(beat(1.7), "again", ((0, 167), (.25, 354), (.5, 138), (.728, 256)), .05, .36, .34, 960, 1.08), 21.9, -13, .05, hall=-2, hills=-6)
    for b, v, who in BANK[1:]:
        if b < CUTS["okra"]: counter(b, -22); note(b)
    put(suck(beat(1.42), 3, 150, 6400, 2.6), 22.58, 2.5); put(np.tanh(1.5 * np.sin(2 * np.pi * np.cumsum(34 * (70 / 34) ** (T(beat(1.2)) / beat(1.2))) / SR)) * (T(beat(1.2)) / beat(1.2)) ** 2.4, 22.8, -9, part="sub")          # everything back into the laptop
def counter(b, g):
    """The old monitor: wheels run for half a beat, a relay closes."""
    put(roll(beat(.45), ("crt", b), 14), b, g, .55, hall=-26); put(norm(band(white(.06, "relay", b), 500, 6000) * np.exp(-T(.06) / .002)), b + .5, g + 4, .55, hall=-24)
def okra():
    put, strike, window, write, push = moved(CUTS["okra"] - 24)
    strike(hit(.9, 20, .1), 24, -7, -8, -12, -12); window(24.49, "easel", -.1, -4, 1.5); put(scratch(.74, "print"), 24.66, -15, np.linspace(-.35, .15, int(round(.74 * SR))), hall=-24)
    window(25, "koi", -.85, -6, 1.1); window(25.5, "moon", .85, -6, 1.1); put(quiet(rustle(2.2, "mist", 2600, 9000, 60, .9), .2, .9), 25, -27, -.7, hall=-18)
    put(rush("land", .2, 420, 1500), 26.5, -10, -.05, lead=.19); put(fwump(1), 26.5, 0, 0, part="hit", hall=-13, hills=-18); s, x = hit(.8, 21, 0, 44); put(s, 26.5, -7, part="sub"); push(26.5, -10, .2)          # the print is on the cloth
    write(25.1, 2.5, "okra", -.8, .0, -19, -10, v=35)
    d = beat(3.4); put(quiet(norm(shape(tilt(d, 3, "fog"), lambda t, f: bell(f, 240 + 160 * np.sin(np.pi * t / d), .9), 1024)), .8, .8), 28.6, -15, hall=-14, part="bed"); put(grip(1), 29.3, -5, -.25, part="hit", hall=-13, hills=-18); put(grip(2), 30.5, -4, .15, part="hit", hall=-13, hills=-18)          # his hands on the sill
    put(sheet(beat(1.9), "sleeve", 4.5, 520), 28.9, -21, np.linspace(-.3, .2, int(round(beat(1.9) * SR))), hall=-20); put(breath("out", 1.15, "hood"), 31, -9, 0, hall=-9, hills=-16); put(deep(beat(3.2), "loom", 30, 80) * np.sin(np.pi * T(beat(3.2)) / beat(3.2)) ** 1.5, 29.4, -11, part="sub")
    window(29.5, "orders", .35, -8, .8)
    for n in range(10): b = 29.5 + (.1 + .43 * n) * 140 / 60; put(tick(("sale", n)), b, -20, .35, hall=-22) if b < 33.8 else None
    for b, v, who in BANK[1:]:
        if CUTS["okra"] < b < CUTS["bird"]: note(b); counter(b, -24) if b not in (28.5, 31.5) else None
    put(suck(beat(1.1), 4), 32.87, -6, s="plain")
DOWN = (35, 39, 31), (53, 46, 45)                             # of the three filmed doves: the picture of a wingbeat in which the wings come down, and how long one beat is
def slow(k):                                                  # one beat of big wings, half as fast as life: a soft push of air with feathers in it
    x = wingbeat(k); n = len(x); y = np.interp(np.arange(0, n - 1, .52), np.arange(n), x); return edges(norm(norm(y) + .5 * norm(band(white(len(y) / SR, "slow", k), 70, 420) * np.sin(np.pi * np.linspace(0, 1, len(y))) ** 2)), .004, .05)
def queuebird():
    a = CUTS["bird"]; strike(hit(1.2, 30, .3), a, -2, -7, -12, -18); W = [slow(i) for i in range(16)]; A = ("Yes. Start now.", None, "Added. $1,160.", "Done. You're Pro.", "Done. Try now.", "20% off, for you."); sec = 140 / 60
    for k in range(6):
        b, s, g = POPS["bird"][k], (-.7, .7)[k % 2], (-9, -5, -5, -6, -7, -7)[k]; w = .36 + .05 * k; put(rush(("ch", k), .18), b, g - 4, np.linspace(0, s, int(round(.18 * SR))), lead=.165) if k else None; put(pane(("chat", k), .95), b, g + (0 if k else -4), s, part="hit", hall=-14, hills=-20); push(b, -11, .12)
        if A[k] is None: [put(tick(("team", n)), b + (.2 + .5143 * n + .08) * sec, -20, s, hall=-20) for n in range(6)]; continue                                   # new customers, one row after another
        put(blip(k, False, 330), b + .08 * sec, -19 - k, s, hall=-14); [put(key(("an", k, j % 5)), b + (w + j / 22) * sec, -31, s) for j in range(8)]; put(blip(9 + k, True, 400 + 14 * k), b + (w + len(A[k]) / 44 + .08) * sec, -15 - k, s, hall=-12)          # question, typing, answered
    write(a + .2, 2.2, "queuebird", -.45, .45, -20, -10, v=50)
    for k, (b, w, d, flip, p1, p2, big, dur) in enumerate(FLIGHTS):                       # the small birds: out of the glass, then wing by wing outwards and away
        x0, x1 = (-.7, .7)[w % 2], np.clip(p2[0] / 540 - 1, -1, 1); put(plunge(("dove", k), .28), b - .10, -19, x0, hall=-14); phase, L = DOWN[0][d], DOWN[1][d]
        for m in range(-4, 12):
            t = (phase - k * 17 + m * L) / FLAP
            if 0 < t < dur * 1.05: u = t / dur; near = 1 / (1 - u * (1 - .17 / big)) * .17; put(W[(5 * k + m) % 16], b + t / FPS * sec, -20 + 10 * min(near / 1.3, 1.25), x0 + (x1 - x0) * u ** 1.6, lead=.08, hall=-16, hills=-20, s="bird")
    put(plunge("hero", .9), HERO, -9, -.55, hall=-9, hills=-16); put(bloom("hero", 1.0, 35), HERO + .3, -13, hall=-10); f = np.array([q[0] for q in LAST]); size = np.array([q[3] for q in LAST]); x = np.array([q[1] for q in LAST]); L = DOWN[1][1]
    for m in range(-6, 2):                                    # the large one: slow strokes of big wings, nearer with every beat of them
        t = 452 + (DOWN[0][1] - 14.8 + m * L) / WIDE
        if f[0] + 1 < t < 453: z = float(np.exp(np.interp(t, f, np.log(size)))); y = W[(3 + 2 * m) % 16]; low = norm(band(white(len(y) / SR, "herolow", m), 45, 210) * np.sin(np.pi * np.linspace(0, 1, len(y))) ** 2); put(norm(y + .7 * low), beats(t), -13 + 9 * min(z, 1.3), np.interp(t, f, x) / 540 - 1, lead=.10, hall=-12, hills=-16, s="bird")
    d = beat(4.4); put(quiet(halo(d, "far wings", 300, 2400, 12, .3, 5., 9, .3) * (.2 + .8 * T(d) / d)[:, None], .6, .1), HERO, -17, hall=-12, part="bed")
    d = 1.0; t = T(d); x = np.stack([shape(white(d, "sweep", c) * .7 + white(d, "sweep") * .6, lambda t, f: bell(f, 210 + 900 * np.exp(-((t - .62) / .16) ** 2), .8) + .6 * bell(f, 120, 1.4), 1024) for c in "LR"], 1) * (np.exp(-((t - .62) / np.where(t < .62, .20, .13)) ** 2) * (.8 + .2 * np.sin(2 * np.pi * 7 * t)))[:, None]
    put(norm(x), 43.93, 0, lead=.62, hall=-18, s="bird"); put(norm(band(tilt(d, 4, "sweeplow"), 34, 110) * np.exp(-((t - .6) / .12) ** 2)), 43.93, -5, part="sub", lead=.62, s="bird"); [put(W[q], b, g, 0, lead=.08, hall=-15, s="bird") for q, b, g in ((9, 43.4, -8), (12, 43.8, -3))]          # at the end it sweeps over the lens and takes the scene with it
def cash():
    strike(hit(1.2, 40, .3), 44, -2, -8, -12, -16)
    d = .42; put(norm(band(white(d, "feed"), 2600, 9500)) * np.linspace(.3, 1, len(T(d))) * gusty(d, "feedg", 90, .9), 44.05, -27, .2, hall=-20)
    for n, b in enumerate(PRINT): put(printer(n % 12), b, -8 - .35 * min(n, 14), .25, hall=-18, s="cash"); put(flutter(("big", n)), b + .45, -16, np.clip(.30 + .02 * n, 0, .8), hall=-18, s="cash")          # the phone prints on the beat, faster and faster, and every note is drawn away
    for k, b in enumerate(POPS["cash"]): window(b, ("pay", k), -.45, -2 if k < 5 else -6, .8, src=.2); put(chunk(("pay", k)), b, -9, -.4, hall=-20); put(roll(beat(.55), ("bal", k), 22 if k < 5 else 34, *((1900, 5200) if k < 5 else (2200, 6400))), b - .55, -16 + .5 * k + (2.5 if k == 5 else 0), -.35, hall=-24)
    d = beat(6.7); t = T(d); turn = np.cumsum(np.full(len(t), 2 * np.pi * .34)) / SR - 2.4; put(quiet(storm(d - .1, "ring", 130, turn, (.8, 2.8), (2.0, 1.0)), .1, .3), 45.3, -6, hall=-15, hills=-20, part="bed")
    strike(hit(1.5, 41, .35), 50.5, 0, -6, -9, -18); put(chunk("million"), 50.5, -7, 0, hall=-14); put(bloom("gold", 1.2), 50.5, -4, hall=-10, hills=-16)
def end():
    """The money whirls and snaps into the mark. After that only the night."""
    put(plate("sink", 1.2), 52.4, -14, .4, hall=-20); put(plate("sink2", 1.2), 53.3, -17, .35, hall=-20); d = beat(LOCK - 52); t = T(d); p = t / d; turn = np.cumsum(2 * np.pi * (.34 + 1.9 * p ** 3)) / SR
    put(storm(d - .12, "whirl", 330, turn, (.35, 1.8), (1.8, 1.0))[:len(t)] * (.45 + .65 * p ** 1.5)[:, None], 52, -2, hall=-17, part="bed"); a = (np.sin(turn) * .85 + 1) * np.pi / 4; x = np.stack([shape(tilt(d, 3, "wh") * .6 + tilt(d, 3, "wh", q) * .8, lambda t, f: 1 / (1 + (f / (420 + 5200 * (t / d) ** 2)) ** 2) / (1 + (120 / f) ** 2)) for q in "LR"], 1); put(norm(x) * (np.exp(4.4 * (p - 1)))[:, None] * np.stack([np.cos(a), np.sin(a)], 1) * 2 ** .5, 52, -5, part="bed")
    put(suck(beat(2.2), 6, 170, 6800, 2.8), LOCK, 1.5, lead=beat(2.2)); ph = 2 * np.pi * np.cumsum(32 * (66 / 32) ** p) / SR; put(np.tanh(1.5 * np.sin(ph)) * p ** 3.4, 52, -8, part="sub")
    s, x = hit(2.6, 50, .18, 40); put(s, LOCK, 0, part="sub"); put(x, LOCK, 2, hall=-3, hills=-7, part="hit"); put(bloom("mark", 1.9), LOCK, 0, hall=-7, hills=-12); push(LOCK, -26, .5)
    put(fizz(beat(2.3), "name", -.6, .6), 55.4, -17, hall=-22); put(bloom("name", 1.1, 50), 57.6, -10, hall=-13)
    window(LINK, "link", 0, -2, 1.0, src=.1); [put(key(("url", j % 11)), LINK + (.10 + j / 80) * 140 / 60, -15 - 2 * (j % 3), -.5 + j / 27, hall=-22) for j in range(8, 27, 3)]; put(tap("enter"), 58, -10, .4, hall=-14)

# ---- the master
GATE = [(6, .16, -40), (CUTS["reel"], .16, -40), (CUTS["okra"], .12, -30), (CUTS["bird"], .16, -40), (44, .16, -40), (20.95, .08, -14), (28.5, .07, -12), (50.5, .12, -20), (LOCK, .16, -50)]         # everything holds its breath for an instant before a blow
RIDE = [(0, 0), (4, 0), (6, 0), (10, -1), (14.5, -1), (18, 0), (20, 0), (21, 1), (23.5, -1.5), (26, 0), (28.6, 0), (29, 4), (30.4, 4), (31.2, 0), (35, 0), (36, 0), (39, 0), (43.8, 0), (44, 0), (50, 0), (52, -1), (56.9, 1), (57.1, 1), (59.4, 0), (61.5, 0), (BEATS, -8)]
def vacuum(x, a, z, fast=1.8):
    """The last instant before the windows are gone: the whole mix runs faster and folds into the laptop."""
    i, j = int(beat(a) * SR), int(beat(z) * SR); u = np.linspace(0, 1, j - i); pos = i + np.cumsum(1 + (fast - 1) * u ** 2); y = np.stack([np.interp(pos, np.arange(i, i + 2 * (j - i)), x[i:i + 2 * (j - i), c]) for c in (0, 1)], 1); m = y.mean(1, keepdims=True); x = x.copy(); x[i:j] = m + (y - m) * (1 - .8 * u[:, None] ** 2); return x
def master(target=-15., ceil=-1.8):
    H, G = rooms(); mix = np.zeros((N, 2)); t = np.arange(N) / SR; dk = ducking(); g = np.zeros(N)
    for b, w, depth in GATE: a, z = beat(b - w), beat(b); g = np.minimum(g, np.where((t > a) & (t < z), depth * (.5 - .5 * np.cos(np.pi * np.clip((t - a) / .03, 0, 1))) * np.clip((z - .0004 - t) / .0006, 0, 1), 0))
    for s, (a, z) in SCENES.items():
        S = {k: v.astype(float) for k, v in bus[s].items()}; hall, hills = (np.stack([fftconvolve(S[k][:, c], I[:, c])[:len(S[k])] for c in (0, 1)], 1) for k, I in (("hall", H), ("hills", G))); S["bed"][:N] *= dk[:, None]; x = S["dry"] + S["hit"] * 1.3 + S["bed"] + .62 * S["sub"] + hall + hills
        if s == "plain": x = vacuum(x, CUTS["okra"] - .4, CUTS["okra"])
        out = np.where(t < beat(z), 1, np.exp(-np.maximum(t - beat(z), 0) / .09) * .5); mix += x[:N] * (np.clip((t - beat(a)) / .0003 + 1, 0, 1) * (out if z < BEATS else 1))[:, None]          # a scene leaves a short tail in the next one
    mix *= (db(g) * db(np.interp(t, [beat(b) for b, _ in RIDE], [v for _, v in RIDE])))[:, None]; mix = band(mix, 32, None, 3); mix = biquad(biquad(biquad(mix, "low", 65, -2.5), "high", 7500, -.5), "peak", 260, -1.5, .8)
    mix[:480] *= np.linspace(0, 1, 480)[:, None]; n = int(.25 * SR); mix[-n:] *= np.cos(np.linspace(0, np.pi / 2, n))[:, None] ** 2; mix = mix / np.abs(mix).max(); g = 6.
    for _ in range(7): y = limit(glue(mix * db(g), -14, 1.7), ceil); e = target - lufs(y); g += e * 1.15
    print(f"   gain {g:.2f} dB, off by {e:.2f}"); return y
SCORE = (night, vigil, boot, nightreel, okra, queuebird, cash, end)
def play(i):
    """One part of the score on its own: what it adds to which bus, and when the beds step back."""
    SCORE[i](); return SCORE[i].__name__, {(s, p): v for s, q in bus.items() for p, v in q.items() if v.any()}, DUCKS
if __name__ == "__main__":
    import time, multiprocessing as mp; t0 = time.time()
    with mp.get_context("spawn").Pool(len(SCORE), maxtasksperchild=1) as pool:
        for n, parts, ducks in pool.imap_unordered(play, range(len(SCORE)), chunksize=1):
            for (s, p), v in parts.items(): bus[s][p] += v
            DUCKS.extend(ducks); print(f"{n:10s}{time.time() - t0:5.1f} s", flush=True)
    x = master(); save("film.wav", x); print(f"   {lufs(x):.2f} LUFS, true peak {truepeak(x):.2f} dBTP, {len(x) / SR:.4f} s long, {time.time() - t0:.1f} s", flush=True)
