"""The film's lettering. Names are set in Grenze Gotisch, thin and large, and look like glowing wire that hangs in the night: a point of light draws every outline,
the letter fills like breath on cold glass, burns, and at the end falls apart into mist. The plain line under a name is Grenze, the roman of the same family.
Everything here returns light: arrays of 1920 x 1080 floats, 0 = nothing, 1 = as bright as paper white. comp.py adds them to the picture in linear light."""
import functools, math, os
import cv2, numpy as np, skia, uharfbuzz as hb
W, H = 1080, 1920; SS = 2; f32 = np.float32; FONTS = os.environ["PROMO_WORK"] + "/fonts/"
def smooth(a, b, x): u = np.clip((x - a) / (b - a), 0, 1); return u * u * (3 - 2 * u)
def blur(a, s): return cv2.GaussianBlur(a, (0, 0), s) if s > .2 else a
def wide(a, s, d=8):                                          # a big soft blur, done small
    h, w = a.shape[:2]; b = cv2.resize(a, (w // d, h // d), interpolation=cv2.INTER_AREA); return cv2.resize(blur(b, s / d), (w, h), interpolation=cv2.INTER_LINEAR)

@functools.lru_cache(None)
def _face(name): return hb.Face(hb.Blob.from_file_path(FONTS + name))
class _Pen:                                                   # font outline -> skia path, y down
    def __init__(s): s.p = skia.Path()
    def __getattr__(s, n):
        def f(*a):
            q = [v if i % 2 == 0 else -v for i, v in enumerate(a)]; {"moveTo": s.p.moveTo, "lineTo": s.p.lineTo, "qCurveTo": s.p.quadTo, "curveTo": s.p.cubicTo}[n](*q) if n != "closePath" else s.p.close()
        return f
@functools.lru_cache(None)
def outline(text, font, size, track=0., axes=()):
    """[(path at the origin of the baseline, in pixels)] per glyph, and the width of the line."""
    f = hb.Font(_face(font)); f.scale = (f.face.upem,) * 2
    if axes: f.set_variations(dict(axes))
    b = hb.Buffer(); b.add_str(text); b.guess_segment_properties(); hb.shape(f, b, {"kern": True, "liga": track == 0}); k = size / f.face.upem; x, out = 0., []
    d = hb.DrawFuncs(); d.set_move_to_func(lambda px, py, p: p.moveTo(px, -py)); d.set_line_to_func(lambda px, py, p: p.lineTo(px, -py)); d.set_quadratic_to_func(lambda a, c, px, py, p: p.quadTo(a, -c, px, -py)); d.set_cubic_to_func(lambda a, c, e, g, px, py, p: p.cubicTo(a, -c, e, -g, px, -py)); d.set_close_path_func(lambda p: p.close())
    for i, q in zip(b.glyph_infos, b.glyph_positions):
        p = skia.Path(); f.draw_glyph(i.codepoint, d, p)
        if p.countVerbs(): r = skia.Path(); p.transform(skia.Matrix().setScale(k, k).postTranslate(x + q.x_offset * k, -q.y_offset * k), r); out.append(r)
        x += q.x_advance * k + track * size
    return out, x - track * size

def _canvas(box): x0, y0, x1, y1 = box; s = skia.Surface.MakeRaster(skia.ImageInfo.MakeA8((x1 - x0) * SS, (y1 - y0) * SS)); c = s.getCanvas(); c.scale(SS, SS); c.translate(-x0, -y0); return s, c
def _read(s, box):
    x0, y0, x1, y1 = box; a = np.zeros(((y1 - y0) * SS, (x1 - x0) * SS), np.uint8); s.readPixels(skia.ImageInfo.MakeA8(a.shape[1], a.shape[0]), a, a.shape[1]); return cv2.resize(a, (x1 - x0, y1 - y0), interpolation=cv2.INTER_AREA).astype(f32) / 255
def _full(a, box): o = np.zeros((H, W), f32); x0, y0, x1, y1 = box; o[y0:y1, x0:x1] = a; return o

@functools.lru_cache(4)
def cloud(seed, scale, w=W, h=H):                             # soft noise, 0..1, flat distribution
    r = np.random.default_rng(seed); a = sum(cv2.resize(r.normal(size=(int(h / s) + 3, int(w / s) + 3)).astype(f32), (w, h), interpolation=cv2.INTER_CUBIC) * s ** .8 for s in (scale, scale / 2.3, scale / 5.1, scale / 11)); v = np.sort(a.ravel()[::97]); return np.interp(a, v, np.linspace(0, 1, len(v))).astype(f32)
def drift(seed, scale, dx, dy): return np.roll(cloud(seed, scale), (int(round(dy)), int(round(dx))), (0, 1))

class Name:
    """One line of large lettering. at: (x, baseline); t: frames since it was struck; out: frame at which it falls apart (None: it stays)."""
    def __init__(s, text, size, at, font="grenze/GrenzeGotisch-200.ttf", align="left", track=.012, wire=2.0, stagger=1.7, draw=13, seed=1, fill=.92, foot=.13):
        g, w = outline(text, font, size, track); x = at[0] - (0 if align == "left" else w / 2 if align == "center" else w); s.g = []
        for p in g: q = skia.Path(); p.transform(skia.Matrix().setTranslate(x, at[1]), q); s.g.append(skia.Simplify(q) or q)       # strokes that overlap in the font become one outline
        s.w, s.x, s.y, s.size, s.wire, s.stagger, s.draw, s.seed, s.fill, s.foot = w, x, at[1], size, wire, stagger, draw, seed, fill, foot; m = int(size * .34)
        s.box = (max(0, int(x) - m), max(0, int(at[1] - size * 1.05) - m // 2), min(W, int(x + w) + m), min(H, int(at[1] + size * .38) + m // 2)); s.lens = []
        for p in s.g:
            pm, l = skia.PathMeasure(p, False, 2.), []
            while True:
                l.append(pm.getLength())
                if not pm.nextContour(): break
            s.lens.append(l)
    def masks(s, t):
        """wire (the drawn outline), spark (its burning tips), body (the filled letters): three pictures of the box."""
        W_, B_, S_ = (_canvas(s.box) for _ in range(3)); line = skia.Paint(AntiAlias=True, Style=skia.Paint.kStroke_Style, StrokeWidth=s.wire, StrokeCap=skia.Paint.kRound_Cap, StrokeJoin=skia.Paint.kRound_Join); dot = skia.Paint(AntiAlias=True)
        for i, (p, L) in enumerate(zip(s.g, s.lens)):
            u = float(np.clip((t - i * s.stagger) / s.draw, 0, 1)); u = 1 - (1 - u) ** 1.8; k = float(smooth(.35, 1.25, (t - i * s.stagger) / s.draw))
            if u <= 0: continue
            if u >= 1: W_[1].drawPath(p, line)
            else:
                pm = skia.PathMeasure(p, False, 2.)
                for l in L:
                    for a, b in ((0, u / 2 * l), (l - u / 2 * l, l)):            # two sparks leave the same point and meet on the far side
                        q = skia.Path(); pm.getSegment(a, b, q, True); W_[1].drawPath(q, line); tip = pm.getPosTan(b if a == 0 else a)
                        if tip: S_[1].drawCircle(tip[0].x(), tip[0].y(), s.wire * 1.5, dot)
                    if not pm.nextContour(): break
            if k > 0: dot.setAlphaf(k); B_[1].drawPath(p, dot); dot.setAlphaf(1)
        return [_read(c[0], s.box) for c in (W_, S_, B_)]
    def light(s, t, out=None, f=0):
        """core: the letters themselves; glow: what they send into the damp air around them."""
        o = np.zeros((H, W), f32)
        if t < 0 or (out is not None and t > out + 14): return o, o
        wire, spark, body = (_full(a, s.box) for a in s.masks(t)); n = len(s.g); done = s.draw + s.stagger * n
        mist = drift(s.seed, 190, f * 1.3, -f * .35); fine = drift(s.seed + 7, 46, -f * .5, -f * .9)
        v = np.clip((s.y - np.arange(H, dtype=f32)[:, None]) / (s.size * .72), 0, 1); air = .62 + .38 * smooth(.1, .8, mist * .6 + fine * .4); gone = 0.     # lit from above by the eclipse; the foot sinks into the mist
        if out is not None and t > out: gone = (t - out) / 12.
        flare = 1 + 1.3 * math.exp(-max(0, t - done * .75) / 7.) * float(smooth(done * .35, done * .75, t))
        body = body * s.fill * air * (s.foot + (1 - s.foot) * smooth(-.05, .95, v) ** 1.15); rim = .95 if t < done else .95 - (.95 - .16 - .40 * smooth(0, .6, v)) * float(smooth(done, done + 16, t)); core = np.maximum(body, wire * rim) * flare
        if gone > 0:                                          # it falls apart: eaten away along the noise, drawn out upwards, dimmer
            keep = 1 - smooth(gone * 1.25 - .28, gone * 1.25, fine * .6 + mist * .4); core = core * (1 - keep); core = blur(core, 6 * gone) * (1 - gone * .75); core = np.roll(core, -int(16 * gone ** 1.5), 0)
        core = core + spark * 2.6; g = 1.05 * blur(core, 3.2) * .30 + wide(core, 11, 4) * .42 + wide(core, 38) * .50 + wide(core, 120, 16) * .70; return core, g

@functools.lru_cache(16)
def line(text, size, at, align="left", track=.012, font="grenze/Grenze-300-normal.ttf"):
    g, w = outline(text, font, size, track); x = at[0] - (0 if align == "left" else w / 2 if align == "center" else w); box = (max(0, int(x) - 8), max(0, int(at[1] - size * 1.1)), min(W, int(x + w) + 8), min(H, int(at[1] + size * .45))); s, c = _canvas(box); p = skia.Paint(AntiAlias=True)
    for q in g: r = skia.Path(); q.transform(skia.Matrix().setTranslate(x, at[1]), r); c.drawPath(r, p)
    return _full(_read(s, box), box)
def plain(text, size, at, t, out=None, dur=9, **k):
    """The small line: comes out of the mist from left to right, stays quiet."""
    o = np.zeros((H, W), f32)
    if t < 0 or (out is not None and t > out + 9): return o
    a = line(text, size, at, **k); ys, xs = np.nonzero(a.max(1) > 0)[0], np.nonzero(a.max(0) > 0)[0]; x = (np.arange(W, dtype=f32) - xs[0]) / max(1, xs[-1] - xs[0]); r = smooth(0, 1, t / dur * 1.5 - x * .5 * 1.5) if t < dur * 2 else 1.
    a = a * r; s = 5 * (1 - float(smooth(0, dur, t))); y0, y1 = max(0, ys[0] - 30), min(H, ys[-1] + 30); a[y0:y1] = blur(a[y0:y1], s)
    return a * (1 - float(smooth(0, 8, t - out))) if out is not None else a
