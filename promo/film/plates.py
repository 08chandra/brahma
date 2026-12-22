"""Decodes the filmed clips once into plain arrays (plate/NAME.npy, frames x 1920 x 1080 x 3, RGB bytes) so that every worker can read any frame at once.
   python plates.py [NAME=clip.mp4 ...]"""
import cv2, numpy as np, os, sys
N = os.environ["PROMO_WORK"] + "/film/night/"; CLIPS = dict(vigil="vigil_1", boot="boot_1", reel="reel_1", okra="okra_1", cash="cash_k1", end="end_1")          # the portrait and the birds are decoded by clean.py and doves.py
def frames(p):
    c = cv2.VideoCapture(p)
    while True:
        ok, a = c.read()
        if not ok: return
        assert a.shape == (1920, 1080, 3), a.shape; yield a[..., ::-1]
def load(n): return np.load(f"{N}plate/{n}.npy", mmap_mode="r")
if __name__ == "__main__":
    os.makedirs(N + "plate", exist_ok=True); todo = dict(x.split("=") for x in sys.argv[1:]) or CLIPS
    for n, c in todo.items(): a = np.stack(list(frames(f"{N}clip/{c}.mp4"))); np.save(f"{N}plate/{n}.npy", a); print(n, a.shape)
