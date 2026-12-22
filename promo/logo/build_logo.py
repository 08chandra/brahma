"""Builds every Brahma logo file from one geometry. Usage: build_logo.py <anek woff2> <out dir>

The mark: two B's back to back. Four bowls for Brahma's four faces, a court between them,
and one dot in the middle: the owner the agents work for.
"""
import sys, os
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
import math

MARIGOLD, EMBER, INK, BONE = "#FFB224", "#F07F13", "#0E1217", "#F3EBDD"

def bowl(g, st, h, c):
    """One bowl (right, upper) with its inner corner carved by the court circle of radius c."""
    r = h / 2
    yi = math.sqrt(c * c - g * g)                      # court meets the vertical edge x=g
    # court meets the lower edge / the bowl's arc
    x_edge = math.sqrt(c * c - g * g)
    if x_edge <= g + st:
        lower = f"L{x_edge:.3f},{-g:.3f}"
        start = f"M{x_edge:.3f},{-g:.3f} L{g+st:.3f},{-g:.3f} A{r:.3f},{r:.3f} 0 0 0 {g+st:.3f},{-(g+h):.3f}"
    else:
        # intersect circle(0,0,c) with circle(g+st, -(g+r), r), take the right/lower point
        cx, cy = g + st, -(g + r)
        d = math.hypot(cx, cy); a = (c*c - r*r + d*d) / (2*d); hh = math.sqrt(c*c - a*a)
        mx, my = a*cx/d, a*cy/d
        p = [(mx - hh*cy/d, my + hh*cx/d), (mx + hh*cy/d, my - hh*cx/d)]
        px, py = max(p, key=lambda q: q[0])
        start = f"M{px:.3f},{py:.3f} A{r:.3f},{r:.3f} 0 0 0 {cx:.3f},{-(g+h):.3f}"
        x_edge, lower = px, None
    return start + f" L{g:.3f},{-(g+h):.3f} L{g:.3f},{-yi:.3f} A{c:.3f},{c:.3f} 0 0 1 " + \
        (f"{x_edge:.3f},{-g:.3f} Z" if lower else f"{px:.3f},{py:.3f} Z")

REGULAR = dict(g=5, st=14, h=62, c=26, dot=13)
SMALL = dict(g=8, st=16, h=62, c=31, dot=15)           # optical size for 16-32 px

def mark(p=REGULAR, fill="currentColor", dot=None):
    d = bowl(p["g"], p["st"], p["h"], p["c"])
    paths = "".join(f'<path d="{d}" transform="scale({sx} {sy})"/>' for sx in (1, -1) for sy in (1, -1))
    return f'<g fill="{fill}">{paths}<circle r="{p["dot"]}"' + (f' fill="{dot}"' if dot else "") + "/></g>"

def word(font_path, text, wght, wdth, size, track=0):
    f = instantiateVariableFont(TTFont(font_path), {"wght": wght, "wdth": wdth})
    gs, cmap, upm = f.getGlyphSet(), f.getBestCmap(), f["head"].unitsPerEm
    s, x, out = size / upm, 0, []
    for ch in text:
        g = gs[cmap[ord(ch)]]; pen = SVGPathPen(gs, lambda v: f"{v:.2f}")
        g.draw(TransformPen(pen, (s, 0, 0, -s, x, 0))); out.append(pen.getCommands())
        x += g.width * s + track
    return " ".join(out), x - track, getattr(f["OS/2"], "sCapHeight", 0) * s

def svg(vb, body): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}">{body}</svg>\n'

def main():
    font, out = sys.argv[1:3]; os.makedirs(out, exist_ok=True)
    w = lambda n, s: open(os.path.join(out, n), "w").write(s)
    for name, col in (("marigold", MARIGOLD), ("bone", BONE), ("ink", INK)):
        w(f"brahma-mark-{name}.svg", svg("-80 -80 160 160", mark(fill=col)))
    d, wid, cap = word(font, "Brahma", 640, 112, 150, -1.5)
    for name, m, t in (("on-dark", MARIGOLD, BONE), ("on-light", INK, INK)):
        s = cap / 134 * 1.42; mw = 122 * s                # mark stands a little taller than the capital
        body = f'<g transform="translate({mw/2:.2f} {-cap/2:.2f}) scale({s:.4f})">{mark(fill=m)}</g><path fill="{t}" transform="translate({mw+26:.2f} 0)" d="{d}"/>'
        w(f"brahma-lockup-{name}.svg", svg(f"-6 {-cap-34:.1f} {mw+wid+40:.1f} {cap+68:.1f}", body))
    w("brahma-wordmark-bone.svg", svg(f"-2 {-cap-30:.1f} {wid+8:.1f} {cap+60:.1f}", f'<path fill="{BONE}" d="{d}"/>'))
    # macOS icon: 1024 canvas, 824 body on Apple's grid, lit like enamel on slate
    sq = squircle(824)
    icon = f'''<defs>
<linearGradient id="b" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#27313C"/><stop offset=".5" stop-color="#151B22"/><stop offset="1" stop-color="#0B0E12"/></linearGradient>
<linearGradient id="m" gradientUnits="userSpaceOnUse" x1="0" y1="-70" x2="0" y2="70"><stop offset="0" stop-color="#FFCB5E"/><stop offset=".45" stop-color="{MARIGOLD}"/><stop offset="1" stop-color="{EMBER}"/></linearGradient>
<radialGradient id="g" cx=".5" cy=".52" r=".5"><stop offset="0" stop-color="{MARIGOLD}" stop-opacity=".34"/><stop offset="1" stop-color="{MARIGOLD}" stop-opacity="0"/></radialGradient>
<filter id="s" x="-20%" y="-20%" width="140%" height="150%"><feDropShadow dx="0" dy="14" stdDeviation="16" flood-color="#000" flood-opacity=".45"/></filter></defs>
<g transform="translate(512 512)"><g filter="url(#s)"><path d="{sq}" fill="url(#b)"/></g><path d="{sq}" fill="url(#g)"/>
<path d="{sq}" fill="none" stroke="#fff" stroke-opacity=".13" stroke-width="3"/><g transform="scale(3.75)">{mark(fill="url(#m)", dot="#FFF1D6")}</g></g>'''
    w("brahma-app-icon.svg", svg("0 0 1024 1024", icon))
    w("favicon.svg", svg("0 0 32 32", f'<rect width="32" height="32" rx="7" fill="{INK}"/><g transform="translate(16 16) scale(.168)">{mark(SMALL, MARIGOLD)}</g>'))

def squircle(size, n=5.0, k=180):
    a = size / 2; pts = []
    for i in range(k):
        t = 2 * math.pi * i / k; c, s = math.cos(t), math.sin(t)
        pts.append((a * math.copysign(abs(c) ** (2 / n), c), a * math.copysign(abs(s) ** (2 / n), s)))
    return "M" + " L".join(f"{x:.2f},{y:.2f}" for x, y in pts) + "Z"

if __name__ == "__main__": main()
