"""The money, in 3D. Two scenes:
  ring   the phone prints banknotes; they roll, let go, tumble and join a ring that turns round the eclipse, faster and faster, until the filmed whirl of the last shot takes over
  till   while the first two companies work, every payment pushes a banknote out of the top of the old monitor; it breaks into gold flakes that fly to the eclipse
blender -b -P promo/film/blender/stream.py -- [--scene ring] [--frames 454-577] [--sub 14] [--part 0/4]        -> $PROMO_WORK/film/night/notes/NNNN.npy or till/NNNN.npy: the scene's part of the picture (BOX), linear light, premultiplied RGBA
The camera stands at the origin and looks along +Y with the lens of the money shot; SUN is where the eclipse sits in the filmed picture. comp.py hides what is still inside the phone or the monitor."""
import argparse, math, os, sys
import bpy, numpy as np
from mathutils import Vector
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "..")]
import clock as K, rig as R
from rig import unit
SUN, F, RING, AWAY = np.array([555., 504.]), 40 / 24 * 1080, 335., 6.6          # lens in pixels; radius of the ring in pixels, its distance in metres
BOX = {"ring": (0, 0, 1080, 1240), "till": (400, 640, 1080, 1460)}; SPAN = {"ring": "454-577", "till": f"{K.SHOTS['reel'][0]}-{K.SHOTS['okra'][1]}"}; SUB = {"ring": 14, "till": 10}          # part of the picture, film frames, and moments averaged into one picture
SLOT, JOIN = np.array([409., 1037.]), math.radians(196)             # the middle of the phone's upper edge; the place where the stream meets the ring (angles run clockwise from the right)
TURN = [(440, .090), (552, .090), (566, .112), (580, .165)]                       # radians a frame: it closes round the sun as the hand goes down; the last one is the speed of the filmed whirl
NEAR = .886                                                         # distance of a note that leaves the phone: 134 pixels wide, three quarters of the phone
WHIRL = (548, 574)                                                  # the ring loosens
def stage(box):                                               # camera, night, foil and paper: what both scenes share
    bpy.ops.wm.read_factory_settings(use_empty=True); sc = bpy.context.scene; sc.render.engine = "BLENDER_EEVEE"; sc.eevee.taa_render_samples = 8; sc.view_settings.view_transform = "Standard"; sc.render.film_transparent = True; rd = sc.render; rd.resolution_x, rd.resolution_y, rd.resolution_percentage = 1080, 1920, 100; rd.image_settings.file_format, rd.image_settings.color_mode, rd.image_settings.color_depth = "OPEN_EXR", "RGBA", "16"
    x0, y0, x1, y1 = box; rd.use_border, rd.use_crop_to_border = True, True; rd.border_min_x, rd.border_max_x, rd.border_min_y, rd.border_max_y = x0 / 1080, x1 / 1080, 1 - y1 / 1920, 1 - y0 / 1920
    cam = bpy.data.cameras.new("Cam"); co = bpy.data.objects.new("Cam", cam); sc.collection.objects.link(co); sc.camera = co; cam.sensor_fit, cam.sensor_width, cam.lens, cam.clip_start = "HORIZONTAL", 24, 40, .01; co.rotation_euler = (math.pi / 2, 0, 0); cam.shift_x, cam.shift_y = (540 - SUN[0]) / 1080, (SUN[1] - 960) / 1080
    w = bpy.data.worlds.new("Night"); sc.world = w; w.use_nodes = True; nt = w.node_tree; bg = nt.nodes["Background"]; bg.inputs[1].default_value = .9; tc = nt.nodes.new("ShaderNodeTexCoord"); mix = None
    for d, a0, a1, lo, hi in (((-.18, -.93, .32), .86, .995, (.045, .06, .095, 1), (.46, .50, .56, 1)), ((.35, -.90, -.22), .93, .998, (0, 0, 0, 1), (.30, .19, .09, 1))):          # what the foil mirrors as it bends: a pale cloud behind us, a warm one lower down
        q = nt.nodes.new("ShaderNodeVectorMath"); q.operation = "DOT_PRODUCT"; q.inputs[1].default_value = unit(np.array([d]))[0]; nt.links.new(tc.outputs["Generated"], q.inputs[0]); v = nt.nodes.new("ShaderNodeMapRange"); v.interpolation_type = "SMOOTHERSTEP"; v.inputs["From Min"].default_value, v.inputs["From Max"].default_value = a0, a1; nt.links.new(q.outputs["Value"], v.inputs["Value"])
        c = nt.nodes.new("ShaderNodeMix"); c.data_type = "RGBA"; c.inputs[6].default_value = lo; c.inputs[7].default_value = hi; nt.links.new(v.outputs[0], c.inputs[0])
        if mix is None: mix = c.outputs[2]
        else: s_ = nt.nodes.new("ShaderNodeMix"); s_.data_type = "RGBA"; s_.blend_type = "ADD"; s_.inputs[0].default_value = 1; nt.links.new(mix, s_.inputs[6]); nt.links.new(c.outputs[2], s_.inputs[7]); mix = s_.outputs[2]
    nt.links.new(mix, bg.inputs[0])
    def foil(name, file, shine):                                # gold foil on black paper: only what is printed in gold is metal
        m = R.painted(name, file, .5, glow=0); nt = m.node_tree; b = next(k for k in nt.nodes if k.type == "BSDF_PRINCIPLED"); im = next(k for k in nt.nodes if k.type == "TEX_IMAGE"); bw = nt.nodes.new("ShaderNodeRGBToBW"); nt.links.new(im.outputs[0], bw.inputs[0])
        for sock, lo, hi in (("Metallic", .10, shine), ("Roughness", .52, .30)): q = nt.nodes.new("ShaderNodeMapRange"); q.inputs["From Min"].default_value, q.inputs["From Max"].default_value, q.inputs["To Min"].default_value, q.inputs["To Max"].default_value = .01, .30, lo, hi; nt.links.new(bw.outputs[0], q.inputs["Value"]); nt.links.new(q.outputs[0], b.inputs[sock])
        k = nt.nodes.new("ShaderNodeBump"); k.inputs["Strength"].default_value, k.inputs["Distance"].default_value = .55, .0004; nt.links.new(bw.outputs[0], k.inputs["Height"]); nt.links.new(k.outputs[0], b.inputs["Normal"]); b.inputs["Specular IOR Level"].default_value = .06; b.inputs["Specular Tint"].default_value = (1, .80, .50, 1); return m          # the print stands up from the paper
    def leaf(name): m = R.painted(name, "note_up.png", .36, glow=0); b = next(k for k in m.node_tree.nodes if k.type == "BSDF_PRINCIPLED"); b.inputs["Metallic"].default_value = .75; b.inputs["Specular IOR Level"].default_value = .15; b.inputs["Specular Tint"].default_value = (1, .80, .50, 1); return m
    def sheet(name, nx, ny, n, m, wide=.066, high=.156, turned=False): x, y = np.meshgrid(np.linspace(-wide / 2, wide / 2, nx), np.linspace(-high / 2, high / 2, ny)); v = np.stack([x, y, 0 * x], -1).reshape(-1, 3); i = np.arange(nx * ny).reshape(ny, nx); f = np.stack([i[:-1, :-1], i[:-1, 1:], i[1:, 1:], i[1:, :-1]], -1).reshape(-1, 4); return v, R.Swarm(name, v, f, n, [m], [0] * len(f), np.stack([.5 + v[:, 0] / wide * (-1 if turned else 1), v[:, 1] / high + .5], -1), (1, 1, np.zeros(n, int)), flat=False)
    def lamp(kind, col, power, at=(0, 0, 0), d=None, to=None, **k):
        o = bpy.data.objects.new(kind, bpy.data.lights.new(kind, kind)); sc.collection.objects.link(o); o.location = at; o.data.energy, o.data.color = power, col
        if d is not None or to is not None: o.rotation_euler = Vector(d if d is not None else np.subtract(to, at)).to_track_quat("-Z", "Y").to_euler()
        for q, v in k.items(): setattr(o.data, q, v)
        return o
    return foil, leaf, sheet, lamp
def ring(foil, leaf, sheet, lamp):
    """Every big note slides out of the phone, curling like paper that has just been printed, lets go on its beat, tips back, tumbles and shrinks steadily until it is one of the many in the ring."""
    r = np.random.default_rng(7)
    lamp("SUN", (1, .95, .88), 2.2, d=(.05, -1, -.12), angle=.25); lamp("SUN", (1, .90, .74), 2.6, d=(.75, .55, -.45), angle=.3); lamp("SUN", (.70, .82, 1), 1.7, d=(-.2, .75, .62), angle=.5)          # the corona behind, warm air from the left, the wet ground
    lamp("POINT", (1, .96, .90), 95, at=(0, AWAY - .75, 0), shadow_soft_size=.35)                  # the corona again: the inner side of the ring burns, the outer one sinks into the dark

    # who flies when
    B = np.array(K.PRINT); nb = len(B); gap = np.diff([*B, B[-1] + 1 / 6]) * (K.frame(1) - K.frame(0)); out = np.clip(np.r_[7.5, np.minimum(gap[:-1], gap[1:]) * 1.5], 2.6, 7.5); out[1:4] = 4.6          # frames it takes to slide out: the first one takes its time
    ns = 1250; n = nb + ns; big = np.arange(n) < nb; born = np.concatenate([K.frame(B) - out, np.sort(K.frame(45.4) + (K.frame(51.7) - K.frame(45.4)) * r.random(ns) ** .68)]); out = np.concatenate([out, np.zeros(ns)]); calm = np.arange(n) < 4; T_ = r.uniform(23, 30, n); T_[:nb] = np.clip(1130 * out[:nb] / 317, 10.5, 18); T_[calm] = 17; start = np.where(big | (born < K.frame(48)) | (r.random(n) < .42), 0., r.uniform(.45, .95, n))
    goal = JOIN + r.normal(0, .15, n); rad = RING + np.clip(r.normal(0, 1, n), -2.2, 2.4) * 31; loose = r.normal(0, 1, n); dist = AWAY * np.exp(r.normal(0, .10, n)); near = np.where(big, NEAR, np.exp(r.uniform(np.log(1.25), np.log(4.2), n))); side = np.where(big, np.where(np.arange(n) % 2, 1, -1) * r.uniform(.45, 1, n), r.normal(0, 1, n))
    axis = unit(np.where(big[:, None], np.stack([np.ones(n), r.normal(0, .35, n), r.normal(0, .35, n)], 1), r.normal(size=(n, 3)))); spin_ = np.where(big, -r.uniform(.13, .24, n), r.uniform(.05, .17, n) * np.where(r.random(n) < .5, 1, -1)); ph = r.uniform(0, 6.3, n); curl = r.uniform(.6, 1.2, n) * np.where(r.random(n) < .7, 1, -1); tilt = np.where(big, 0, r.uniform(0, 6.3, n))
    ang = np.concatenate([[0], np.cumsum(np.interp(np.arange(440, 600, .25), *zip(*TURN)) * .25)]); turned = lambda t: np.interp(t, np.arange(440, 600.1, .25)[:len(ang)], ang)
    up = np.array([-.035, -1.]); half = .078 / NEAR * F; P3 = SUN + rad[:, None] * np.stack([np.cos(goal), np.sin(goal)], 1); tan = np.stack([-np.sin(goal), np.cos(goal)], 1); P0 = np.where(big[:, None], SLOT + up * half, SLOT + np.stack([np.clip(r.normal(0, 20, n), -40, 40) * np.minimum(near / 2, 1), 140 / near + r.uniform(4, 60, n)], 1)); P1 = P0 + np.where(big[:, None], up * np.where(calm, 200, 317 / np.maximum(out, 1) * T_ / 3.9)[:, None], np.stack([side * 34, np.full(n, -300.)], 1)); P2 = P3 - tan * 235
    V, S = sheet("Big", 9, 33, nb, foil("Note", "note_big.png", .62), turned=True); v2, S2 = sheet("Small", 3, 7, ns, leaf("Leaf"), turned=True)          # the shot is shown mirrored, so the print is laid on the other way round
    face = bpy.data.collections.new("Faces"); face.objects.link(S.o); o = lamp("SUN", (1, .95, .88), .75, d=(-.34, 1, .46), angle=.10); o.light_linking.receiver_collection = face          # the pale land in front of them, only for the big notes: their faces are to be read
    slot = np.array([(SLOT[0] - SUN[0]) / F * NEAR, NEAR, -(SLOT[1] - SUN[1]) / F * NEAR]); o = lamp("POINT", (1, .80, .52), .42, at=tuple(slot + (.01, -.085, -.004)), shadow_soft_size=.012); o.light_linking.receiver_collection = face          # the light in the phone's edge: strong at the foot of a note, gone at its head
    def pose(t, tb):                                          # small notes at time t, big ones at time tb: the shutter is quicker for what we are to read
        t = np.where(big, tb, t); a = t - born; f = np.maximum(a - out, 0)
        u = np.clip(f / T_, 0, 1); s = start + (1 - start) * np.where(calm, .15 * u + 1.6 * u * u - .75 * u ** 3, 1.3 * u - .56 * u * u + .26 * u ** 3); c = 1 - s; p = (c ** 3)[:, None] * P0 + (3 * c * c * s)[:, None] * P1 + (3 * c * s * s)[:, None] * P2 + (s ** 3)[:, None] * P3; hump = R.smooth((s - np.where(big, .04, .13)) / .30) * np.sqrt(np.maximum(c, 0)); p[:, 0] += side * np.where(big, 88, 44) * hump; p[:, 1] += np.where(big, 0, loose * 22 * hump)
        inside = np.where(big, np.clip(1 - a / np.maximum(out, 1), 0, 1), 0) ** np.where(calm, 1.7, 1); p = p - inside[:, None] * up * 2 * half          # still in the phone: straight along its axis
        w = np.where(big, u ** np.where(calm, 1.3, 1.45), s ** 1.4); e = np.exp(np.log(near) + (np.log(dist) - np.log(near)) * w) * (1 + 1.2 * R.smooth((t - 554) / 22)) + np.where(big, np.minimum(np.maximum(a, 0), out + 6) * .011, 0)          # further away with every moment, so an older note is always behind a younger one; in the whirl everything drifts away from us
        done = f - T_; th = goal + turned(np.maximum(t, born + out + T_)) - turned(born + out + T_); g = R.smooth((t - WHIRL[0]) / (WHIRL[1] - WHIRL[0])); rr = rad + loose * 84 * g; ringed = SUN + rr[:, None] * np.stack([np.cos(th), np.sin(th)], 1); p = np.where((done > 0)[:, None], ringed, p)
        T = np.stack([(p[:, 0] - SUN[0]) / F * e, e, -(p[:, 1] - SUN[1]) / F * e], 1); live = a > 0; size = np.where(live, np.where(start > 0, R.smooth(a / 6), 1.), 0.); free = R.smooth(f / 7); go = R.smooth(f / 4.5); X_, Y_, Z_ = (np.tile(q, (n, 1)) for q in ([1., 0, 0], [0., 1, 0], [0., 0, 1]))
        tumble = R.spin(axis, spin_ * np.maximum(f - np.where(big, 3, 0), 0) + tilt); tip = R.spin(X_, np.where(big, -.10 * (1 - inside) - 1.05 * go, 0)); roll = R.spin(Y_, np.where(big, -.035 + side * .62 * go - .28 * R.smooth((f - 3) / 8), 0)); yaw = R.spin(Z_, np.where(big, side * .55 * go * np.sin(.5 + f * .16), 0)); rot = roll @ tumble @ tip @ yaw @ R.frames_from(Z_, (0, -1, 0))
        Y, X = V[None, :, 1] / .078, V[None, :, 0] / .033; g = free[:nb, None]; q = a[:nb, None]; came = 1 - inside[:nb, None]; foot = .078 - .156 * came; h = np.maximum(V[None, :, 1] - foot, 0); k = 4. + 6.5 * came + X * .9 * np.sin(ph[:nb, None])          # what is out of the phone rolls back in an arc, as paper does that has just been wound off, one side a little more than the other
        arc_y, arc_z = np.minimum(V[None, :, 1], foot) + np.sin(k * h) / k, -(1 - np.cos(k * h)) / k; wave = curl[:nb, None] * .024 * (Y ** 2 - .35) + .0085 * np.sin(Y * 2.7 - q * .50 + ph[:nb, None]) + .0062 * X * np.sin(Y * 1.6 + q * .33 + ph[:nb, None])          # in the air: a bend, a wave that runs through the sheet, a twist
        vb = np.repeat(V[None], nb, 0); vb[..., 2] = arc_z * (1 - g) + wave * g - .0022 * (X ** 2 - .4); vb[..., 1] = arc_y * (1 - g) + V[None, :, 1] * .89 * g; S.pose(rot[:nb], T[:nb], size[:nb], vb)
        Y, X = v2[None, :, 1] / .078, v2[None, :, 0] / .033; vs = np.repeat(v2[None], ns, 0); vs[..., 2] = curl[nb:, None] * .019 * (Y ** 2 - .35) + .008 * np.sin(Y * 2.2 + ph[nb:, None] + t[nb:, None] * .3) + .005 * X * np.sin(Y * 1.5 + ph[nb:, None] * 2 + t[nb:, None] * .22); S2.pose(rot[nb:], T[nb:], size[nb:], vs)
    return pose
SLIT, YAW, DEEP = np.array([861., 1418.5]), -math.radians(12.8), 1.58           # middle of the slot in the top of the monitor, its slope, and a distance at which a note is 178 pixels wide: ten less at each end than the slot
PULL = np.array([379., 491.])                                       # the eclipse as it stands in these two shots
def till(foil, leaf, sheet, lamp):
    """Every note is a mosaic of small flakes. It slides out of the slot, tips back, is drawn towards the eclipse, and flake after flake lets go, the nearest corner first, and flies ahead as gold dust."""
    B = [K.frame(b) for b, *_ in K.BANK if b >= K.CUTS["reel"]]; n = len(B); born = np.array(B) - 4.5; r = np.random.default_rng(5); nx, ny = 56, 24; wide, high = .156, .066
    X0, Y0 = np.meshgrid((np.arange(nx) + .5) / nx - .5, (np.arange(ny) + .5) / ny - .5); X0, Y0 = X0.ravel() * wide, Y0.ravel() * high; m = nx * ny; cx, cy = np.array([-1, 1, 1, -1]) * wide / nx / 2, np.array([-1, -1, 1, 1]) * high / ny / 2; vx, vy = X0[:, None] + cx, Y0[:, None] + cy          # the middle of every flake, and its corners
    v = np.stack([vx, vy, 0 * vx], -1).reshape(-1, 3); S = R.Swarm("Note", v, np.arange(m * 4).reshape(-1, 4), n, [foil("Wide", "note_wide.png", .62)], [0] * m, np.stack([v[:, 0] / wide + .5, v[:, 1] / high + .5], -1), (1, 1, np.zeros(n, int))); gold = R.mat("Dust", "#E8A840", .32); b = next(k for k in gold.node_tree.nodes if k.type == "BSDF_PRINCIPLED"); b.inputs["Metallic"].default_value = 1; b.inputs["Emission Color"].default_value = (1, .56, .17, 1); b.inputs["Emission Strength"].default_value = 1.5; D = R.Swarm("Dust", v, np.arange(m * 4).reshape(-1, 4), n, [gold], [0] * m)
    ph = r.uniform(0, 6.3, n); side = np.where(np.arange(n) % 2, 1, -1) * r.uniform(.5, 1, n); at = lambda p, e: np.stack([(p[..., 0] - SUN[0]) / F * e, e, -(p[..., 1] - SUN[1]) / F * e], -1); spot = at(SLIT[None], np.array([DEEP]))[0]
    first = (.62 * (X0 / wide + .5) + .38 * (.5 - Y0 / high))[None]; go_ = 7.5 + 11.5 * first + r.normal(0, 1.1, (n, m)) + 1.6 * np.sin(X0[None] * 90 + ph[:, None]) * np.sin(Y0[None] * 130 + 2 * ph[:, None]); life = 10 + 24 * r.random((n, m)) ** 1.6; push = r.uniform(.7, 1.35, (n, m)); drift = r.normal(0, 1, (n, m, 2)); axis = unit(r.normal(size=(n * m, 3))); rate = r.uniform(.25, .8, n * m) * np.where(r.random(n * m) < .5, 1, -1)
    lamp("SUN", (1, .95, .88), 2.0, d=(.35, .55, -.75), angle=.25); lamp("SUN", (.80, .88, 1), 1.5, d=(.55, .8, .10), angle=.3); lamp("SUN", (1, .92, .78), 1.4, d=(-.3, .8, .45), angle=.3); lamp("POINT", (1, .66, .28), .075, at=tuple(spot + (0, -.05, -.012)), shadow_soft_size=.02)          # the eclipse, the laptop on the left, the pale land, and the amber light in the slot
    def paper(a):                                             # the whole note a frames after it began to come out: turn, place, and the height of the bend at x, y
        g = np.maximum(a - 5.5, 0); k = R.smooth(g / 7); came = 1 - np.clip(1 - a / 4.8, 0, 1) ** 1.6; d = PULL - SLIT; d = d / np.hypot(*d); hop = 2.3 * g ** 1.62; e = DEEP * (1 + .045 * g * k); half = high / 2 / DEEP * F
        p = SLIT + np.stack([np.zeros(n), half * (1 - 2 * came)], 1) + hop[:, None] * (d + np.stack([.25 * (1 - k), 0 * k], 1)) + np.stack([side * 9 * k * np.sin(g * .3), 0 * k], 1); z = lambda q: np.tile(np.array([q]), (n, 1))
        rot = R.spin(z((0., 1, 0)), -YAW * (1 - .5 * k) - .30 * k + side * .12 * k) @ R.spin(z((1., 0, 0)), -.12 * came - (.085 * g + .10 * np.sin(g * .5 + ph)) * k) @ R.spin(z((0., 0, 1)), side * .20 * k * np.sin(.6 + g * .22)) @ R.frames_from(z((0., 0, 1)), (0, -1, 0))
        def bend(x, y):
            s_ = [slice(None)] + [None] * (x.ndim - 1); foot = (high / 2 - high * came)[tuple(s_)]; q, kk = a[tuple(s_)], k[tuple(s_)]; f_ = ph[tuple(s_)]; h = np.maximum(y - foot, 0); X, Y = x / .078, y / .033; return -5.5 * h ** 2 * (1 - .6 * kk) + (.35 + .65 * kk) * (.0060 * np.sin(X * 2.6 - q * .42 + f_) + .0034 * (X ** 2 - .4) * np.sin(f_ * 3) + .0022 * Y * np.sin(X * 1.6 + q * .3))
        return rot, at(p, e), bend, e
    def pose(t, tb):
        a = tb - born; rot, T, bend, e = paper(a); xy = np.broadcast_to(np.stack([vx, vy], -1), (n, m, 4, 2)); co = np.concatenate([xy, bend(xy[..., 0], xy[..., 1])[..., None]], -1); whole = np.einsum("nij,nmkj->nmki", rot, co) + T[:, None, None]; alive = (a > 0) & (a < 60); tau = (t - born)[:, None] - go_; off = tau > 0; nowhere = np.array([0., -5, 0]); dust = np.tile(nowhere, (n, m, 4, 1))
        if off.any():                                         # flakes that have let go: from where the note was at that moment they fly on by themselves
            i, j = np.nonzero(off & (tau < life) & alive[:, None]); u = tau[i, j]; q = u / life[i, j]; c = np.zeros((len(i), 3))
            for one in np.unique(i):                                    # the note's pose at the time each of its flakes let go, from a table
                w = i == one; tt = np.arange(5, 30, .5); A = np.full((n,), 0.); P_ = []
                for x in tt: A[:] = x; rr, TT, bb, _ = paper(A); jj = j[w]; loc = np.stack([X0[jj], Y0[jj], bb(np.broadcast_to(X0[jj], (n, len(jj))), np.broadcast_to(Y0[jj], (n, len(jj))))[one]], -1); P_.append(loc @ rr[one].T + TT[one])
                P_ = np.stack(P_); s_ = np.clip((go_[one, j[w]] - 5) / .5, 0, len(tt) - 1.001); lo = s_.astype(int); fr = (s_ - lo)[:, None]; idx = np.arange(w.sum()); c[w] = P_[lo, idx] * (1 - fr) + P_[lo + 1, idx] * fr
            ee = c[:, 1]; px = SUN + np.stack([c[:, 0], -c[:, 2]], 1) / ee[:, None] * F; d = PULL - px; L = np.hypot(*d.T)[:, None]; d = d / L; nrm = np.stack([-d[:, 1], d[:, 0]], 1); far = (7. * u + 1.05 * u ** 1.9) * push[i, j]; sway = drift[i, j, 0] * 2.0 * u + 10 * np.sin(u * .35 + px[:, 0] * .02 + ph[i]) * np.minimum(u / 8, 1)
            px = px + d * np.minimum(far, L[:, 0] * .94)[:, None] + nrm * sway[:, None]; ee = ee * (1 + .055 * u); c = at(px, ee); g = i * m + j; spin_ = R.spin(axis[g], rate[g] * u); corner = np.stack([cx, cy, 0 * cx], -1)[None] * ((1 - q) ** .7 * 1.35)[:, None, None]
            dust[i, j] = np.einsum("aij,akj->aki", spin_ @ rot[i], np.broadcast_to(corner, (len(i), 4, 3))) + c[:, None]
        whole[off | ~alive[:, None]] = nowhere; [q.pose(np.broadcast_to(np.eye(3), (n, 3, 3)), np.zeros((n, 3)), np.ones(n), w.reshape(n, -1, 3)) for q, w in ((S, whole), (D, dust))]
    return pose
def main():
    a = argparse.ArgumentParser(); a.add_argument("--scene", default="ring", choices=list(BOX)); a.add_argument("--frames"); a.add_argument("--sub", type=int); a.add_argument("--part", default="0/1"); a = a.parse_args(sys.argv[sys.argv.index("--") + 1:]); out = os.environ["PROMO_WORK"] + f"/film/night/{dict(ring='notes', till='till')[a.scene]}/"; os.makedirs(out, exist_ok=True); a.frames = a.frames or SPAN[a.scene]; a.sub = a.sub or SUB[a.scene]
    pose = globals()[a.scene](*stage(BOX[a.scene])); rd = bpy.context.scene.render
    p, m = map(int, a.part.split("/")); fs = [x for q in a.frames.split(",") for x in range(int(q.split("-")[0]), int(q.split("-")[-1]) + 1)]; tmp = f"{out}_{os.getpid()}.exr"
    for fr in fs[p::m]:
        acc = None
        for k in range(a.sub):
            o = (k + .5) / a.sub - .5; pose(fr + o * .5, fr + o * .18); rd.filepath = tmp; bpy.ops.render.render(write_still=True); im = bpy.data.images.load(tmp); q = np.empty(im.size[0] * im.size[1] * 4, np.float32); im.pixels.foreach_get(q); q = q.reshape(im.size[1], im.size[0], 4)[::-1]; bpy.data.images.remove(im); acc = q if acc is None else acc + q
        np.save(f"{out}{fr:04d}.npy", (acc / a.sub).astype(np.float16))
    os.remove(tmp); print("DONE", p, flush=True)
if __name__ == "__main__": main()
