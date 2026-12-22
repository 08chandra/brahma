"""Ears for someone who cannot listen: measures and draws the film's sound.

  PROMO_WORK=... python promo/film/sound_check.py          loudness per beat (full speakers and phone), hits against the grid, pictures in $PROMO_WORK/film/night/audio/check/
  ... sound_check.py ear                                          what Apple's sound classifier (sound_ear.swift) hears, second by second and instrument by instrument"""
import os, sys, subprocess, wave, numpy as np
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sound as S
from foley import *
PIC = os.path.join(OUT, "check"); os.makedirs(PIC, exist_ok=True); FONT = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 15); SHOTS = [(n, b, e) for (n, b), e in zip(CUTS.items(), [*list(CUTS.values())[1:], BEATS])]
def load(p):
    import wave
    with wave.open(p) as w: n, c, b = w.getnframes(), w.getnchannels(), w.getsampwidth(); raw = np.frombuffer(w.readframes(n), np.uint8).reshape(-1, b); assert (w.getframerate(), c, b) == (SR, 2, 3)
    q = np.zeros((len(raw), 4), np.uint8); q[:, 1:] = raw; return q.view("<i4").reshape(-1, 2) / 2 ** 31
def spec(x, w=2048, hop=240):
    x = np.pad(x, (w // 2, w)); F = np.lib.stride_tricks.sliding_window_view(x, w)[::hop] * np.hanning(w); return 20 * np.log10(np.abs(np.fft.rfft(F)) / (w / 4) + 1e-9)
def heat(v):
    p = np.array([[0, 6, 8, 14], [.25, 28, 24, 70], [.45, 120, 28, 110], [.65, 222, 70, 60], [.82, 252, 160, 40], [1, 255, 250, 210]]); return np.stack([np.interp(v, p[:, 0], p[:, i]) for i in (1, 2, 3)], -1).astype(np.uint8)
def picture(x, out, t0=0., t1=None, w=1900, h=620, lo=30, hi=20000, floor=-95, top=-15, beats=True, title=""):
    """Log-frequency spectrogram, the waveform (left amber, right blue) and a strip showing where in the stereo field the sound is (top = left), with the beat grid."""
    t1 = t1 or len(x) / SR; m = x if x.ndim == 1 else x.mean(1); a = m[int(t0 * SR):int(t1 * SR)]; hop = max(len(a) // w, 24); f = np.geomspace(hi, lo, h); G = np.full((h, w), -200.); xs = np.linspace(0, 1, w)
    for win, (u, v) in ((8192, (0, 160)), (2048, (160, 1500)), (512, (1500, 1e9))):
        Q = spec(a, win, hop); c0 = np.clip((np.arange(w) * len(a) / w / hop).astype(int), 0, len(Q) - 1); Q = Q[c0]; r = (f >= u) & (f < v); k = f[r] * win / SR; i = np.clip(k.astype(int), 0, Q.shape[1] - 2); c = k - i; G[r] = (Q[:, i] * (1 - c) + Q[:, i + 1] * c).T
    wav = np.zeros((150, w, 3), np.uint8) + 12; s = len(a) / w; y = x if x.ndim == 2 else np.stack([x, x], 1); y = y[int(t0 * SR):int(t1 * SR)]
    for ch, col in ((0, (255, 178, 36)), (1, (110, 160, 255))) if x.ndim == 2 else ((0, (255, 178, 36)),):
        for q in range(w): seg = y[int(q * s):int((q + 1) * s) + 1, ch]; j0, j1 = int(75 - 72 * min(seg.max(), 1)), int(75 - 72 * max(seg.min(), -1)); wav[j0:j1 + 1, q] = np.maximum(wav[j0:j1 + 1, q], np.array(col) * (.75 if ch else 1))
    rows = [heat(np.clip((G - floor) / (top - floor), 0, 1)), wav.astype(np.uint8)]
    if x.ndim == 2:
        P = np.zeros((90, w, 3), np.uint8) + 8; z = band(y, 300); e = np.stack([np.convolve(z[:, c] ** 2, np.ones(960) / 960, "same") for c in (0, 1)], 1) + 1e-9
        for q in range(w): l, r_ = e[min(int((q + .5) * s), len(e) - 1)]; p = (np.sqrt(r_) - np.sqrt(l)) / (np.sqrt(r_) + np.sqrt(l)); b = np.clip((10 * np.log10(l + r_) + 60) / 50, 0, 1); j = int(45 + 43 * p); P[max(min(j, 45) - 1, 0):max(j, 45) + 2, q] = np.array([120, 230, 170]) * b
        rows.append(P)
    im = Image.fromarray(np.concatenate(rows)); d = ImageDraw.Draw(im); H = im.size[1]
    if beats:
        for b in np.arange(0, 64.01, .125 if t1 - t0 < .5 else .5 if t1 - t0 < 4 else 1):
            q = (beat(b) - t0) / (t1 - t0) * w
            if 0 <= q < w: d.line([(q, 0), (q, H)], fill=(255, 255, 255) if b % 4 == 0 else (120, 130, 140) if b % 1 == 0 else (70, 80, 90)); d.text((q + 4, 4), f"{b:g}", font=FONT, fill="#fff")
    for q in (50, 100, 200, 500, 1000, 2000, 5000, 10000, 15000): j = np.log(hi / q) / np.log(hi / lo) * h; d.line([(0, j), (8, j)], fill="#fff"); d.text((10, j - 8), f"{q}", font=FONT, fill="#9ab")
    d.text((w - 12 - 9 * len(title), 26), title, font=FONT, fill="#fff"); im.save(out)
def bands(x):
    X = np.abs(np.fft.rfft(x * np.hanning(len(x))[:, None], axis=0)) ** 2; f = np.fft.rfftfreq(len(x), 1 / SR); E = [(0, 60), (60, 150), (150, 400), (400, 1000), (1000, 2500), (2500, 6000), (6000, 12000), (12000, 20000)]
    p = np.array([X[(f >= a) & (f < b)].sum() for a, b in E]) / len(x) ** 2 * 16 / 3 + 1e-14; return 10 * np.log10(p)
def onset(x, t, near=.015):
    """Offset in ms between a grid time and the steepest rise of a 1 ms envelope within `near` seconds, and how many dB the level jumps there."""
    i = int((t - near - .02) * SR); a = x[max(i, 0):int((t + near + .012) * SR)]; L = 10 * np.log10(np.convolve((a ** 2).mean(1), np.ones(24) / 24, "same") + 1e-10); g = L[48:] - L[:-48]; g[:int(.02 * SR) - 48] = -99; k = int(np.argmax(g)) + 48; pk, base = L[k:k + 200].max(), np.median(L[max(k - 700, 0):max(k - 96, 1)]); s = k
    while s > 0 and L[s] > base + .3 * (pk - base): s -= 1
    return ((max(i, 0) + s + 12) / SR - t) * 1000, pk - base
def report():
    x = load(os.path.join(OUT, "film.wav")); print(f"{len(x)} samples = {len(x) / SR:.4f} s, {lufs(x):.2f} LUFS, true peak {truepeak(x):.2f} dBTP, dc {x.mean(0).round(6)}, first/last {np.abs(x[0]).max():.5f} {np.abs(x[-1]).max():.6f}")
    ph = band(x, 250, 14000, 2); k = lambda y, b: -.691 + 10 * np.log10((y[int(beat(b) * SR):int(beat(b + 1) * SR)] ** 2).sum(1).mean() + 1e-12); M = lufs(x, True)
    for n, a, z in SHOTS:
        y = x[int(beat(a) * SR):int(beat(z) * SR)]; m, s = y.mean(1), (y[:, 0] - y[:, 1]) / 2
        print(f"{n:6s} beats " + " ".join(f"{k(x, b):4.0f}" for b in range(a, z)) + "\n       phone " + " ".join(f"{k(ph, b):4.0f}" for b in range(a, z)) + "\n       bands " + " ".join(f"{v:4.0f}" for v in bands(y)) + f"   side/mid {10 * np.log10((s ** 2).mean() / (m ** 2).mean() + 1e-12):5.1f}")
    for lab, bs in (("cuts and blows", (6, 8.56, 18, 20.95, 26, 28.5, 36, 44, 50.5, 57)), ("windows", (11, 12, 13, 14, 16, 18.5, 19, 26.49, 27, 27.5, 31.5, 36.5, 37, 45, 46, 47, 48, 49, 58))): print(lab + " (ms off, jump dB): " + "  ".join(f"{b:g}: {o:+.0f} ({j:.0f})" for b in bs for o, j in [onset(x, beat(b))]))
    d2 = np.abs(np.diff(x, 3, axis=0)).max(1); q = d2 / (np.sqrt(np.convolve((np.diff(x, 3, axis=0) ** 2).mean(1), np.ones(960) / 960, "same")) + 1e-5); seen = []
    for i in np.argsort(-q)[:600]:
        if all(abs(i - s) > 960 for s in seen): seen.append(i)
    print("sharpest instants (beat: ratio): " + "  ".join(f"{i / SR * 7 / 3:.2f}: {q[i]:.0f}" for i in sorted(seen[:12])))
    picture(x, os.path.join(PIC, "film.png"), w=2400, title="film")
    for i, (a, z) in enumerate(((0, 18), (18, 27), (26, 37), (36, 45), (44, 64))): picture(x, os.path.join(PIC, f"part{i + 1}.png"), beat(a), min(beat(z), len(x) / SR), w=1900, h=520, title=f"beats {a} to {z}")
def ear():
    src = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sound_ear.swift"); D = os.path.join(PIC, "ear"); os.makedirs(D, exist_ok=True); tool = os.path.join(D, "ear")
    if not os.path.exists(tool) or os.path.getmtime(tool) < os.path.getmtime(src): subprocess.run(["swiftc", "-O", src, "-o", tool], check=True)
    def save16(n, x):
        p = os.path.join(D, n + ".wav")
        with wave.open(p, "wb") as w: w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes())
        return p
    r = np.random.default_rng(3)
    def lay(*items):
        o = np.zeros((3 * SR, 2))
        for t, x in items: x = np.asarray(x); x = x if x.ndim == 2 else np.stack([x, x], 1); i = int(t * SR); m = min(len(x), len(o) - i); o[i:i + m] += x[:m]
        return o / np.abs(o).max() * .5
    every = lambda f, dt: [(.2 + i * dt + r.uniform(0, dt * .2), f(i)) for i in range(int(2.6 / dt))]
    J = dict(whale=lay((.1, S.whale(1.457, "near", ((0, 389), (.5, 309), (1.0, 365), (1.457, 586))))), splash=lay((.2, S.splash("out"))), pour=lay((0, S.pour(3., "run"))), drops=lay((.1, S.drops(2.6, "jelly", 50))), fire=lay((0, S.fire(3., "fire"))), scratch=lay((.1, S.scratch(2.6, "print"))), storm=lay((0, S.storm(2.5, "ring", 40, np.linspace(0, 12, 3 * SR)))), shimmer=lay((0, S.shimmer(3., 1))),
             pane=lay(*every(lambda i: S.pane(i), .7)), rush=lay(*every(lambda i: S.rush(i), .5)), fizz=lay((.1, S.fizz(2.6, 1))), bloom=lay((.2, S.bloom(1))), halo=lay((0, S.halo(3., ("ha", 1), n=12, q=30, rate=.69, air=.1))), fwump=lay(*every(lambda i: S.fwump(i), .8)), grip=lay(*every(lambda i: S.grip(i), .8)), blip=lay(*every(lambda i: S.blip(i, i % 2 == 0), .4)), roll=lay(*every(lambda i: S.roll(.25, i), .5)))
    print("instruments", flush=True); subprocess.run([tool, "1.0"] + [save16(k, v) for k, v in J.items()]); print("film", flush=True); subprocess.run([tool, "0.75", "-v", save16("film", load(os.path.join(OUT, "film.wav")))])
if __name__ == "__main__": ear() if "ear" in sys.argv else report()
