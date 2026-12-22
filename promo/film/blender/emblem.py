"""The last picture's layout: thousands of banknotes hang in the sky as the Brahma mark, with the eclipse for its centre dot. Transparent picture, laid over the empty night by end.py and then photographed (paint).
blender -b -P promo/film/blender/emblem.py -- --out FILE.png [--n 9500] [--size 1080] [--seed 5]
The camera stands at the origin and looks along +Y; the eclipse is the principal point, shifted to pixel SUN of a 1080 x 1920 picture. 1 logo unit = UNIT pixels."""
import argparse, math, os, sys
import bpy, numpy as np
from mathutils import Vector
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "..")]
import rig as R
from rig import unit
SUN, UNIT, F, FAR = (540, 640), 6.1, 40 / 24 * 1080, 18.5           # focal length in pixels: the lens of the money shot
def inside(x, y):                                                     # the four bowls of brahma-mark.svg, in logo units
    x, y = np.abs(x), np.abs(y); return (x > 5) & (y > 5.663) & (y < 67) & (np.hypot(x, y) > 26) & ((x < 19) | (np.hypot(x - 19, y - 36) < 31)) & (x < 50)
def main():
    a = argparse.ArgumentParser(); a.add_argument("--out", required=True); a.add_argument("--n", type=int, default=9500); a.add_argument("--loose", type=int, default=150); a.add_argument("--size", type=int, default=1080); a.add_argument("--seed", type=int, default=5); a = a.parse_args(sys.argv[sys.argv.index("--") + 1:]); r = np.random.default_rng(a.seed)
    bpy.ops.wm.read_factory_settings(use_empty=True); sc = bpy.context.scene; sc.render.engine = "BLENDER_EEVEE"; sc.eevee.taa_render_samples = 48; sc.view_settings.view_transform = "Standard"; sc.render.film_transparent = True; sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = a.size, a.size * 16 // 9, 100; sc.render.image_settings.file_format, sc.render.image_settings.color_mode = "PNG", "RGBA"
    cam = bpy.data.cameras.new("Cam"); co = bpy.data.objects.new("Cam", cam); sc.collection.objects.link(co); sc.camera = co; cam.sensor_fit, cam.sensor_width, cam.lens = "HORIZONTAL", 24, 40; co.rotation_euler = (math.pi / 2, 0, 0); cam.shift_x, cam.shift_y = (540 - SUN[0]) / 1080, (SUN[1] - 960) / 1080
    w = bpy.data.worlds.new("Night"); sc.world = w; w.use_nodes = True; bg = w.node_tree.nodes["Background"]; bg.inputs[0].default_value = (.045, .06, .10, 1); bg.inputs[1].default_value = 1.
    m = FAR / F * UNIT; P = np.empty((0, 2))                          # metres per logo unit at the distance of the mark
    pad = 8 / UNIT * .6                                             # half a note: they stay inside the outline
    while len(P) < a.n:
        q = r.uniform((-50, -67), (50, 67), (4 * a.n, 2)); g = [(0, 0), (pad, 0), (-pad, 0), (0, pad), (0, -pad)]; P = np.concatenate([P, q[np.all([inside(q[:, 0] + dx, q[:, 1] + dy) for dx, dy in g], 0)]])
    P = P[:a.n]; pos = np.stack([P[:, 0] * m, FAR + r.normal(0, .45, a.n), P[:, 1] * m], 1); pos[:, [0, 2]] *= (pos[:, 1] / FAR)[:, None]
    t = r.uniform(0, 2 * np.pi, a.loose); d = r.uniform(30, 105, a.loose); far = FAR * r.uniform(.45, 1.2, a.loose); loose = np.stack([np.cos(t) * d * m * far / FAR, far, np.sin(t) * d * 1.15 * m * far / FAR], 1); pos = np.concatenate([pos, loose]); n = len(pos)
    x, y = np.meshgrid([-.033, .033], np.linspace(-.078, .078, 5)); v = np.stack([x, y, .012 * np.cos(y * 26)], -1).reshape(-1, 3); i = np.arange(10).reshape(5, 2); f = np.stack([i[:-1, 0], i[:-1, 1], i[1:, 1], i[1:, 0]], -1)
    mt = R.painted("Note", "note_night.png", .34, glow=0); b = next(k for k in mt.node_tree.nodes if k.type == "BSDF_PRINCIPLED"); b.inputs["Metallic"].default_value = .75
    s = R.Swarm("Notes", v, f, n, [mt], [0] * len(f), np.stack([v[:, 1] / .156 + .5, v[:, 0] / .066 + .5], -1), (1, 1, np.zeros(n, int)), flat=False)
    face = unit(np.stack([r.normal(0, .55, n), -np.ones(n), r.normal(0, .55, n)], 1)); fwd = np.cross(face, unit(r.normal(size=(n, 3)))); s.pose(R.frames_from(unit(fwd), (0, -1, .3)), pos, np.ones(n))
    def area(at, to, size, power, col): o = bpy.data.objects.new("L", bpy.data.lights.new("L", "AREA")); sc.collection.objects.link(o); o.location = at; o.rotation_euler = Vector(np.subtract(to, at)).to_track_quat("-Z", "Y").to_euler(); o.data.size, o.data.energy, o.data.color = size, power, col
    c = (0, FAR, 0); area((-9, 7, -8), c, 6, 900, (1, .60, .30)); area((8, 6, 7), c, 3, 900, (1, .92, .78)); area((0, 3, -10), c, 4, 450, (.62, .78, 1))
    o = bpy.data.objects.new("Corona", bpy.data.lights.new("Corona", "POINT")); sc.collection.objects.link(o); o.location = (0, FAR - 1.1, 0); o.data.energy, o.data.color, o.data.shadow_soft_size = 520, (1, .97, .92), .5     # the light of the corona: the notes near it burn, the outer ones sink into the dark
    sc.render.filepath = a.out; bpy.ops.render.render(write_still=True)
if __name__ == "__main__": main()
