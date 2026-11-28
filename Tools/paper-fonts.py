#!/usr/bin/env python3
"""Install Geist Pixel Square and Circle as families of their own, for Paper.

Geist Pixel ships five shapes (Square, Circle, Grid, Line, Triangle) under one
typographic family at one weight. Paper picks a font by family and weight, so it
cannot tell the shapes apart and falls back to a system font. This writes a copy
of each shape SigmaFlow uses with the grouping removed:

    Geist Pixel Square   (GeistPixelSquare-Design.ttf)  the --font-pixel token
    Geist Pixel Circle   (GeistPixelCircle-Design.ttf)  the --font-pixel-accent token

into ~/Library/Fonts, beside the originals, which are left alone. Quit and reopen
Paper afterwards: it reads the font list only at launch. Undo by deleting the two
*-Design.ttf files. Needs fontTools (pip install fonttools).

    python3 Tools/paper-fonts.py
"""

from pathlib import Path

from fontTools.ttLib import TTFont

REPO = Path(__file__).resolve().parent.parent
SOURCE = REPO / "Resources" / "Fonts"
FONTS = Path.home() / "Library" / "Fonts"


def install(shape: str) -> Path:
    font = TTFont(SOURCE / f"GeistPixel-{shape}.ttf")
    names = font["name"]
    family = f"Geist Pixel {shape}"
    for record in list(names.names):
        typographic = record.nameID in (16, 17)
        old_mac = record.platformID == 1 and record.nameID in (1, 2, 3, 4, 6)
        if typographic or old_mac:
            names.removeNames(nameID=record.nameID, platformID=record.platformID)
    windows = (3, 1, 0x409)
    names.setName(family, 1, *windows)
    names.setName("Regular", 2, *windows)
    names.setName(f"{family} Regular", 3, *windows)
    names.setName(family, 4, *windows)
    names.setName(f"GeistPixel{shape}-Regular", 6, *windows)
    out = FONTS / f"GeistPixel{shape}-Design.ttf"
    font.save(out)
    return out


if __name__ == "__main__":
    for shape in ("Square", "Circle"):
        print("installed", install(shape))
    print("Quit and reopen Paper so it sees them.")
