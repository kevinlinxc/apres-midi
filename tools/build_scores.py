"""Engrave the Debussy scores as one long line of music and map every note to its place on it.

Input: Mutopia LilyPond sources in tools/sources (public domain).
Output, per song, in PianoVision/ApresData/Scores/<id>/:
  strip-N.png   the engraved ribbon cut into tiles
  score.json    notes (onset, duration, midi, tied) with x/y on the ribbon, bars, tile sizes
"""
import json, re, subprocess, sys, shutil
from fractions import Fraction
from pathlib import Path
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent
OUT = ROOT.parent / "PianoVision" / "ApresData" / "Scores"
WORK = ROOT / "work"

SONGS = {
    "clair-de-lune": dict(src="debussy_Ste_Bergamesq_Clair.ly", title="Clair de Lune", tempo_bpm=50, beat=Fraction(3, 8)),
    "arabesque-1": dict(src="debussy_Arabesque_1.ly", title="Arabesque No. 1", tempo_bpm=72, beat=Fraction(1, 2)),
}

PAPER = r"""
\paper {
  page-breaking = #ly:one-line-breaking
  indent = 0
  left-margin = 4
  right-margin = 4
  top-margin = 2
  bottom-margin = 2
  oddHeaderMarkup = ##f
  evenHeaderMarkup = ##f
  oddFooterMarkup = ##f
  evenFooterMarkup = ##f
  bookTitleMarkup = ##f
  scoreTitleMarkup = ##f
}
"""


def strip_block(text, keyword):
    """Remove every top-level `keyword { ... }` block."""
    while True:
        i = text.find(keyword + " {")
        if i < 0:
            i = text.find(keyword + "{")
        if i < 0:
            return text
        depth, j = 0, text.index("{", i)
        while True:
            if text[j] == "{": depth += 1
            elif text[j] == "}":
                depth -= 1
                if depth == 0: break
            j += 1
        text = text[:i] + text[j + 1:]


def patch(src: str) -> str:
    text = src.replace(r"\pointAndClickOff", r"\pointAndClickOn")
    text = strip_block(text, r"\paper")
    text = re.sub(r"\\(pageBreak|break)\b", "", text)
    text = text.replace(r"\whiteout", "")  # draws as a black box in the SVG
    text = text.replace(r'\include "english.ly"',
                        r'\include "english.ly"' + "\n" + r'\include "' + str(ROOT / "notelog.ly") + '"\n' + PAPER, 1)
    return text


def engrave(song_id, cfg):
    WORK.mkdir(exist_ok=True)
    ly = WORK / f"{song_id}.ly"
    ly.write_text(patch((ROOT / "sources" / cfg["src"]).read_text()))
    for old in WORK.glob(f"{song_id}*.svg"): old.unlink()
    proc = subprocess.run(["lilypond", "-dbackend=svg", "-dcrop", "-o", str(WORK / song_id), str(ly)],
                          capture_output=True, text=True)
    if proc.returncode:
        print(proc.stderr[-3000:]); sys.exit(1)
    notes = []
    for line in proc.stderr.splitlines():
        if not line.startswith("NOTE|"): continue
        _, mom, dur, midi, tied, bar, ln, col, voice = line.split("|")
        main, grace = mom.split("@")
        notes.append(dict(t=Fraction(main), grace=Fraction(grace), dur=Fraction(dur), midi=int(midi),
                          tied=tied == "1", bar=int(bar), line=int(ln), col=int(col), voice=voice))
    svgs = sorted(WORK.glob(f"{song_id}*.svg"))
    return ly, notes, svgs




def parse_svg(svg_path):
    """Noteheads (with time and pitch) and the drawing's size in staff units."""
    text = svg_path.read_text()
    m = re.search(r'viewBox="([-\d.]+) ([-\d.]+) ([-\d.]+) ([-\d.]+)"', text)
    vx, vy, vw, vh = map(float, m.groups())
    heads = []
    for m in re.finditer(r'<g class="nh" data-midi="(-?\d+)" data-t="([^"]+)" data-g="([^"]+)">\s*<a [^>]*>\s*'
                         r'<g transform="translate\(([-\d.]+), ([-\d.]+)\)">', text):
        midi, t, g, x, y = m.groups()
        heads.append(dict(midi=int(midi), t=Fraction(t), grace=Fraction(g), x=float(x) - vx + 0.6, y=float(y) - vy))
    return heads, (vw, vh)


def build_song(song_id, cfg, render_px_height=420):
    ly, notes, svgs = engrave(song_id, cfg)
    cropped = WORK / f"{song_id}.cropped.svg"
    heads, (vw, vh) = parse_svg(cropped)
    scale = render_px_height / vh
    head_at = {}
    for h in heads:
        head_at.setdefault((h["t"], h["grace"], h["midi"]), h)

    # A note that a tie carries over is not played again.
    tie_ends = {(n["t"] + n["dur"], n["midi"]) for n in notes if n["tied"] and n["grace"] == 0}
    played = {}
    for n in notes:
        if n["grace"] == 0 and (n["t"], n["midi"]) in tie_ends:
            continue
        key = (n["t"], n["grace"], n["midi"])
        if key in played:
            played[key]["dur"] = max(played[key]["dur"], n["dur"])
            continue
        h = head_at.get(key)
        played[key] = dict(n, x=(h["x"] if h else None), y=(h["y"] if h else None))

    seconds_per_whole = 60 / cfg["tempo_bpm"] / float(cfg["beat"])
    out_notes = []
    for (t, g, midi), n in sorted(played.items(), key=lambda kv: kv[0]):
        onset = float(t) + float(g) * 0.5  # grace moments are negative: play just before the beat
        out_notes.append(dict(midi=midi, beat=round(onset, 6), time=round(onset * seconds_per_whole, 4),
                              duration=round(float(n["dur"]) * seconds_per_whole, 4), bar=n["bar"],
                              x=round(n["x"] * scale, 1) if n["x"] is not None else None,
                              y=round(n["y"] * scale, 1) if n["y"] is not None else None))
    missing = sum(1 for n in out_notes if n["x"] is None)
    for n in out_notes:
        if n["x"] is None:
            near = min((m for m in out_notes if m["x"] is not None), key=lambda m: abs(m["beat"] - n["beat"]))
            n["x"], n["y"] = near["x"], render_px_height / 2

    width_px = int(round(vw * scale))
    return dict(id=song_id, title=cfg["title"], heightPx=render_px_height, widthPx=width_px,
                notes=out_notes), cropped, missing


def render_tiles(svg_path, dest, width_px, height_px, tile=2048):
    from playwright.sync_api import sync_playwright
    dest.mkdir(parents=True, exist_ok=True)
    for old in dest.glob("strip-*.png"): old.unlink()
    svg = svg_path.read_text()
    svg = re.sub(r'width="[^"]+" height="[^"]+"', f'width="{width_px}" height="{height_px}"', svg, count=1)
    svg = svg.replace('"currentColor"', '"#1d1a16"')
    page = f'<html><body style="margin:0;background:transparent">{svg}</body></html>'
    tiles = []
    with sync_playwright() as p:
        b = p.chromium.launch(channel="chrome")
        pg = b.new_page(viewport=dict(width=min(tile, width_px), height=height_px))
        pg.set_content(page)
        x, i = 0, 0
        while x < width_px:
            w = min(tile, width_px - x)
            pg.screenshot(path=str(dest / f"strip-{i}.png"), clip=dict(x=x, y=0, width=w, height=height_px),
                          omit_background=True, full_page=True)
            tiles.append(w)
            x += w; i += 1
        b.close()
    return tiles


if __name__ == "__main__":
    only = sys.argv[1:]
    for sid, cfg in SONGS.items():
        if only and sid not in only: continue
        data, svg, missing = build_song(sid, cfg)
        dest = OUT / sid
        data["tiles"] = render_tiles(svg, dest, data["widthPx"], data["heightPx"])
        (dest / "score.json").write_text(json.dumps(data, indent=1))
        bars = max(n["bar"] for n in data["notes"])
        print(f"{sid}: {len(data['notes'])} notes, {bars} bars, {missing} without heads, {len(data['tiles'])} tiles, {data['widthPx']}px")
