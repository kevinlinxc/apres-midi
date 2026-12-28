"""Engrave the Debussy scores as ordinary printed pages for practice mode.

Input: the same Mutopia LilyPond sources as build_scores.py (public domain), engraved with their own
page layout.
Output, per song: PianoVision/ApresData/Scores/<id>/page-N.png (N from 1).

    python3 tools/build_pages.py
"""
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
OUT = ROOT.parent / "PianoVision" / "ApresData" / "Scores"
WORK = ROOT / "work" / "pages"

SONGS = {
    "clair-de-lune": "debussy_Ste_Bergamesq_Clair.ly",
    "arabesque-1": "debussy_Arabesque_1.ly",
}
DPI = 180  # sharp enough to read in a large window without making the app heavy


def build(song_id, source):
    work = WORK / song_id
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    proc = subprocess.run(["lilypond", "--png", f"-dresolution={DPI}", "-o", str(work / "page"),
                           str(ROOT / "sources" / source)], capture_output=True, text=True)
    if proc.returncode:
        print(proc.stderr[-3000:])
        sys.exit(1)
    pages = sorted(work.glob("page*.png"), key=lambda p: int("".join(c for c in p.stem if c.isdigit()) or 1))
    dest = OUT / song_id
    for old in dest.glob("page-*.png"):
        old.unlink()
    for n, page in enumerate(pages, start=1):
        # Flatten onto white and strip the alpha channel to keep the files small.
        subprocess.run(["magick", str(page), "-background", "white", "-alpha", "remove", "-alpha", "off",
                        "-colors", "16", "-strip", str(dest / f"page-{n}.png")], check=True)
    print(f"{song_id}: {len(pages)} pages")


if __name__ == "__main__":
    for song_id, source in SONGS.items():
        build(song_id, source)
