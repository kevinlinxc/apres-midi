#!/usr/bin/env python3
"""Draws the Après-midi logo: an impressionist afternoon sky and water, a sun dabbed in paint, and
a golden brush thread rising out of a piano key into the sun (the same thing the app does).

Writes the three visionOS icon layers (back / middle / front) into the asset catalog, plus a
flattened icon and a wordmark lockup in tools/logo/. Needs rsvg-convert, Pillow and macOS's Didot font.

    python3 tools/make_icon.py
"""
import json
import math
import random
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "tools" / "logo"
STACK = ROOT / "PianoVision" / "Assets.xcassets" / "AppIcon.solidimagestack"
S = 1024
HORIZON = 600
SUN = (512, 430)
rng = random.Random(1874)  # the year of the first Impressionist exhibition


def lerp(a, b, t):
    return a + (b - a) * t


def mix(c1, c2, t):
    return "#%02x%02x%02x" % tuple(round(lerp(int(c1[i:i + 2], 16), int(c2[i:i + 2], 16), t)) for i in (1, 3, 5))


def jitter(colour, amount):
    r, g, b = (int(colour[i:i + 2], 16) for i in (1, 3, 5))
    d = lambda v: max(0, min(255, v + rng.randint(-amount, amount)))
    return "#%02x%02x%02x" % (d(r), d(g), d(b))


def dab(x, y, length, width, angle, colour, opacity):
    """One short brush mark: a tapered lozenge with rounded ends."""
    hl, hw = length / 2, width / 2
    path = (f"M{-hl},0 C{-hl * 0.6},{-hw * 1.1} {hl * 0.5},{-hw} {hl},{-hw * 0.15} "
            f"C{hl * 1.05},{hw * 0.3} {hl * 0.4},{hw} {-hl * 0.55},{hw * 0.85} Z")
    return (f'<path d="{path}" fill="{colour}" fill-opacity="{opacity:.2f}" '
            f'transform="translate({x:.1f},{y:.1f}) rotate({angle:.1f})"/>')


def bezier(p, t):
    (x0, y0), (x1, y1), (x2, y2), (x3, y3) = p
    u = 1 - t
    return (u ** 3 * x0 + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t ** 3 * x3,
            u ** 3 * y0 + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t ** 3 * y3)


def stroke(points, width, colour, opacity=1.0, taper=(0.15, 0.35), offset=0.0, samples=90):
    """A calligraphic stroke along a cubic Bezier, swelling in the middle and tapering at both ends."""
    left, right = [], []
    for i in range(samples + 1):
        t = i / samples
        x, y = bezier(points, t)
        x2, y2 = bezier(points, min(t + 1e-3, 1)) if t < 1 else bezier(points, t)
        xa, ya = bezier(points, max(t - 1e-3, 0))
        dx, dy = (x2 - xa), (y2 - ya)
        n = math.hypot(dx, dy) or 1
        nx, ny = -dy / n, dx / n
        a, b = taper
        w = width * min(1, t / a if a else 1, (1 - t) / b if b else 1) ** 0.7
        x, y = x + nx * offset, y + ny * offset
        left.append((x + nx * w / 2, y + ny * w / 2))
        right.append((x - nx * w / 2, y - ny * w / 2))
    pts = left + right[::-1]
    d = "M" + " L".join(f"{px:.1f},{py:.1f}" for px, py in pts) + " Z"
    return f'<path d="{d}" fill="{colour}" fill-opacity="{opacity:.2f}"/>'


def svg(body, defs=""):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}" viewBox="0 0 {S} {S}">'
            f"<defs>{defs}</defs>{body}</svg>")


# --- Back: afternoon sky over water, all in broken colour -------------------------------------

def back_layer():
    sky = [(0, "#9d8fc9"), (0.45, "#d9a9c0"), (0.8, "#f4c89b"), (1, "#f9dcae")]
    water = [(0, "#e7b996"), (0.25, "#8c8fbf"), (1, "#3f4f8a")]
    stops = lambda s: "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in s)
    defs = (f'<linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">{stops(sky)}</linearGradient>'
            f'<linearGradient id="water" x1="0" y1="0" x2="0" y2="1">{stops(water)}</linearGradient>')
    body = [f'<rect width="{S}" height="{HORIZON}" fill="url(#sky)"/>',
            f'<rect y="{HORIZON}" width="{S}" height="{S - HORIZON}" fill="url(#water)"/>']
    # Sky: loose diagonal dabs, the colour of the sky behind them, a little off.
    for _ in range(900):
        x, y = rng.uniform(-30, S + 30), rng.uniform(-30, HORIZON + 10)
        t = y / HORIZON
        base = mix("#9d8fc9", "#d9a9c0", t / 0.45) if t < 0.45 else mix("#d9a9c0", "#f4c89b", (t - 0.45) / 0.55)
        body.append(dab(x, y, rng.uniform(34, 70), rng.uniform(10, 18), rng.uniform(-35, -10),
                        jitter(base, 26), rng.uniform(0.35, 0.7)))
    # Water: flat, horizontal strokes, stretched wider the nearer they are.
    for _ in range(800):
        y = rng.uniform(HORIZON - 4, S + 20)
        t = (y - HORIZON) / (S - HORIZON)
        base = mix("#e7b996", "#8c8fbf", t / 0.25) if t < 0.25 else mix("#8c8fbf", "#3f4f8a", (t - 0.25) / 0.75)
        body.append(dab(rng.uniform(-40, S + 40), y, rng.uniform(50, 110) * (0.7 + t), rng.uniform(7, 13) * (0.8 + t),
                        rng.uniform(-4, 4), jitter(base, 24), rng.uniform(0.35, 0.65)))
    return svg("".join(body), defs)


# --- Middle: the sun and its broken reflection ------------------------------------------------

def middle_layer():
    cx, cy = SUN
    body = [f'<circle cx="{cx}" cy="{cy}" r="150" fill="#ffcf8a" fill-opacity="0.22"/>',
            f'<circle cx="{cx}" cy="{cy}" r="104" fill="#ffd9a0" fill-opacity="0.3"/>']
    # The disc, built from curved dabs swirling round the centre.
    for _ in range(260):
        r = 86 * math.sqrt(rng.random())
        a = rng.uniform(0, math.tau)
        x, y = cx + r * math.cos(a), cy + r * math.sin(a)
        colour = jitter(mix("#ffe3a1", "#f2853a", r / 86), 18)
        body.append(dab(x, y, rng.uniform(26, 44), rng.uniform(10, 16), math.degrees(a) + 90,
                        colour, rng.uniform(0.75, 0.95)))
    # Reflection: a column of short orange strokes on the water, breaking up as it comes near.
    for i in range(16):
        y = HORIZON + 22 + i * 24 + rng.uniform(-5, 5)
        spread = 60 + i * 9
        for _ in range(2 if i > 6 else 3):
            body.append(dab(cx + rng.uniform(-spread, spread) * 0.55, y, rng.uniform(46, 96) * (1 - i / 28),
                            rng.uniform(9, 14), rng.uniform(-3, 3), jitter("#f6923f", 20), 0.85 - i * 0.03))
    return svg("".join(body))


# --- Front: a few piano keys, and a golden thread rising from one into the sun ----------------

def front_layer():
    body = []
    kw, kh, keys = 64, 176, 7
    x0, y0 = (S - kw * keys) / 2, 738
    body.append(f'<rect x="{x0 - 10}" y="{y0 - 12}" width="{kw * keys + 20}" height="{kh + 22}" rx="22" '
                f'fill="#15172b" fill-opacity="0.92"/>')
    for i in range(keys):
        lit = i == 3
        body.append(f'<rect x="{x0 + i * kw + 3}" y="{y0}" width="{kw - 6}" height="{kh}" rx="9" '
                    f'fill="{"#ffe6b0" if lit else "#f7f1e6"}"/>')
    for i in (1, 2, 4, 5, 6):  # black keys sit between white keys: C# D#, F# G# A#
        body.append(f'<rect x="{x0 + i * kw - 19}" y="{y0}" width="38" height="{kh * 0.58}" rx="7" fill="#15172b"/>')
    # The thread: from the lit key (F) up into the sun, swelling like a loaded brush.
    start = (x0 + 3.5 * kw, y0 + 8)
    path = (start, (start[0] + 150, start[1] - 150), (SUN[0] - 190, SUN[1] + 150), (SUN[0] + 8, SUN[1] + 40))
    body.append(stroke(path, 64, "#f8c35c", 0.35, taper=(0.12, 0.3)))
    body.append(stroke(path, 42, "#ffd77a", 1.0, taper=(0.1, 0.3)))
    for off, w, c, o in ((-11, 7, "#fff3cf", 0.85), (6, 5, "#e8a23c", 0.7), (14, 4, "#fff6dc", 0.6)):
        body.append(stroke(path, w, c, o, taper=(0.14, 0.38), offset=off))
    # Glow where the thread leaves the key.
    body.insert(1, f'<ellipse cx="{start[0]}" cy="{y0 + 4}" rx="70" ry="24" fill="#ffd77a" fill-opacity="0.45"/>')
    return svg("".join(body))


def render(svg_text, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    src = path.with_suffix(".svg")
    src.write_text(svg_text)
    subprocess.run(["rsvg-convert", "-w", str(S), "-h", str(S), "-o", str(path), str(src)], check=True)
    src.unlink()


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")


def main():
    layers = {"Back": back_layer(), "Middle": middle_layer(), "Front": front_layer()}
    tmp = OUT / "layers"
    images = {}
    for name, text in layers.items():
        png = tmp / f"{name.lower()}.png"
        render(text, png)
        img = Image.open(png).convert("RGBA")
        if name == "Back":  # the back layer must be opaque
            img = Image.alpha_composite(Image.new("RGBA", img.size, "#3f4f8a"), img).convert("RGB")
        images[name] = img
        imageset = STACK / f"{name}.solidimagestacklayer" / "Content.imageset"
        imageset.mkdir(parents=True, exist_ok=True)
        img.save(imageset / f"{name.lower()}.png")
        write_json(imageset / "Contents.json", {
            "images": [{"filename": f"{name.lower()}.png", "idiom": "vision", "scale": "2x"}],
            "info": {"author": "xcode", "version": 1}})
        write_json(STACK / f"{name}.solidimagestacklayer" / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    write_json(STACK / "Contents.json", {
        "info": {"author": "xcode", "version": 1},
        "layers": [{"filename": f"{n}.solidimagestacklayer"} for n in ("Front", "Middle", "Back")]})
    write_json(STACK.parent / "Contents.json", {"info": {"author": "xcode", "version": 1}})

    # Flattened, circle-masked preview of how it sits on the Home View.
    flat = images["Back"].convert("RGBA")
    for name in ("Middle", "Front"):
        flat = Image.alpha_composite(flat, images[name])
    mask = Image.new("L", (S * 4, S * 4), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, S * 4 - 1, S * 4 - 1), fill=255)
    mask = mask.resize((S, S), Image.LANCZOS)
    round_icon = Image.new("RGBA", (S, S))
    round_icon.paste(flat, mask=mask)
    round_icon.save(OUT / "app-icon.png")
    flat.convert("RGB").save(OUT / "app-icon-square.png")

    # Wordmark lockup: icon beside "Après-midi" in Didot italic, as on the home screen.
    W, H = 2400, 760
    canvas = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    canvas.paste(round_icon.resize((600, 600), Image.LANCZOS), (80, 80), round_icon.resize((600, 600), Image.LANCZOS))
    font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Didot.ttc", 300, index=1)  # Didot Italic
    ImageDraw.Draw(canvas).text((740, H // 2), "Après-midi", font=font, fill="#2b2d4a", anchor="lm")
    canvas.crop(canvas.getbbox()).save(OUT / "logo-lockup.png")
    for f in tmp.iterdir():
        f.unlink()
    tmp.rmdir()


if __name__ == "__main__":
    main()
