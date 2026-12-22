"""The two web pages the film's agents have built: Okra Club's shop and Queuebird's inbox. Usage: shop.py PROPS OKRA_WORKSPACE QUEUEBIRD_WORKSPACE"""
import sys, os
from PIL import Image
props, okra, queue = sys.argv[1:]
im = Image.open(f"{props}/shirts_tex.png").convert("RGBA"); w, h = im.width / 4, im.height / 3; os.makedirs(f"{okra}/shop/tees", exist_ok=True)
TEES = [(3, 0, "Panther", 38), (1, 1, "Moon", 36), (3, 1, "Koi", 38), (0, 1, "Bolt", 36), (0, 2, "Cactus king", 34), (1, 0, "Melting sun", 36)]
for x, y, name, _ in TEES:
    c = im.crop((round(x * w), round(y * h), round((x + 1) * w), round((y + 1) * h))); c = c.crop(c.getbbox()); c.thumbnail((480, 480), Image.LANCZOS); c.save(f"{okra}/shop/tees/{name.split()[0].lower()}.png")
cards = "".join(f'<a class="tee"><img src="tees/{n.split()[0].lower()}.png" alt=""><b>{n}</b><span>${p}</span></a>' for *_, n, p in TEES)
open(f"{okra}/shop/index.html", "w").write(f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Okra Club</title><style>
body{{margin:0;background:#f4ead6;color:#17261c;font:600 13px -apple-system,sans-serif}}header{{display:flex;align-items:baseline;justify-content:space-between;padding:12px 16px 4px}}
h1{{margin:0;font:900 26px/1 -apple-system,sans-serif;letter-spacing:-.04em;color:#174a2c}}header span{{background:#174a2c;color:#f4ead6;border-radius:20px;padding:5px 11px}}
main{{display:grid;grid-template-columns:repeat(3,1fr);gap:8px;padding:8px 16px 16px}}.tee{{display:grid;grid-template-columns:1fr auto;gap:0 6px;background:#fffaf0;border-radius:8px;padding:8px}}.tee img{{grid-column:1/-1;width:100%;aspect-ratio:1;object-fit:contain}}.tee span{{color:#c2541b}}
</style></head><body><header><h1>Okra Club</h1><span>Bag 2</span></header><main>{cards}</main></body></html>""")
rows = [("Ada", "Where is my order?", "Answered in 4 s"), ("Tomas", "Can I change my plan?", "Answered in 6 s"), ("Mei", "Refund for March", "Refunded"), ("Jonas", "Login code never came", "Answered in 3 s"), ("Priya", "Do you ship to Goa?", "Answered in 5 s")]
os.makedirs(f"{queue}/site", exist_ok=True)
open(f"{queue}/site/index.html", "w").write("""<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Queuebird</title><style>
body{margin:0;background:#fff;color:#10233f;font:500 13px -apple-system,sans-serif}header{display:flex;align-items:center;gap:8px;padding:11px 16px;background:#dcebff}h1{margin:0;font:800 20px/1 -apple-system,sans-serif;letter-spacing:-.03em}header i{margin-left:auto;font-style:normal;font-weight:700;color:#0b6b3a}
.m{display:grid;grid-template-columns:30px 1fr auto;gap:0 10px;align-items:center;padding:9px 16px;border-bottom:1px solid #e3ebf5}.m u{width:30px;height:30px;border-radius:50%;background:#2f6fe0;color:#fff;display:grid;place-items:center;font-weight:800;text-decoration:none}.m b{display:block}.m s{color:#0b6b3a;text-decoration:none;font-weight:700}
</style></head><body><header><h1>Queuebird</h1><i>Queue: 0</i></header>""" + "".join(f'<div class="m"><u>{n[0]}</u><div><b>{n}</b>{q}</div><s>{a}</s></div>' for n, q, a in rows) + "</body></html>")
