"""Instruments and mixing desk of the film's sound. Everything is synthesised from noise and damped modes: no samples, no melody (a song comes on top).

Struck things are damped modes (ring, metal) or short blows of noise, rubbed things are stick-slip pulses (slip), sand, sparks and water are rains of tiny impacts (rain),
grass, cloth, wings, wind and breath are air whose colour follows its own strength (gusty, shape), moving things travel past two ears with real delay (fly)."""
import os, sys, wave, zlib, numpy as np
from scipy.signal import butter, sosfilt, lfilter, fftconvolve, resample_poly
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clock import beat, FRAMES, FPS, CUTS, BEATS
SR = 48000; N = round(FRAMES / FPS * SR); OUT = os.path.join(os.environ.get("PROMO_WORK", "/tmp"), "film/night/audio")
DUCKS = []                                                    # moments when the beds step back, filled by push()

# ---- tools
def T(d): return np.arange(int(round(d * SR))) / SR
def R(*k): return np.random.default_rng(zlib.crc32(repr(k).encode()))            # every sound has its own dice: change one, the rest stay put
def white(d, *k): return R("white", *k).standard_normal(int(round(d * SR)))
def norm(x, p=1.0): return x * p / (np.abs(x).max() + 1e-12)
def db(g): return 10 ** (np.asarray(g, float) / 20)
def band(x, lo=None, hi=None, o=2):
    kind, fc = ("band", [lo, hi]) if lo and hi else ("high", lo) if lo else ("low", hi)
    return sosfilt(butter(o, np.array(fc) / (SR / 2), kind, output="sos"), x, axis=0)
def edges(x, a=.002, b=.01):
    x = np.array(x, float); n, m = int(a * SR), int(b * SR); s = (-1,) + (1,) * (x.ndim - 1)
    x[:n] *= np.sin(np.linspace(0, np.pi / 2, n)).reshape(s) ** 2; x[len(x) - m:] *= np.cos(np.linspace(0, np.pi / 2, m)).reshape(s) ** 2; return x
def curve(d, *pts):
    """Smooth automation through (seconds, value) points."""
    t = T(d); p = np.array(pts, float); y = np.interp(t, p[:, 0], p[:, 1]); w = np.hanning(min(1441, len(t) // 4 * 2 + 1)); w /= w.sum()
    return np.convolve(np.pad(y, len(w) // 2, mode="edge"), w, "valid")[:len(t)]
def shape(x, G, w=1024):
    """Filter that moves: G(seconds, hertz) is its gain."""
    h, n = w // 4, len(x); win = np.hanning(w + 1)[:-1]; p = np.pad(x, (w, 2 * w)); F = np.lib.stride_tricks.sliding_window_view(p, w)[::h] * win
    t = np.clip((np.arange(len(F)) * h - w / 2) / SR, 0, n / SR)[:, None]; f = np.fft.rfftfreq(w, 1 / SR)[None] + 1
    Y = np.fft.irfft(np.fft.rfft(F) * G(t, f), w) * win / 1.5; y = np.zeros(len(p) + w)
    for q in range(4): k = Y[q::4].ravel(); y[q * h:q * h + len(k)] += k
    return y[w:w + n]
def bell(f, c, q): return np.exp(-(np.log(f / c) * q) ** 2)                      # one soft resonance on a log axis
def tilt(d, slope, *k):
    """Noise whose level falls `slope` dB per octave above 60 Hz."""
    X = np.fft.rfft(white(d, *k)); f = np.fft.rfftfreq(int(round(d * SR)), 1 / SR); return np.fft.irfft(X * (np.maximum(f, 60) / 60) ** (-slope / 6.02) * (f > 18), int(round(d * SR)))
def ring(f, tau, a, d, k, touch=.0003, tune=.0):
    """A struck body: damped modes. `touch` is the contact time, a long one is a soft blow."""
    t, r, y = T(d), R("ring", k), 0
    for fi, ti, ai in zip(f, np.broadcast_to(tau, len(f)), np.broadcast_to(a, len(f))):
        fi = fi * (1 + tune * r.normal())
        if fi < SR * .46: y = y + ai / (1 + (fi * touch * 2.2) ** 2) * np.exp(-t / ti) * np.sin(2 * np.pi * fi * t + r.uniform(0, .5) * (t > 0))
    return y * np.minimum(t / .00008, 1)
def metal(k, lo, hi, n, tau, d, touch=.00006, slope=.55):
    """Sheet steel: a crowd of modes, so it clanks and never sings a note."""
    r = R("metal", k); f = lo + (hi - lo) * np.sort(r.random(n)) ** 1.25; return norm(ring(f, tau * (f / lo) ** -slope * np.exp(np.minimum(r.normal(0, .4, n), .35)), np.exp(r.normal(0, .5, n)), d, ("m", k), touch))
def slip(d, rate, jit, k):
    """Times at which a rubbed joint lets go: rate(t) per second with jitter."""
    t = T(d); r = R("slip", k); ph = np.cumsum(np.broadcast_to(rate(t), t.shape)) / SR; m = np.arange(1, int(ph[-1]))
    return np.clip(np.interp(m + jit * r.normal(size=len(m)), ph, t), 0, d - .001)
def scatter(d, rate, k, total=None):
    """Random times whose density follows rate(t)."""
    t = T(d); c = np.cumsum(np.broadcast_to(rate(t), t.shape)) / SR; r = R("scatter", k); n = total or r.poisson(c[-1])
    return np.sort(np.interp(r.uniform(0, c[-1], n), c, t))
def rain(times, amps, d, k, lo=2000, hi=9000, tau=(.0004, .003), tone=0., kinds=14, pan=None, o=2):
    """Thousands of tiny impacts. A few kinds of grain, each convolved with its own hits. With pan (one per hit) the result is stereo."""
    n, r = int(round(d * SR)), R("rain", k); times, amps = np.asarray(times, float), np.broadcast_to(np.asarray(amps, float), len(times)); out = np.zeros((n, 2)); which = r.integers(0, kinds, len(times))
    side = np.zeros(len(times)) if pan is None else np.asarray(pan, float); L, Q = np.cos((side + 1) * np.pi / 4) * 2 ** .5, np.sin((side + 1) * np.pi / 4) * 2 ** .5
    for j in range(kinds):
        m = (which == j) & (times < d - .0005); i = (times[m] * SR).astype(int)
        ta, fc = np.exp(r.uniform(*np.log(tau))), np.exp(r.uniform(np.log(lo), np.log(hi))); g = T(ta * 7 + .002)
        ker = (r.standard_normal(len(g)) * (1 - tone) + tone * 1.6 * np.sin(2 * np.pi * fc * g)) * np.exp(-g / ta) * np.minimum(g / .00006, 1)
        ker = norm(band(ker, max(fc * .55, 60), min(fc * 1.8, 21000), o))
        for c, s in ((0, L), (1, Q)): imp = np.zeros(n); np.add.at(imp, i, amps[m] * s[m]); out[:, c] += fftconvolve(imp, ker)[:n]
    return out if pan is not None else out[:, 0]
def fly(x, path, ref=1.5, ear=.055, dull=.8, c=343.):
    """Carry mono x along path(t) -> metres right, ahead, up. Two ears, real travel time (Doppler, stronger with a slow c), 1/r loudness, a duller tone behind the head and far away."""
    t = T(len(x) / SR); X, Y, Z = (np.broadcast_to(v, t.shape) for v in path(t)); r0 = np.sqrt(X ** 2 + Y ** 2 + Z ** 2); out = []
    soft = band(x, None, 1900, 1); b = np.clip(dull * (.5 - .5 * Y / r0) * (r0 / (r0 + .6)) + np.clip(r0 / 90, 0, .7), 0, .92); x = x * (1 - b) + soft * b
    for s in (-1, 1):
        r = np.sqrt((X - s * ear) ** 2 + Y ** 2 + Z ** 2); out.append(np.interp(t - (r - r0.min()) / c, t, x, 0, 0) * ref / np.maximum(r, .35) * np.sqrt(np.clip(.5 + .47 * s * X / r0, .02, 1)) * 1.4)
    return np.stack(out, 1)
def gusty(d, k, rate=30., spread=.6):
    """A random envelope: things that rub or crackle swell and thin like this."""
    e = band(white(d + .2, "gusty", k), None, rate)[int(.1 * SR):][:len(T(d))]; return np.exp(spread * e / e.std())
def rustle(d, k, lo=1300, hi=12500, grain=40., spread=.8, n=7):
    """Dry blades rubbing: bands of noise, each crackling on its own, so it never sounds like a hiss."""
    f = np.geomspace(lo, hi, n + 1); return norm(sum(band(white(d, "ru", k, i), f[i], f[i + 1]) * gusty(d, (k, i), grain * 1.35 ** i, spread) * (1 - .06 * i) for i in range(n)))

# ---- the desk: scenes, so that a cut is a cut; parts: dry, hit, bed (steps back when something hits), sub; echo sends: hall, hills
SCENES = {"vigil": (0, 6), "boot": (6, CUTS["reel"]), "plain": (CUTS["reel"], CUTS["bird"]), "bird": (CUTS["bird"], CUTS["cash"]), "cash": (CUTS["cash"], BEATS)}
bus = {s: {p: np.zeros((N + SR * 5, 2), np.float32) for p in ("dry", "hit", "bed", "sub", "hall", "hills")} for s in SCENES}
def scene(b): return next(s for s, (a, z) in SCENES.items() if a <= b < z)
def put(x, b, g=0., pan=0., hall=None, hills=None, part="dry", lead=0., s=None):
    """x at beat b, g dB, pan -1..1 (or one value per sample), lead seconds early; hall and hills are echo sends in dB."""
    s = s or scene(b); i = int(round((beat(b) - lead) * SR)); x = np.asarray(x, float)
    if i < 0: x, i, pan = x[-i:], 0, pan[-i:] if np.ndim(pan) else pan
    if x.ndim == 1: a = (np.clip(np.asarray(pan), -1, 1) + 1) * np.pi / 4; x = np.stack([x * np.cos(a), x * np.sin(a)], 1) * 2 ** .5
    x = (x * db(g))[:N + SR * 5 - i]; S = bus[s]; S[part][i:i + len(x)] += x
    for k, v in (("hall", hall), ("hills", hills)):
        if v is not None: S[k][i:i + len(x)] += x * db(v)
def strike(h, b, g, hall=-12, hills=None, duck=-12., rel=.16, sub=0., pan=0.): put(h[0], b, g + sub, part="sub"); put(h[1], b, g, pan, part="hit", hall=hall, hills=hills); push(b, duck, rel)
def save(name, x):
    os.makedirs(OUT, exist_ok=True); q = R("dither", name); x = np.round(np.clip(x, -1, 1) * 8388607 + q.uniform(-.5, .5, x.shape) + q.uniform(-.5, .5, x.shape)).astype("<i4")
    with wave.open(os.path.join(OUT, name), "wb") as w: w.setnchannels(2); w.setsampwidth(3); w.setframerate(SR); w.writeframes(x.reshape(-1, 1).view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
def push(b, depth=-12., rel=.14): DUCKS.append((beat(b), depth, rel))              # everything in "bed" steps back for this moment

# ---- instruments
def key(k):
    """One key of an old terminal: a dry click, the cap landing on its plate, the lighter click as it comes back up."""
    r = R("key", k); d = .13; t = T(d); q = r.uniform(.85, 1.2); up = np.maximum(t - r.uniform(.060, .078), 0)
    return edges(norm(norm(band(white(d, "ka", k), 1200 * q, 6000 * q) * np.exp(-t / .004)) + norm(band(white(d, "kb", k), 2500, 11000) * np.exp(-t / .0012)) + .22 * norm(band(white(d, "kd", k), 240, 800) * np.exp(-t / .006)) + .35 * norm(band(white(d, "kc", k), 1200, 8000) * np.exp(-up / .002) * (up > 0))), .0001, .02)
def chunk(k):
    """The heavy half of an old machine: a latch, a drawer running on steel, the stop."""
    d = .5; t = T(d); out = np.zeros(len(t))
    for o, a, tau in ((0, 1, .010), (.021, .5, .006), (.058, .75, .013)): i = int(o * SR); n = len(t) - i; s = t[:n]; out[i:] += a * (norm(band(white(d, "ch", k, o), 160, 900)[:n] * np.exp(-s / (tau * 1.6))) + .8 * norm(band(white(d, "cj", k, o), 900, 9000)[:n] * np.exp(-s / (tau * .4))) + .4 * metal(("cm", k, o), 700, 10000, 60, .026, d, .00006, .4)[:n])
    return edges(norm(out + .22 * norm(band(white(d, "roll", k), 700, 5000)) * gusty(d, ("cg", k), 60, .6) * (t > .004) * (t < .058)), .0002, .1)
def hit(size=1., k=0, iron=.3, f0=46):
    """Trailer hit -> (sub, body). A pitch drop to 46 Hz under a double blow: concrete, chest, crack, sheet steel, and rubble in a big space. No drum skin, so no note."""
    d = 2.6; t = T(d); r = R("hit", k); ph = 2 * np.pi * np.cumsum(f0 * (1 + 3.2 * np.exp(-t / .018) + .6 * np.exp(-t / .08))) / SR; sub = np.tanh(1.9 * np.sin(ph)) * np.exp(-t / (.150 * size)) * np.minimum(t / .001, 1); y = np.zeros(len(t))
    for j, (o, a) in enumerate(((0, 1), (.0085, .55), (.027, .4))):
        i = int(o * SR); n = len(t) - i; s = t[:n]; w = lambda *q: white(d, "hit", k, j, *q)[:n]
        y[i:] += a * (norm(band(w(1), 75, 330) * np.exp(-s / (.050 * size))) * 1.1 + norm(band(w(2), 300, 1300) * (np.exp(-s / (.022 * size)))) * .8 + norm(band(w(3), 1100, 9000) * np.exp(-s / .0055)) * .8)
    rub = norm(band(white(d, "rub", k), 160, 2600, 1)) * np.exp(-t / (.17 * size)) * np.minimum(t / .02, 1) * gusty(d, ("hr", k), 34, .45); return edges(sub, .0003, .2), edges(norm(np.tanh(2.0 * norm(norm(y) + .20 * rub + metal(("hit", k), 420, 10500, 180, .22 * size, d, .00008, .7) * iron * .8))), .0002, .2)
def tap(k=0):
    """A steel fingertip on a laptop's glass: a hard click, glass that rings for a hundredth of a second, the hollow case under it, a second tiny contact."""
    d = .4; t = T(d); x = norm(band(white(d, "tap", k), 2400, 15000) * np.exp(-t / .0008)) + .75 * norm(band(white(d, "tapb", k), 240, 1100) * np.exp(-t / .0075)) + .55 * metal(("tg", k), 1500, 12000, 40, .014, d, .00005, .5) + .35 * norm(band(white(d, "tapc", k), 90, 260) * np.exp(-t / .016)) + .32 * metal(("tip", k), 3100, 14000, 9, .022, d, .00004, .6)
    j = int(.031 * SR); y = x.copy(); y[j:] += x[:-j] * .22; return edges(norm(y), .0001, .05)
def creak(d, rate, modes, tau, k, jit=.3):
    """Stick-slip: something under load gives way in uneven jerks, each a dry crack through its own body."""
    r = R("creak", k); t = T(d); tm = slip(d, lambda u: rate(u) * gusty(d, ("cr", k), 6, .5), jit, k); imp = np.zeros(len(t)); np.add.at(imp, (tm * SR).astype(int), np.exp(r.normal(0, .6, len(tm)))); g = T(.1)
    ker = norm(sum(np.exp(-g / tau) * np.sin(2 * np.pi * f * g + r.uniform(0, 6)) for f in modes)) + .6 * norm(band(white(.1, "crn", k), 1200, 9000) * np.exp(-g / .0015)); return norm(fftconvolve(imp, ker)[:len(t)])
def plate(k, big=1.):
    """Dished armour knocks and chatters on its straps: many small dry contacts, dense modes that die at once."""
    r = R("plate", k); d = .8; t = T(d); lo = r.uniform(650, 1000) / big; y = np.zeros(len(t)); o = np.concatenate([[0], np.sort(r.uniform(.008, .16, 6)), [r.uniform(.2, .3)]]); a = np.concatenate([[1], r.uniform(.15, .6, 6) * np.exp(-o[1:7] / .12), [.22]])
    for j, (u, g) in enumerate(zip(o, a)): i = int(u * SR); x = metal(("pl", k, j), lo * r.uniform(.95, 1.3), 13500, 70, .034 * big, d, .00004, .35) + .7 * norm(band(white(d, "pk", k, j), 1600, 13000) * np.exp(-t / .0022)) + .35 * norm(band(white(d, "pb", k, j), 260, 900) * np.exp(-t / .009)); y[i:] += g * x[:len(t) - i]
    s = norm(band(white(d, "scrape", k), 2600, 11000)) * np.exp(-((t - .09) / .06) ** 2) * gusty(d, ("ps", k), 70, .8); return edges(norm(norm(y) + .10 * s), .0001, .1)
def wind(d, gust, k, bright=1.):
    """Open-air wind: a broad dark roar that breathes, wider and brighter with the speed. No whistles: a steady note is what gives a synthetic wind away."""
    g = gust(T(d)); gi = lambda t: np.interp(t, T(d), g); a = gusty(d, ("wa", k), 1.5, .3); out = []
    for c in "LR":
        w = tilt(d, 4.6, "wind", k) * .5 + tilt(d, 4.6, "wind", k, c) * .85; out.append(shape(w, lambda t, f: gi(t) ** 1.2 / (1 + (f / (900 + 7000 * gi(t) * bright)) ** 2) * (1 + .15 * (bell(f, 480 + 60 * np.sin(1.7 * t), 5) + bell(f, 850 + 120 * np.sin(1.1 * t + 1), 5))), 4096) * a)
    return norm(np.stack(out, 1))
def shards(k, n=70, d=1.1, a=.02, tau=.11):
    """Thick tube glass let go: a burst, then splinters skittering, each a few short high modes. Stereo."""
    r = R("shards", k); t = T(.09); y = np.zeros((int(d * SR), 2)); tm = np.minimum(a + r.exponential(tau, n), d - .1); tm[:n // 4] = a + r.uniform(0, .012, n // 4)
    for u in tm: f = np.exp(r.uniform(np.log(2300), np.log(12500))) * np.array([1, r.uniform(1.3, 1.7), r.uniform(1.9, 2.6)]); g = sum(np.sin(2 * np.pi * q * t + r.uniform(0, 6)) * np.exp(-t / (r.uniform(.003, .016) * 4000 / q)) * w for q, w in zip(f, (1, .7, .45)) if q < 21000) + .8 * r.standard_normal(len(t)) * np.exp(-t / .0007); i = int(u * SR); p = (r.uniform(-.9, .9) + 1) * np.pi / 4; y[i:i + len(t)] += (g * r.uniform(.2, 1) ** 1.5 * np.exp(-(u - a) / .16))[:, None] * np.array([np.cos(p), np.sin(p)])
    return norm(norm(y) + .5 * norm(np.stack([band(white(d, "shn", k, c), 2500, 13000) for c in "LR"], 1) * (np.exp(-np.maximum(T(d) - a, 0) / .012) * (T(d) >= a))[:, None]))
def sheet(d, k, rate=5.5, c=700):
    """Cotton held by the hem in a strong wind: dark air pushed about in lumps, the cloth cracking only on the biggest."""
    e = np.abs(band(white(d + .2, "shl", k), rate * .5, rate * 2.2))[int(.1 * SR):][:len(T(d))]; e = (e / e.max()) ** 1.6; i = lambda t: np.interp(t, T(d), e)
    return edges(norm(shape(white(d, "shw", k), lambda t, f: (.04 + i(t)) * (bell(f, c * (.6 + .9 * i(t)), .8) + 3 * bell(f, 170, 1.3)) / (1 + (f / 8000) ** 4), 512) * gusty(d, ("shg", k), 55, .35)), .03, .05)
def swish(k):
    """One clump of long grass whipping by: blades slapping, a breath of air inside it, a soft push."""
    d = .36; t = T(d); e = np.exp(-((t - .18) / .052) ** 2); return norm(rustle(d, ("sw", k), 1200, 11000, 90, .9) * e + .30 * norm(band(white(d, "swn", k), 420, 1900)) * e ** 1.5 + .35 * norm(band(white(d, "swl", k), 80, 380)) * e) * np.sin(np.pi * t / d) ** .5
def suck(d, k, f0=180, f1=5200, power=3.):
    """A pull: a big sheet of steel and a room full of air played backwards. It climbs, swells and closes from wide to a point."""
    t = T(d); p = t / d; o = []; r = R("suck", k); m = 260; f = np.exp(r.uniform(np.log(260), np.log(11000), m))
    for c in "LR": o.append(shape(white(d, "suck", k) * .5 + white(d, "suck", k, c) * .87, lambda t, f: bell(f, f0 * (f1 / f0) ** (t / d) ** 1.4, .8) + .5 * bell(f, 90 + 260 * (t / d) ** 2, 1.3), 1024) * gusty(d, ("sk", k, c), 18, .22))
    back = norm(sum(np.sin(2 * np.pi * q * t + a) * np.exp((t - d) / (.28 * (900 / q) ** .35)) for q, a in zip(f, r.uniform(0, 6.3, m)))); x = norm(np.stack(o, 1)); mid = x.mean(1, keepdims=True); x = mid + (x - mid) * (1.25 - 1.1 * p[:, None] ** 2); return norm(norm(x * (p ** power)[:, None]) + (.38 * back * np.minimum(p * 4, 1))[:, None])
def hum(d, level, k, bright=1.):
    """Mains hum: 60 Hz and its harmonics, slowly beating, with a flyback whine at 15.7 kHz."""
    t = T(d); r = R("hum", k); x = sum(np.sin(2 * np.pi * 60 * m * t + r.uniform(0, 6)) * (1.0 if m % 2 == 0 else .45) * m ** (-1.35 + .35 * bright) * (1 + .25 * np.sin(2 * np.pi * r.uniform(.4, 2.5) * t + m)) for m in range(1, 26))
    return (norm(x) + .035 * np.sin(2 * np.pi * 15734 * t) + .02 * band(white(d, "hm", k), 2500, 9000)) * level
def breath(kind, d, k=0):
    """Breath through the mouth inside a steel helm: turbulent air in four broad formants, and the wall a hand's width away."""
    inh = kind == "in"; t = T(d); p = t / d; e = np.sin(np.pi * p ** 1.3) ** 1.2 if inh else np.sin(np.pi * p ** .55) ** 1.2 * (1 - .3 * p); c = np.array([600, 1400, 2600, 4200]) * (1.35 if inh else 1)
    x = shape(tilt(d, 1, "br", kind, k), lambda t, f: (sum(a * bell(f, q * (1 + (.15 if inh else -.12) * t / d), 2) for q, a in zip(c, (.8, 1, .8, .5))) + .1) / (1 + (f / 9000) ** 4), 1024) * e * gusty(d, ("bg", kind, k), 14, .1); y = x.copy()
    for ms, a in ((.62, .5), (1.13, -.35), (1.71, .3), (2.9, -.2), (4.3, .13)): j = int(ms * SR / 1000); y[j:] += band(x, None, 4500, 1)[:-j] * a
    return edges(norm(y), .03, .06)
def tick(k):
    """The tip of a steel finger settling on a key or on the desk: hard, dry, and gone."""
    r = R("tick", k); d = .12; t = T(d); q = r.uniform(.8, 1.25); x = norm(band(white(d, "ta", k), 2200 * q, 12000) * np.exp(-t / .0009)) + .7 * norm(band(white(d, "tb", k), 320 * q, 1500) * np.exp(-t / .0045)) + .45 * metal(("tk", k), 2600 * q, 13000, 22, .007, d, .00003, .5); j = int(r.uniform(.012, .022) * SR); x[j:] += .3 * x[:-j].copy()
    return edges(norm(x), .0001, .02)
def flap(k, weight=1.):
    """Heavy cotton thrown open by the wind: a pocket of air fills, softly at both ends, and two smaller ones run out along the hem."""
    r = R("flap", k); d = .3; t = T(d); x = np.zeros(len(t))
    for o, a in ((0, 1), (r.uniform(.05, .08), .55), (r.uniform(.11, .16), .3)):
        i = int(o * SR); s = t[:len(t) - i]; n = len(s) / SR; e = np.sin(np.pi * np.clip(s / (.075 * weight), 0, 1) ** .6) ** 1.5
        x[i:] += a * e * (norm(band(white(n, "fa", k, a), 90, 420)) + 1.2 * norm(band(white(n, "fb", k, a), 450, 3200, 1)) * e + .16 * norm(band(white(n, "fc", k, a), 2500, 9000, 1)) * gusty(n, ("fg", k, a), 120, .6) * e ** 2)
    return edges(norm(x), .002, .06)
def wingbeat(k):
    """One stroke of a white bird: air shoved down, soft at both ends and darkest at first, feathers rattling on the way, a thin upstroke."""
    r = R("wing", k); d = .17; t = T(d); L = r.uniform(.070, .095); c = r.uniform(420, 900); e = np.sin(np.pi * np.clip(t / L, 0, 1) ** .62) ** 1.6 + .16 * np.sin(np.pi * np.clip((t - L) / .06, 0, 1)) ** 2; i = lambda u: np.interp(u, t, e)
    return edges(norm(shape(white(d, "wg", k), lambda t, f: i(t) * (bell(f, c * (.6 + .9 * i(t)), .8) + 1.5 * bell(f, 180, 1.3) + .14 * bell(f, 4200, 1.2)) / (1 + (f / 8000) ** 4), 512) * gusty(d, ("wf", k), 90, .4)), .002, .02)
def snap(k):
    """A new banknote flicked: a stiff crack, then the paper chattering."""
    r = R("snap", k); d = .09; t = T(d); x = norm(band(white(d, "sn", k), 1500 * r.uniform(.8, 1.3), 9500) * np.exp(-t / .0024) * np.minimum(t / .0003, 1)) + .35 * norm(band(white(d, "sp", k), 380, 1300) * np.exp(-t / .006))
    for u in .004 + np.sort(r.exponential(.014, 7)):
        i = int(u * SR); n = len(t) - i
        if n > 200: x[i:] += r.uniform(.15, .6) * np.exp(-u / .03) * norm(band(white(d, "sq", k, u), 1800, 10500)[:n] * np.exp(-t[:n] / r.uniform(.0008, .003)))
    return edges(norm(x), .0001, .02)
def printer(k):
    """A note is printed and flicked: the stepper's rising chirp in a small plastic case, then paper."""
    d = .2; t = T(d); tm = slip(.062, lambda t: 820 * (2.5) ** (t / .062), .03, ("pr", k)); imp = np.zeros(len(t)); np.add.at(imp, (tm * SR).astype(int), 1.); x = norm(fftconvolve(imp, ring([1870, 3080, 4650, 7100], [.004, .003, .0022, .0014], [1, .9, .6, .4], .05, "prb", .00005))[:len(t)]) * np.clip((.066 - t) / .01, 0, 1)
    x = x + .3 * norm(band(white(d, "ph", k), 4200, 11000)) * (t < .066); s = snap(("p", k)); i = int(.072 * SR); x[i:i + len(s)] += s[:len(x) - i] * 1.1; return edges(norm(x), .0004, .02)
def thunder(d, k):
    """Near lightning: the crack, then claps from the branches of the channel rolling in, each darker than the last. -> (sub, stereo)"""
    r = R("th", k); t = T(d); e = np.exp(-t / .22); tm = np.sort(r.uniform(.06, d * .85, 4)); o = []
    for c, a in zip(tm, r.uniform(.45, .95, 4)): e = e + a * np.where(t > c, np.minimum((t - c) / .015, 1) * np.exp(-np.maximum(t - c, 0) / .27), 0)
    for c in "LR": o.append(np.tanh(2 * norm(shape(tilt(d, 4, "th", k) * .7 + tilt(d, 4, "th", k, c) * .7, lambda t, f: 1 / (1 + (f / (2600 * np.exp(-t / .3) + 190)) ** 2), 1024) * e * gusty(d, ("tm", k), 5, .35))))
    x = np.stack(o, 1); return edges(norm(band(x.mean(1), None, 95)), .0005, .2), edges(norm(band(x, 80)), .0003, .2)
def plunge(k, big=1.):
    """Something solid comes out through the laptop's glass as if that were the skin of a pond: it stretches and sings, gives way with a gulp, and drops run off."""
    r, d, a = R("plunge", k), .9, .20 * big ** .5; t = T(d); after = np.maximum(t - a, 0); up = np.clip(t / a, 0, 1)
    pull = norm(shape(white(d, "pull", k), lambda t, f: bell(f, 170 / big ** .5 * 6 ** np.clip(t / a, 0, 1.1), 1.5), 512)) * np.where(t < a, up ** 1.5, np.exp(-after / .03))
    ph = 2 * np.pi * np.cumsum(82 / big ** .6 * (1 + 2.1 * np.clip(after / .055, 0, 1))) / SR; gulp = np.sin(ph) * np.exp(-after / .045) * np.minimum(after / .003, 1); lap = norm(band(white(d, "lap", k), 260 / big ** .4, 2600, 1)) * np.exp(-after / .05) * np.minimum(after / .004, 1) * gusty(d, ("lapg", k), 70, .7)
    f = np.sort(r.uniform(1500, 7600, 11)) / big ** .3; skin = ring(f, .055 * (3000 / f) ** .5, r.uniform(.3, 1, 11), d, ("skin", k), .0004); j = int(a * SR); sung = norm(skin) * .22 * (t < a) + .5 * np.concatenate([np.zeros(j), norm(skin)[:len(t) - j]])
    n = int(24 * big + 6); tm = a + .02 + r.exponential(.13, n); drops = norm(rain(tm, r.uniform(.2, 1, n) * np.exp(-(tm - a) / .22), d, ("drop", k), 700, 3600, (.003, .012), tone=.85, kinds=9)); return edges(norm(.8 * pull + .9 * norm(gulp) * min(big, 1) + .75 * lap + sung + .33 * drops), .004, .1)

# ---- rooms and masters
def rooms():
    """Two spaces: a great dark hall, and the open plain, which only answers with the ground and far hills."""
    d, o = 2.6, []
    for c in "LR": x = shape(white(d, "hall", c), lambda t, f: 10 ** (-3 * t / (1.75 / (1 + (f / 3200) ** 1.2) + .2)) / (1 + (110 / f) ** 2), 1024); x[:int(.014 * SR)] = 0; o.append(x / np.sqrt((x ** 2).sum()))
    h = np.stack(o, 1); d, o = 1.6, []
    for c in "LR":
        x = np.zeros(int(d * SR))
        for i, (a, g) in enumerate(((.052, .5), (.19, .8), (.31, .55), (.47, .42), (.72, .25))): n = white(.09, "hill", i, c) * np.sin(np.pi * T(.09) / .09) ** 2; j = int(a * SR); x[j:j + len(n)] += band(n, 120, 3400 * .72 ** i, 1) * g
        o.append(x / np.sqrt((x ** 2).sum()))
    return h, np.stack(o, 1)
def biquad(x, kind, f, g, q=.707):
    A, w = 10 ** (g / 40), 2 * np.pi * f / SR; al, c = np.sin(w) / 2 / q, np.cos(w); s = 2 * np.sqrt(A) * al
    if kind == "peak": b, a = (1 + al * A, -2 * c, 1 - al * A), (1 + al / A, -2 * c, 1 - al / A)
    elif kind == "high": b, a = (A * ((A + 1) + (A - 1) * c + s), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - s)), ((A + 1) - (A - 1) * c + s, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - s)
    else: b, a = (A * ((A + 1) - (A - 1) * c + s), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - s)), ((A + 1) + (A - 1) * c + s, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - s)
    return lfilter(np.array(b) / a[0], np.array(a) / a[0], x, axis=0)
def lufs(x, curve=False):
    """ITU-R BS.1770 integrated loudness (or the 400 ms curve)."""
    y = lfilter([1.53512485958697, -2.69169618940638, 1.19839281085285], [1, -1.69065929318241, .73248077421585], x, axis=0); y = lfilter([1, -2, 1], [1, -1.99004745483398, .99007225036621], y, axis=0)
    c = np.concatenate([[0], np.cumsum((y ** 2).sum(1))]); w, h = int(.4 * SR), int(.1 * SR); p = np.array([(c[i + w] - c[i]) / w for i in range(0, len(x) - w + 1, h)]); L = -.691 + 10 * np.log10(p + 1e-12)
    if curve: return L
    g = p[L > -70]; g = p[(L > -70) & (L > -.691 + 10 * np.log10(g.mean()) - 10)]; return -.691 + 10 * np.log10(g.mean())
def truepeak(x): return 20 * np.log10(np.abs(resample_poly(x, 4, 1, axis=0)).max() + 1e-12)
def glue(x, thr, ratio, att=.012, rel=.16):
    """Slow bus compressor, linked, on 1 ms steps."""
    h = 48; e = np.sqrt((x[:len(x) // h * h].reshape(-1, h, 2) ** 2).mean((1, 2))) + 1e-9; want = np.minimum(0, (thr - 20 * np.log10(e)) * (1 - 1 / ratio)); g = np.zeros(len(e)); s = 0.; a, r = np.exp(-.001 / att), np.exp(-.001 / rel)
    for i, w in enumerate(want): k = a if w < s else r; s = k * s + (1 - k) * w; g[i] = s
    return x * db(np.interp(np.arange(len(x)), np.arange(len(e)) * h + h, g))[:, None]
def limit(x, ceil):
    """Soft clip at four times the rate, then a look-ahead limiter on true peaks."""
    n = len(x); x = np.pad(x, ((0, -n % 24), (0, 0))); c, k = db(ceil), db(ceil) * .72; u = resample_poly(x, 4, 1, axis=0); a = np.abs(u); u = np.where(a > k, np.sign(u) * (k + (c * 1.12 - k) * np.tanh((a - k) / (c * 1.12 - k))), u); y = resample_poly(u, 1, 4, axis=0)[:len(x)]
    h = 24; p = np.abs(resample_poly(y, 4, 1, axis=0)).max(1)[:len(y) * 4].reshape(-1, h * 4).max(1); need = np.minimum(1, c * .985 / (p + 1e-12)); m = np.min([np.roll(need, s) for s in range(-4, 3)], 0); g, s = np.zeros(len(m)), 1.
    for i, v in enumerate(m): s = min(v, s + (1 - s) * .012); g[i] = s
    g = np.convolve(np.pad(g, 2, mode="edge"), np.ones(5) / 5, "valid"); return (y * np.interp(np.arange(len(y)), np.arange(len(g)) * h + h / 2, g)[:, None])[:n]
def ducking():
    t = np.arange(N) / SR; g = np.zeros(N)
    for b, depth, rel in DUCKS: g = np.minimum(g, np.where(t < b, depth * np.clip(1 - (b - t) / .008, 0, 1), depth * np.exp(-np.maximum(t - b, 0) / rel)))
    return db(g)
