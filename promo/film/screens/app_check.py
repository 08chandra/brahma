"""How close is the laptop's app to the real one? Measures replica.png against real.png (from app_check.mjs), region by region.
   python app_check.py DIR        writes DIR/side.png and DIR/diff.png; exits 1 if a region is far off"""
import io, sys
import cv2, numpy as np
from PIL import Image, ImageCms
D = sys.argv[1]
def srgb(p):                                                    # screenshots carry the display's profile
    im = Image.open(p); icc = im.info.get("icc_profile"); im = im.convert("RGB")
    return im if not icc else ImageCms.profileToProfile(im, ImageCms.ImageCmsProfile(io.BytesIO(icc)), ImageCms.createProfile("sRGB"))
A, B = (np.asarray(srgb(f"{D}/{n}.png")).astype(np.float32) for n in ("real", "replica"))
def ssim(a, b):
    a, b = (cv2.GaussianBlur(cv2.cvtColor(x.astype(np.uint8), cv2.COLOR_RGB2GRAY).astype(np.float32), (0, 0), 1.2) for x in (a, b)); g = lambda x: cv2.GaussianBlur(x, (0, 0), 6); ma, mb = g(a), g(b)
    va, vb, c = g(a * a) - ma * ma, g(b * b) - mb * mb, g(a * b) - ma * mb; return float((((2 * ma * mb + 6.5) * (2 * c + 58.5)) / ((ma * ma + mb * mb + 6.5) * (va + vb + 58.5))).mean())
R = dict(top_bar=(0, 0, 2560, 140), rail=(0, 140, 106, 1662), sidebar=(106, 140, 546, 1662), results=(556, 728, 2560, 942), preview=(556, 948, 1476, 1460), agent_map=(1478, 948, 2552, 1460), activity_header=(556, 1478, 2552, 1534))
bad = 0
for n, (x0, y0, x1, y1) in R.items():
    a, b = A[y0:y1, x0:x1], B[y0:y1, x0:x1]; d = np.abs(a - b).max(-1); s = ssim(a, b); bad += s < .85
    fa, fb = (np.median(x.reshape(-1, 3), 0) for x in (a, b)); print(f"{n:16s} similarity {s:.3f}   pixels off by more than 40/255: {100 * (d > 40).mean():4.1f} %   ground real {fa.round().astype(int)} replica {fb.round().astype(int)}")
cv2.imwrite(f"{D}/side.png", cv2.cvtColor(np.vstack([A, np.full((16, A.shape[1], 3), 255, np.float32), B]).astype(np.uint8), cv2.COLOR_RGB2BGR)); cv2.imwrite(f"{D}/diff.png", np.abs(A - B).max(-1).clip(0, 85).astype(np.uint8) * 3); sys.exit(bool(bad))
