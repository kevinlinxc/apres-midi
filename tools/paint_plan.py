"""Work out how to paint a Monet as an ordered list of brush strokes, grouped by paint colour.

Loosely follows how the paintings were made: a toned ground, broad block-in strokes of the big
colour masses, then smaller and smaller strokes, with the brightest accents (the sun, the lily
flowers) last. Stroke placement is Hertzmann's painterly algorithm: each layer adds curved strokes
wherever the canvas still differs from a blurred copy of the painting, following the direction of
the brushwork (perpendicular to the colour gradient, horizontal where the surface is flat water).

Output PianoVision/ApresData/Paintings/<id>/plan.json:
  size: [w, h] of the planning canvas
  ground: [r, g, b] starting canvas colour
  palette: [{rgb, strokes: [[layer, width, r, g, b, alpha, x0, y0, x1, y1, ...], ...]}] dark to light
and painting.jpg (the finished painting, shown after the last note).
"""
import json, sys
from pathlib import Path
import numpy as np
import cv2
from sklearn.cluster import KMeans

ROOT = Path(__file__).resolve().parent
OUT = ROOT.parent / "PianoVision" / "ApresData" / "Paintings"

PAINTINGS = {
    "impression-sunrise": dict(src="impression-sunrise.jpg", title="Impression, Sunrise", year="1872",
                               ground=(176, 168, 152), radii=[40, 24, 14, 8, 4], horizontal_bias=0.5),
    "water-lilies": dict(src="water-lilies.jpg", title="Water Lilies", year="1906",
                         ground=(205, 205, 200), radii=[40, 24, 14, 8, 4], horizontal_bias=0.35),
}
WORK_W = 900
PALETTE_SIZE = 9


def plan(cfg, seed=7):
    rng = np.random.default_rng(seed)
    img = cv2.imread(str(ROOT / "paintings" / cfg["src"]))[:, :, ::-1]
    h = int(img.shape[0] * WORK_W / img.shape[1])
    img = cv2.resize(img, (WORK_W, h), interpolation=cv2.INTER_AREA).astype(np.float32)
    canvas = np.empty_like(img); canvas[:] = cfg["ground"]
    strokes = []
    for layer, R in enumerate(cfg["radii"]):
        ref = cv2.GaussianBlur(img, (0, 0), sigmaX=max(R * 0.5, 1))
        lum = cv2.cvtColor(ref.astype(np.uint8), cv2.COLOR_RGB2GRAY).astype(np.float32)
        gx = cv2.Sobel(lum, cv2.CV_32F, 1, 0, ksize=5)
        gy = cv2.Sobel(lum, cv2.CV_32F, 0, 1, ksize=5)
        # Smooth the gradient field so strokes flow instead of jittering.
        gx = cv2.GaussianBlur(gx, (0, 0), R); gy = cv2.GaussianBlur(gy, (0, 0), R)
        mag = np.hypot(gx, gy)
        thresh = 18 if layer else 0
        diff = np.linalg.norm(canvas - ref, axis=2)
        cells = [(y, x) for y in range(0, h, R) for x in range(0, WORK_W, R)]
        rng.shuffle(cells)
        layer_strokes = []
        for (cy, cx) in cells:
            patch = diff[cy:cy + R, cx:cx + R]
            if patch.size == 0 or patch.mean() < thresh: continue
            iy, ix = np.unravel_index(np.argmax(patch), patch.shape)
            y0, x0 = cy + iy, cx + ix
            color = ref[y0, x0]
            pts = [(x0, y0)]
            x, y = float(x0), float(y0)
            dx0, dy0 = 0.0, 0.0
            max_len = 10 if layer < 3 else 6
            for i in range(max_len):
                xi, yi = int(np.clip(x, 0, WORK_W - 1)), int(np.clip(y, 0, h - 1))
                if i > 1 and np.linalg.norm(ref[yi, xi] - color) > np.linalg.norm(ref[yi, xi] - canvas[yi, xi]): break
                g = mag[yi, xi]
                # Brush runs along edges (perpendicular to the gradient); flat areas get horizontal strokes.
                if g < 1e-3: dx, dy = 1.0, 0.0
                else: dx, dy = -gy[yi, xi] / g, gx[yi, xi] / g
                w = min(g / (cfg["horizontal_bias"] * 400 + 1e-6), 1)
                dx, dy = w * dx + (1 - w) * 1.0, w * dy
                n = np.hypot(dx, dy) or 1; dx, dy = dx / n, dy / n
                if dx * dx0 + dy * dy0 < 0: dx, dy = -dx, -dy
                dx, dy = 0.5 * dx + 0.5 * dx0 if i else dx, 0.5 * dy + 0.5 * dy0 if i else dy
                n = np.hypot(dx, dy) or 1; dx, dy = dx / n, dy / n
                x, y = x + R * dx, y + R * dy
                if not (0 <= x < WORK_W and 0 <= y < h): break
                pts.append((x, y)); dx0, dy0 = dx, dy
            jitter = rng.normal(0, 4 + R * 0.15, 3)
            c = np.clip(color + jitter, 0, 255)
            alpha = 0.75 if layer == 0 else 0.9
            layer_strokes.append((layer, R, c, alpha, pts))
        for s in layer_strokes:
            draw(canvas, s)
        strokes += layer_strokes
        err = np.abs(canvas - img).mean()
        print(f"  layer {layer} R={R}: {len(layer_strokes)} strokes, mean error {err:.1f}")
    return img, canvas, strokes


def draw(canvas, stroke, scale=1.0):
    layer, R, c, alpha, pts = stroke
    over = canvas.copy()
    p = np.array([[x * scale, y * scale] for x, y in pts], np.int32).reshape(-1, 1, 2) if len(pts) > 1 else None
    width = max(int(R * scale * 1.6), 1)
    if p is None:
        cv2.circle(over, (int(pts[0][0] * scale), int(pts[0][1] * scale)), width // 2, c.tolist(), -1, cv2.LINE_AA)
    else:
        cv2.polylines(over, [p], False, c.tolist(), width, cv2.LINE_AA)
    cv2.addWeighted(over, alpha, canvas, 1 - alpha, 0, dst=canvas)


def hilbert(x, y, order=6):
    """Index along a Hilbert curve over a 2^order grid, so nearby strokes stay together."""
    n = 1 << order
    d, s = 0, n >> 1
    while s:
        rx = 1 if x & s else 0
        ry = 1 if y & s else 0
        d += s * s * ((3 * rx) ^ ry)
        if ry == 0:
            if rx == 1: x, y = n - 1 - x, n - 1 - y
            x, y = y, x
        s >>= 1
    return d


def build(pid, cfg):
    print(pid)
    img, canvas, strokes = plan(cfg)
    h = img.shape[0]
    colors = np.array([s[2] for s in strokes])
    lab = cv2.cvtColor(colors.reshape(-1, 1, 3).astype(np.uint8), cv2.COLOR_RGB2LAB).reshape(-1, 3).astype(np.float32)
    km = KMeans(PALETTE_SIZE, n_init=4, random_state=0).fit(lab)
    centers = cv2.cvtColor(km.cluster_centers_.reshape(-1, 1, 3).clip(0, 255).astype(np.uint8), cv2.COLOR_LAB2RGB).reshape(-1, 3)
    order = np.argsort(km.cluster_centers_[:, 0])  # dark to light
    palette = []
    for ci in order:
        members = [s for s, lbl in zip(strokes, km.labels_) if lbl == ci]
        # Coarse to fine, and within a layer sweep across the canvas so each note's share of strokes
        # lands as one patch instead of being sprinkled everywhere.
        cell = WORK_W / 64
        members.sort(key=lambda s: (s[0], hilbert(int(min(s[4][0][0] / cell, 63)), int(min(s[4][0][1] / cell, 63)))))
        palette.append(dict(rgb=centers[ci].tolist(), strokes=[
            [s[0], round(float(s[1]) * 1.6, 1), *[int(v) for v in s[2]], float(s[3]), *[round(float(v), 1) for p in s[4] for v in p]]
            for s in members]))
    dest = OUT / pid; dest.mkdir(parents=True, exist_ok=True)
    (dest / "plan.json").write_text(json.dumps(dict(id=pid, title=cfg["title"], year=cfg["year"], size=[WORK_W, h],
                                                    ground=list(cfg["ground"]), palette=palette), separators=(",", ":")))
    full = cv2.imread(str(ROOT / "paintings" / cfg["src"]))
    full = cv2.resize(full, (2048, int(full.shape[0] * 2048 / full.shape[1])), interpolation=cv2.INTER_AREA)
    cv2.imwrite(str(dest / "painting.jpg"), full, [cv2.IMWRITE_JPEG_QUALITY, 88])
    thumb = cv2.resize(full, (640, int(full.shape[0] * 640 / full.shape[1])), interpolation=cv2.INTER_AREA)
    cv2.imwrite(str(dest / "thumb.jpg"), thumb, [cv2.IMWRITE_JPEG_QUALITY, 85])
    preview = ROOT / "work" / f"{pid}-strokes.png"
    cv2.imwrite(str(preview), np.concatenate([img, canvas], axis=1)[:, :, ::-1].astype(np.uint8))
    print(f"  {len(strokes)} strokes, palette sizes {[len(p['strokes']) for p in palette]} -> {preview}")


if __name__ == "__main__":
    for pid, cfg in PAINTINGS.items():
        if len(sys.argv) > 1 and pid not in sys.argv[1:]: continue
        build(pid, cfg)
