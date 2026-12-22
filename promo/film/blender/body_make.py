"""One-off: builds assets/knight.npz from the MPFB add-on: a grown man's body with real bone lengths, skin weights and nothing else (no head, no hands).

blender -b -P promo/film/blender/body_make.py -- OUT.npz [stature in metres]
He stands at the origin on z = 0 and looks along +Y, his right hand towards +X. body.py poses him."""
import bpy, sys, importlib, numpy as np
out, tall = sys.argv[sys.argv.index("--") + 1], float((sys.argv[sys.argv.index("--") + 2:] or [1.80])[0])
for o in list(bpy.data.objects): bpy.data.objects.remove(o)
HS = importlib.import_module("bl_ext.blender_org.mpfb.services.humanservice").HumanService
TS = importlib.import_module("bl_ext.blender_org.mpfb.services.targetservice").TargetService
d = TS.get_default_macro_info_dict(); d.update(gender=1.0, age=.55, muscle=.78, weight=.52, height=.62, proportions=.75)
man = HS.create_human(scale=.1, macro_detail_dict=d, mask_helpers=True, detailed_helpers=True, extra_vertex_groups=True, feet_on_ground=False)
rig = HS.add_builtin_rig(man, "game_engine"); bpy.context.view_layer.objects.active = man
for o in bpy.data.objects: o.select_set(o == man)
if man.data.shape_keys: bpy.ops.object.shape_key_remove(all=True, apply_mix=True)
bones = [b.name for b in rig.data.bones]; names = {g.index: g.name for g in man.vertex_groups}; helper = {i for i, n in names.items() if n in ("HelperGeometry", "JointCubes")}
me = man.data; n = len(me.vertices); co = np.empty(3 * n); me.vertices.foreach_get("co", co); co = co.reshape(-1, 3); W = np.zeros((n, len(bones))); skin = np.ones(n, bool)
for v in me.vertices:
    for g in v.groups:
        if g.group in helper: skin[v.index] = False
        elif names[g.group] in bones: W[v.index, bones.index(names[g.group])] = g.weight
B = rig.data.bones; M = np.array(rig.matrix_world); at = lambda p: M[:3, :3] @ np.array(p) + M[:3, 3]; head, tail = np.array([at(b.head_local) for b in B]), np.array([at(b.tail_local) for b in B])
co = co @ np.array(man.matrix_world)[:3, :3].T + np.array(man.matrix_world)[:3, 3]; lo, hi = co[skin, 2].min(), co[skin, 2].max(); k = tall / (hi - lo); turn = np.array([-1, -1, 1]) * k
fit = lambda p: (p - [0, 0, lo]) * turn; print("STATURE", round(hi - lo, 3), "->", tall, "bones", len(bones))
main = np.argmax(W, 1); off = [i for i, b in enumerate(bones) if b.startswith(("head", "hand", "thumb", "index", "middle", "ring", "pinky"))]; skin &= (W.sum(1) > 0) & ~np.isin(main, off)
new = np.cumsum(skin) - 1; F = np.array([[new[i] for i in p.vertices] for p in me.polygons if len(p.vertices) == 4 and all(skin[i] for i in p.vertices)]); W = W[skin]; W /= W.sum(1, keepdims=True)
np.savez(out, co=fit(co[skin]), faces=F, W=W.astype(np.float32), bones=np.array(bones), parent=np.array([bones.index(b.parent.name) if b.parent else -1 for b in B]), head=fit(head), tail=fit(tail))
for i, b in enumerate(bones):
    if not b.startswith(("thumb", "index", "middle", "ring", "pinky")): print(f"{b:16s} {np.round(fit(head[i]), 3)} {np.round(fit(tail[i]), 3)} len {np.linalg.norm(fit(tail[i]) - fit(head[i])):.3f}")
print("VERTS", skin.sum(), "FACES", len(F))
