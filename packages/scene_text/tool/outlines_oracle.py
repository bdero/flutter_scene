"""Prints every glyph's outline of a font with fontTools, one line per glyph,
in the format tool/dump_outlines.dart prints. A test oracle, never a
dependency.

    python3 tool/outlines_oracle.py <font> [face index]
"""
import sys

from fontTools.pens.basePen import BasePen
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._g_l_y_f import Glyph


def n(v):
    r = round(v * 1000) / 1000
    return str(int(r)) if r == int(r) else repr(r)


class TextPen(BasePen):
    def __init__(self, glyph_set=None):
        super().__init__(glyph_set)
        self.parts = []

    def _moveTo(self, p):
        self.parts.append(f"M {n(p[0])} {n(p[1])}")

    def _lineTo(self, p):
        self.parts.append(f"L {n(p[0])} {n(p[1])}")

    def _qCurveToOne(self, c, p):
        self.parts.append(f"Q {n(c[0])} {n(c[1])} {n(p[0])} {n(p[1])}")

    def _curveToOne(self, a, b, p):
        self.parts.append(
            f"C {n(a[0])} {n(a[1])} {n(b[0])} {n(b[1])} {n(p[0])} {n(p[1])}")

    def _closePath(self):
        self.parts.append("Z")

    def _endPath(self):
        self.parts.append("Z")


def main():
    font = TTFont(sys.argv[1], fontNumber=int(sys.argv[2]) if len(sys.argv) > 2 else 0,
                  lazy=True)
    glyf = font["glyf"] if "glyf" in font else None
    glyph_set = font.getGlyphSet() if glyf is None else None
    order = font.getGlyphOrder()
    out = []
    for gid, name in enumerate(order):
        pen = TextPen(glyph_set)
        if glyf is None:
            glyph_set[name].draw(pen)
        else:
            coords, ends, flags = glyf[name].getCoordinates(glyf)
            if ends:
                g = Glyph()
                g.numberOfContours = len(ends)
                g.coordinates = coords
                g.endPtsOfContours = list(ends)
                g.flags = flags
                g.program = None
                g.draw(pen, glyf)
        out.append(f"{gid} {' '.join(pen.parts)}".rstrip())
    sys.stdout.write("\n".join(out) + "\n")


if __name__ == "__main__":
    main()
