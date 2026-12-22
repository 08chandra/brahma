"""Cuts the three white pigeons, filmed one above the other on black (clip/doves_1.mp4), into birds that can be put anywhere: plate/doves.npy
(bird, frame, 400, 540, RGBA), half size, solid, the breast always in the same place. comp.py sends them out of the windows."""
import cv2, json, numpy as np
from plates import frames, N
SEED, BOX = [(430, 380), (528, 930), (560, 1480)], (540, 400)          # a point on each breast in the first picture; size of a cutting
def outline(l, a, c):
    solid = (l > 20).astype(np.uint8); cnt = [k for k in cv2.findContours(solid, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0] if cv2.contourArea(k) > 4000]; k = min(cnt, key=lambda k: -cv2.pointPolygonTest(k, (float(c[0]), float(c[1])), True))
    m = np.zeros(l.shape, np.uint8); cv2.drawContours(m, [k], -1, 255, -1); n, lab, st, _ = cv2.connectedComponentsWithStats((cv2.GaussianBlur(a.max(-1), (0, 0), 1.6) < 7).astype(np.uint8) & (m > 0)); m[np.isin(lab, [j for j in range(1, n) if st[j, 4] > 90])] = 0; return m          # everything inside the outline is bird, shadows too, but the black between a wing and the tail is night
def main():
    F = np.stack(list(frames(f"{N}clip/doves_1.mp4")))[..., ::-1]; n = len(F); out = np.zeros((3, n, BOX[1], BOX[0], 4), np.uint8); L = [cv2.GaussianBlur(a.max(-1), (0, 0), .8).astype(np.float32) for a in F]; C = np.zeros((3, n, 2), np.float32); O = [[None] * n for _ in SEED]
    for b, c in enumerate(np.float32(SEED)):
        for f in range(n):
            m = O[b][f] = outline(L[f], F[f], c); core = cv2.erode(m, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (91, 91))); M = cv2.moments(core if core.any() else m); C[b, f] = np.float32([M["m10"], M["m01"]]) / M["m00"]; c = .8 * c + .2 * C[b, f] if f else C[b, f]          # the breast is the thickest part of a bird
        C[b] = np.stack([np.convolve(np.pad(C[b][:, j], 15, "edge"), np.hanning(31) / np.hanning(31).sum(), "valid") for j in (0, 1)], 1)          # the bird itself is calm, not nailed down
        for f in range(n):
            l, a, m = L[f], F[f], O[b][f]; inner = cv2.GaussianBlur(cv2.erode(m, np.ones((7, 7), np.uint8)).astype(np.float32) / 255, (0, 0), 2.2); al = np.maximum(np.clip((l - 5) / 38, 0, 1) * (cv2.dilate(m, np.ones((7, 7), np.uint8)) > 0), inner); x = np.arange(1080); al = al * np.minimum(1, np.minimum(x + 1, 1080 - x) / 34.)          # soft at the very edge, solid inside; a wing tip that reaches the edge of the picture fades instead of being cut
            q = np.dstack([np.clip(a.astype(np.float32) / np.maximum(al, .25)[..., None], 0, 255) * al[..., None], al * 255]); T = np.float32([[.5, 0, BOX[0] / 2 - C[b, f, 0] / 2], [0, .5, BOX[1] / 2 - C[b, f, 1] / 2]])
            q = cv2.warpAffine(cv2.GaussianBlur(q, (0, 0), .7), T, BOX, flags=cv2.INTER_LINEAR); q[..., :3] = q[..., :3] / np.maximum(q[..., 3:] / 255, 1e-3); out[b, f] = np.clip(q, 0, 255).round()
    small = np.stack([[cv2.resize(np.where(q[..., 3:] > 127, q[..., :3], 0), (90, 67), interpolation=cv2.INTER_AREA).astype(np.float32) for q in b] for b in out]); loop = []
    for b in small: d = {(i, j): sum(abs(b[i + k] - b[j + k]).mean() for k in (-2, 0, 2)) for i in range(3, 60) for j in range(i + 45, min(i + 112, n - 3))}; loop.append([int(v) for v in min(d, key=d.get)]); print("a wingbeat repeats from", loop[-1], "off by", round(float(min(d.values())) / 3, 2), "of 255")
    json.dump(loop, open(N + "plate/doves.json", "w")); np.save(N + "plate/doves.npy", out); print(out.shape, "a breast moves at most", [round(float(np.linalg.norm(np.diff(C[b], axis=0), axis=1).max()), 1) for b in range(3)], "px a picture")
if __name__ == "__main__": main()
