"""The glyphs of the menus, lists and toolbars, and the map that puts them in place of the
pictures stored in the .lfm forms. Run through tools/make_icons.py."""
import hashlib
import os
import re
import struct
import zlib
from io import BytesIO

from PIL import Image, ImageDraw

U = 16                       # grid units per glyph unit: a glyph is 16 x 16 units
N = 16 * U
SIZE = 32                    # stored size; the program scales it down to 16 and 24
TONES = ('gtText', 'gtDanger', 'gtSuccess', 'gtAccent', 'gtInfo')

# the component palette of the form designer keeps its pictures: they are its vocabulary
SKIP_FORMS = ('formdesignerunit.lfm',)

# pictures appended to a list for code that used to load its own: autorun\savesession.lua refers
# to them by index (38 load, 39 save)
EXTRA = {'TMainForm.mfImageList': ['download', 'export']}


# ---- drawing --------------------------------------------------------------------------------------

class Pen:
    """One colour layer. Coordinates and widths are in glyph units (0..16)."""

    def __init__(self):
        self.image = Image.new('L', (N, N), 0)
        self.d = ImageDraw.Draw(self.image)

    @staticmethod
    def _p(point):
        return (point[0] * U, point[1] * U)

    def line(self, *points, w=1.4, on=255):
        pts = [self._p(p) for p in points]
        width = int(round(w * U))
        self.d.line(pts, fill=on, width=width, joint='curve')
        for x, y in (pts[0], pts[-1]):
            self.d.ellipse((x - width / 2, y - width / 2, x + width / 2 - 1, y + width / 2 - 1), fill=on)

    def poly(self, *points, on=255):
        self.d.polygon([self._p(p) for p in points], fill=on)

    def rect(self, x0, y0, x1, y1, r=1, w=1.4, fill=False, on=255):
        half = w / 2
        box = ((x0 - half) * U, (y0 - half) * U, (x1 + half) * U - 1, (y1 + half) * U - 1)
        if fill:
            self.d.rounded_rectangle((x0 * U, y0 * U, x1 * U - 1, y1 * U - 1), radius=r * U, fill=on)
        else:
            self.d.rounded_rectangle(box, radius=(r + half) * U, outline=on, width=int(round(w * U)))

    def circle(self, x, y, r, w=1.4, fill=False, on=255):
        if fill:
            self.d.ellipse(((x - r) * U, (y - r) * U, (x + r) * U - 1, (y + r) * U - 1), fill=on)
        else:
            half = w / 2
            self.d.ellipse(((x - r - half) * U, (y - r - half) * U, (x + r + half) * U - 1, (y + r + half) * U - 1),
                           outline=on, width=int(round(w * U)))

    def arc(self, x, y, r, start, end, w=1.4, on=255):
        """Degrees clockwise from three o'clock."""
        half = w / 2
        self.d.arc(((x - r - half) * U, (y - r - half) * U, (x + r + half) * U - 1, (y + r + half) * U - 1),
                   start, end, fill=on, width=int(round(w * U)))

    def head(self, x, y, direction, s=3.0, w=1.4):
        """An open arrow head with its tip at x, y."""
        dx, dy = {'u': (0, 1), 'd': (0, -1), 'l': (1, 0), 'r': (-1, 0)}[direction]
        side = (dy, dx)
        self.line((x + s * (dx + side[0]), y + s * (dy + side[1])), (x, y),
                  (x + s * (dx - side[0]), y + s * (dy - side[1])), w=w)

    def clear_circle(self, x, y, r):
        self.circle(x, y, r, fill=True, on=0)

    def clear_rect(self, x0, y0, x1, y1):
        self.rect(x0, y0, x1, y1, r=0, fill=True, on=0)


class Glyph:
    def __init__(self):
        self.pens = {}

    def __call__(self, tone='gtText'):
        if tone not in self.pens:
            self.pens[tone] = Pen()
        return self.pens[tone]


GLYPHS = {}


def glyph(function):
    GLYPHS[function.__name__.rstrip('_')] = function
    return function


# ---- shared parts ---------------------------------------------------------------------------------

def page(p, x0=2.5, y0=1.5, x1=11.5, y1=14.5):
    p.line((x0, y0), (x1 - 3, y0), (x1, y0 + 3), (x1, y1), (x0, y1), (x0, y0))


def lens(p, x, y, r, handle=(14.5, 14.5), w=1.4):
    p.clear_circle(x, y, r + 1.4)
    p.circle(x, y, r, w=w)
    d = r * 0.71 + 0.5
    p.line((x + d, y + d), handle, w=2.0)


def folder_shape(p, top=3):
    p.line((1.5, 13), (1.5, top), (5.5, top), (7, top + 2), (12.5, top + 2), (12.5, 7.5))
    p.line((1.5, 13), (3.7, 7.5), (15, 7.5), (12.8, 13), (1.5, 13))


def disk_shape(p, x0=2, y0=2, x1=14, y1=14):
    p.line((x0, y0), (x1 - 3, y0), (x1, y0 + 3), (x1, y1), (x0, y1), (x0, y0))
    p.rect(x0 + 3, y1 - 5, x1 - 3, y1, r=0, w=1.2)
    p.line((x0 + 3, y0 + 0.5), (x0 + 3, y0 + 3.3), (x1 - 4, y0 + 3.3), (x1 - 4, y0 + 0.5), w=1.2)


def window_shape(p, x0=1.5, y0=2.5, x1=14.5, y1=13.5):
    p.rect(x0, y0, x1, y1, r=0.5)
    p.line((x0, y0 + 3), (x1, y0 + 3))


def plus(p, x, y, r=3, w=1.8):
    p.line((x - r, y), (x + r, y), w=w)
    p.line((x, y - r), (x, y + r), w=w)


def badge(p, x=11.8, y=11.8):
    """Room for a small mark in the lower right corner."""
    p.clear_circle(x, y, 4.6)


def pencil(p, x0, y0, x1, y1):
    p.line((x0, y0), (x1, y1), w=4.6, on=0)
    p.line((x0 + 1.2, y0 - 1.2), (x1, y1), w=2.4)
    p.poly((x0 - 0.6, y0 + 0.6), (x0 + 0.1, y0 - 2.2), (x0 + 2.2, y0 - 0.1))


def chip_shape(p, x0=3.5, y0=3.5, x1=12.5, y1=12.5):
    p.rect(x0, y0, x1, y1, r=0.5)
    for k in (0.25, 0.75):
        x = x0 + (x1 - x0) * k
        y = y0 + (y1 - y0) * k
        p.line((x, y0 - 2), (x, y0), w=1.2)
        p.line((x, y1), (x, y1 + 2), w=1.2)
        p.line((x0 - 2, y), (x0, y), w=1.2)
        p.line((x1, y), (x1 + 2, y), w=1.2)


def clock_shape(p, x=8, y=8, r=6):
    p.circle(x, y, r)
    p.line((x, y - r * 0.55), (x, y), (x + r * 0.45, y + r * 0.3), w=1.2)


def bug_shape(p, x=8, y=9, s=1.0):
    p.circle(x, y + 0.6 * s, 3.4 * s)
    p.circle(x, y - 3.8 * s, 1.5 * s, fill=True)
    for dy in (-1.6, 1.0, 3.4):
        p.line((x - 3.6 * s, y + dy * s), (x - 6 * s, y + (dy - 0.6) * s), w=1.2)
        p.line((x + 3.6 * s, y + dy * s), (x + 6 * s, y + (dy - 0.6) * s), w=1.2)


# ---- files and the table --------------------------------------------------------------------------

@glyph
def remove(g):
    p = g('gtDanger')
    p.line((4, 4), (12, 12), w=2.0)
    p.line((12, 4), (4, 12), w=2.0)


@glyph
def edit(g):
    p = g()
    page(p, 2, 1.5, 11, 14.5)
    pencil(p, 7, 11.5, 14, 4.5)


@glyph
def replace(g):
    p = g()
    p.line((2, 5), (13, 5))
    p.head(13.5, 5, 'r')
    p.line((14, 11), (3, 11))
    p.head(2.5, 11, 'l')


@glyph
def nop(g):
    p = g()
    w = 1.2
    p.line((1, 11), (1, 5), (4, 11), (4, 5), w=w)
    p.rect(6.4, 5, 9.2, 11, r=1.2, w=w)
    p.line((11.8, 11), (11.8, 5), (14.6, 5), (14.6, 8), (11.8, 8), w=w)


@glyph
def undo(g):
    p = g()
    p.head(2.5, 6, 'l', s=3.4, w=1.6)
    p.line((3, 6), (10, 6), w=1.6)
    p.arc(10, 9.5, 3.5, -90, 90, w=1.6)
    p.line((10, 13), (6, 13), w=1.6)


@glyph
def redo(g):
    p = g()
    p.head(13.5, 6, 'r', s=3.4, w=1.6)
    p.line((13, 6), (6, 6), w=1.6)
    p.arc(6, 9.5, 3.5, 90, 270, w=1.6)
    p.line((6, 13), (10, 13), w=1.6)


@glyph
def goto_code(g):
    p = g()
    p.line((2, 8.5), (2, 14.5), (14, 14.5), (14, 8.5))
    p.line((5, 11.5), (11, 11.5), w=1.2)
    p.line((8, 1.5), (8, 7.5), w=1.6)
    p.head(8, 8, 'd')


@glyph
def goto_window(g):
    p = g()
    p.line((6, 3), (14.5, 3), (14.5, 13), (6, 13))
    p.line((1.5, 8), (9, 8), w=1.6)
    p.head(9.5, 8, 'r')


@glyph
def find_page(g):
    p = g()
    page(p)
    p.line((5, 6), (8.5, 6), w=1.2)
    lens(p, 9.8, 9.8, 3)


@glyph
def add(g):
    plus(g(), 8, 8, 5)


@glyph
def page_add(g):
    p = g()
    page(p)
    badge(p)
    plus(p, 11.8, 11.8)


@glyph
def copy(g):
    p = g()
    p.line((3.5, 11), (2, 11), (2, 2), (10, 2), (10, 3.5))
    p.rect(5.5, 5.5, 14, 14.5, r=0.5)


@glyph
def cut(g):
    p = g()
    p.circle(4.2, 12, 2)
    p.circle(11.8, 12, 2)
    p.line((5.5, 10.4), (12, 2))
    p.line((10.5, 10.4), (4, 2))


@glyph
def paste(g):
    p = g()
    p.line((5.5, 3), (2.5, 3), (2.5, 13), (6, 13))
    p.line((10.5, 3), (11.5, 3), (11.5, 5.5))
    p.rect(5, 1.5, 9, 4, r=0.5, fill=True)
    p.clear_rect(7, 6.5, 15, 15.5)
    p.rect(8, 7.5, 14, 14.5, r=0.3)


@glyph
def select_all(g):
    p = g()
    for x0, x1 in ((1.5, 4), (6.8, 9.2), (12, 14.5)):
        p.line((x0, 1.8), (x1, 1.8), w=1.2)
        p.line((x0, 14.2), (x1, 14.2), w=1.2)
        p.line((1.8, x0), (1.8, x1), w=1.2)
        p.line((14.2, x0), (14.2, x1), w=1.2)
    p.rect(5, 5, 11, 11, r=0.5, fill=True)


@glyph
def save(g):
    disk_shape(g())


@glyph
def save_as(g):
    p = g()
    disk_shape(p, 1.5, 1.5, 12, 12)
    pencil(p, 7.5, 13.5, 14.5, 6.5)


@glyph
def folder(g):
    folder_shape(g())


@glyph
def folder_file(g):
    p = g()
    folder_shape(p)
    p.clear_rect(8, 0, 15, 6.6)
    p.line((9, 6), (9, 1.5), (12, 1.5), (14, 3.5), (14, 6), w=1.2)


@glyph
def folder_up(g):
    p = g()
    folder_shape(p)
    p.clear_rect(8, 0, 16, 7)
    p.line((11.5, 7), (11.5, 2), w=1.6)
    p.head(11.5, 1.6, 'u', s=2.6)


@glyph
def folder_add(g):
    p = g()
    folder_shape(p)
    badge(p, 12, 4.5)
    plus(p, 12, 4)


@glyph
def process(g):
    p = g()
    window_shape(p, 1.5, 2, 13, 12)
    lens(p, 10.3, 10.2, 2.8)


@glyph
def window(g):
    window_shape(g())


@glyph
def window_add(g):
    p = g()
    window_shape(p)
    badge(p)
    plus(p, 11.8, 11.8)


@glyph
def windows(g):
    p = g()
    window_shape(p, 1.5, 1.5, 10.5, 9.5)
    p.clear_rect(4.5, 5, 16, 16)
    window_shape(p, 5.5, 6, 14.5, 14.5)


@glyph
def clear(g):
    p = g()
    p.circle(8, 8, 6)
    p.line((3.9, 3.9), (12.1, 12.1))


@glyph
def arrow_down_right(g):
    p = g()
    p.line((3, 3), (11.5, 11.5), w=1.8)
    p.line((5, 12.5), (12.5, 12.5), (12.5, 5), w=1.8)


@glyph
def gear(g):
    p = g()
    import math
    for k in range(8):
        a = math.radians(45 * k + 22.5)
        p.line((8 + 4.6 * math.cos(a), 8 + 4.6 * math.sin(a)), (8 + 6.6 * math.cos(a), 8 + 6.6 * math.sin(a)), w=2.2)
    p.circle(8, 8, 4.2, w=1.6)
    p.circle(8, 8, 1.4, fill=True)


@glyph
def info(g):
    p = g()
    p.circle(8, 8, 6.3)
    p.circle(8, 4.9, 1.1, fill=True)
    p.line((8, 7.8), (8, 11.4), w=1.8)


@glyph
def help(g):
    p = g()
    p.circle(8, 8, 6.3)
    p.arc(8, 6.4, 2.2, 180, 90)
    p.line((8, 8.6), (8, 9.4))
    p.circle(8, 11.9, 1.0, fill=True)


@glyph
def lock(g):
    p = g()
    p.rect(3, 7.5, 13, 14, r=1)
    p.arc(8, 5.5, 3, 180, 360)
    p.line((5, 5.5), (5, 7.5))
    p.line((11, 5.5), (11, 7.5))
    p.circle(8, 10.7, 1.2, fill=True)


@glyph
def key(g):
    p = g()
    p.circle(4.8, 11, 3)
    p.line((7, 8.8), (14, 1.8))
    p.line((11.3, 4.5), (13.6, 6.8))
    p.line((9.4, 6.4), (11, 8))


@glyph
def lua(g):
    p = g()
    p.circle(7.2, 8.8, 5.8, fill=True)
    p.clear_circle(9.6, 6.4, 1.9)
    p.circle(13.4, 2.6, 1.9, fill=True)


@glyph
def sync(g):
    p = g()
    p.arc(8, 8, 5.4, 200, 335, w=1.6)
    p.arc(8, 8, 5.4, 20, 155, w=1.6)
    p.line((13.4, 1.8), (13.2, 5.8), (9.4, 5.4), w=1.4)
    p.line((2.6, 14.2), (2.8, 10.2), (6.6, 10.6), w=1.4)


@glyph
def power(g):
    p = g()
    p.arc(8, 8.8, 5.3, -55, 235, w=1.6)
    p.line((8, 1.8), (8, 8), w=1.8)


@glyph
def tutorial(g):
    p = g()
    p.line((1, 6), (8, 2.8), (15, 6), (8, 9.2), (1, 6))
    p.line((4, 8), (4, 11.3), (8, 13.3), (12, 11.3), (12, 8))
    p.line((15, 6), (15, 11), w=1.2)


@glyph
def tutorial64(g):
    p = g()
    p.poly((1, 6), (8, 2.8), (15, 6), (8, 9.2))
    p.line((1, 6), (8, 2.8), (15, 6), (8, 9.2), (1, 6))
    p.line((4, 8), (4, 11.3), (8, 13.3), (12, 11.3), (12, 8))
    p.line((15, 6), (15, 11), w=1.2)


@glyph
def camera(g):
    p = g()
    p.rect(1.5, 4.8, 14.5, 13.5, r=1)
    p.line((5, 4.5), (6, 2.5), (10, 2.5), (11, 4.5))
    p.circle(8, 9.2, 2.5)


@glyph
def gamepad(g):
    p = g()
    p.rect(1.5, 4.5, 14.5, 12, r=3.6)
    plus(p, 5, 8.2, 1.7, w=1.2)
    p.circle(10.8, 9.4, 1.0, fill=True)
    p.circle(12.2, 7.2, 1.0, fill=True)


@glyph
def sign(g):
    p = g()
    pencil(p, 3.5, 11, 12.5, 2)
    p.line((2, 14.5), (14, 14.5))


@glyph
def binoculars(g):
    p = g()
    p.circle(4.2, 10.8, 2.8)
    p.circle(11.8, 10.8, 2.8)
    p.line((1.8, 9.2), (4, 2.8), (6.4, 2.8), (6.8, 9.5))
    p.line((14.2, 9.2), (12, 2.8), (9.6, 2.8), (9.2, 9.5))
    p.line((7, 8), (9, 8))


@glyph
def find_asm(g):
    p = g()
    lens(p, 6.8, 6.8, 5)
    p.line((4.4, 5.6), (9.2, 5.6), w=1.2)
    p.line((4.4, 8.2), (7.6, 8.2), w=1.2)


@glyph
def colors(g):
    g('gtDanger').rect(1.5, 1.5, 7.3, 7.3, r=1, fill=True)
    g('gtSuccess').rect(1.5, 8.7, 7.3, 14.5, r=1, fill=True)
    g('gtInfo').rect(8.7, 8.7, 14.5, 14.5, r=1, fill=True)
    g().rect(9.4, 2.2, 13.8, 6.6, r=0.5, w=1.2)


@glyph
def plugin(g):
    p = g()
    p.line((2, 14), (2, 6), (5, 6), (5, 3), (7, 3), (7, 6), (9, 6), (9, 3), (11, 3), (11, 6), (14, 6), (14, 14), (2, 14))


# ---- the debugger ---------------------------------------------------------------------------------

@glyph
def run(g):
    g('gtSuccess').poly((4, 2.5), (14, 8), (4, 13.5))


@glyph
def run_till(g):
    g('gtSuccess').poly((2.5, 3), (11, 8), (2.5, 13))
    g().line((13.5, 3), (13.5, 13), w=1.8)


@glyph
def run_unhandled(g):
    g('gtDanger').poly((4, 2.5), (14, 8), (4, 13.5))


@glyph
def stop(g):
    g('gtDanger').rect(3.5, 3.5, 12.5, 12.5, r=1, fill=True)


@glyph
def pause(g):
    p = g()
    p.rect(4, 3, 6.6, 13, r=0.5, fill=True)
    p.rect(9.4, 3, 12, 13, r=0.5, fill=True)


@glyph
def step_into(g):
    p = g()
    p.line((8, 1.5), (8, 8), w=1.6)
    p.head(8, 8.8, 'd', s=3.2, w=1.6)
    p.circle(8, 13, 1.8, fill=True)


@glyph
def step_out(g):
    p = g()
    p.line((8, 9), (8, 2.5), w=1.6)
    p.head(8, 1.6, 'u', s=3.2, w=1.6)
    p.circle(8, 13, 1.8, fill=True)


@glyph
def step_over(g):
    p = g()
    p.arc(8, 8.5, 5, 180, 355, w=1.6)
    p.line((14.4, 4.6), (13.2, 8.8), (9.2, 7.4), w=1.5)
    p.circle(8, 12.8, 1.8, fill=True)


@glyph
def breakpoint_(g):
    g('gtDanger').circle(8, 8, 5, fill=True)


@glyph
def break_dot(g):
    p = g('gtDanger')
    p.circle(8, 8, 6)
    p.circle(8, 8, 2.8, fill=True)


@glyph
def breakpoint_current(g):
    g('gtDanger').circle(8, 8, 6.5, fill=True)
    g('gtDanger').poly((4, 6.6), (8, 6.6), (8, 4), (12.6, 8), (8, 12), (8, 9.4), (4, 9.4), on=0)
    g('gtText').poly((4, 6.6), (8, 6.6), (8, 4), (12.6, 8), (8, 12), (8, 9.4), (4, 9.4))


@glyph
def current(g):
    g('gtAccent').poly((2, 5.8), (8, 5.8), (8, 2.5), (14.5, 8), (8, 13.5), (8, 10.2), (2, 10.2))


@glyph
def line_dot(g):
    g('gtInfo').circle(8, 8, 3.5, fill=True)


@glyph
def breakpoint_list(g):
    for y in (3, 8, 13):
        g('gtDanger').circle(3.2, y, 1.9, fill=True)
        g().line((7, y), (14.5, y))


@glyph
def thread_new(g):
    p = g()
    p.arc(12, 3, 9, 90, 180, w=1.6)
    p.head(13.6, 12, 'r', s=3, w=1.5)


@glyph
def threads(g):
    p = g()
    for x in (3.5, 8, 12.5):
        p.line((x, 1.8), (x - 1.6, 4.6), (x + 1.6, 7.6), (x - 1.6, 10.8), (x, 14.2), w=1.3)


@glyph
def forward(g):
    p = g()
    p.line((2, 8), (13, 8), w=1.8)
    p.head(14, 8, 'r', s=4, w=1.8)


@glyph
def back(g):
    p = g()
    p.line((14, 8), (3, 8), w=1.8)
    p.head(2, 8, 'l', s=4, w=1.8)


@glyph
def up(g):
    p = g()
    p.line((8, 14), (8, 3), w=1.8)
    p.head(8, 2, 'u', s=4, w=1.8)


@glyph
def down(g):
    p = g()
    p.line((8, 2), (8, 13), w=1.8)
    p.head(8, 14, 'd', s=4, w=1.8)


@glyph
def bookmark(g):
    p = g()
    p.poly((4, 1.8), (12, 1.8), (12, 14.2), (8, 10.8), (4, 14.2))


@glyph
def bookmark_go(g):
    p = g()
    p.line((2, 2), (8, 2), (8, 14), (5, 11.4), (2, 14), (2, 2))
    p.line((9.5, 6), (14, 6), w=1.6)
    p.head(15, 6, 'r', s=2.6)


@glyph
def bug(g):
    bug_shape(g())


@glyph
def bug_page(g):
    p = g()
    page(p)
    p.clear_circle(10.8, 10.6, 5.2)
    bug_shape(p, 10.8, 11, 0.7)


@glyph
def bug_clock(g):
    p = g()
    clock_shape(p, 7, 7, 5.6)
    p.clear_circle(11, 11, 5)
    bug_shape(p, 11, 11.2, 0.7)


@glyph
def eye(g):
    p = g()
    p.line((1.2, 8), (4, 5), (8, 3.8), (12, 5), (14.8, 8), (12, 11), (8, 12.2), (4, 11), (1.2, 8))
    p.circle(8, 8, 2.3, fill=True)


@glyph
def history(g):
    clock_shape(g(), 8, 8, 6.2)


@glyph
def chip(g):
    chip_shape(g())


@glyph
def chip_edit(g):
    p = g()
    chip_shape(p)
    pencil(p, 7.5, 13.5, 14.5, 6.5)


@glyph
def code(g):
    p = g()
    p.line((5.5, 4), (1.8, 8), (5.5, 12), w=1.6)
    p.line((10.5, 4), (14.2, 8), (10.5, 12), w=1.6)


@glyph
def code_page(g):
    p = g()
    page(p, 2, 1.5, 14, 14.5)
    p.line((6.5, 7), (4.8, 9), (6.5, 11), w=1.2)
    p.line((9.5, 7), (11.2, 9), (9.5, 11), w=1.2)


@glyph
def dissect(g):
    p = g()
    p.line((4.8, 4), (1.5, 8), (4.8, 12))
    p.line((11.2, 4), (14.5, 8), (11.2, 12))
    p.line((9.6, 3), (6.4, 13))


@glyph
def syringe(g):
    p = g()
    p.line((2, 14), (5, 11), w=1.2)
    p.line((4, 9.5), (9.5, 4), (12, 6.5), (6.5, 12), (4, 9.5))
    p.line((10.8, 5.2), (13.4, 2.6))
    p.line((11.8, 1.4), (14.6, 4.2))


@glyph
def compare(g):
    p = g()
    p.rect(1.8, 2.5, 6.4, 13.5, r=0.5)
    p.rect(9.6, 2.5, 14.2, 13.5, r=0.5)
    for y in (6, 10):
        p.line((3.4, y), (4.8, y), w=1.2)
        p.line((11.2, y), (12.6, y), w=1.2)


@glyph
def tree(g):
    p = g()
    p.rect(1.8, 1.8, 6, 5.4, r=0.5)
    p.rect(10, 5.8, 14.2, 9.4, r=0.5)
    p.rect(10, 10.8, 14.2, 14.2, r=0.5)
    p.line((4, 5.6), (4, 12.5), (9.8, 12.5), w=1.2)
    p.line((4, 7.6), (9.8, 7.6), w=1.2)


@glyph
def tree_add(g):
    p = g()
    p.rect(1.8, 1.8, 6, 5.4, r=0.5)
    p.line((4, 5.6), (4, 11.5), (7, 11.5), w=1.2)
    badge(p, 11, 10.5)
    plus(p, 11, 10.5)


@glyph
def list_(g):
    p = g()
    for y in (3.5, 8, 12.5):
        p.circle(2.5, y, 1.1, fill=True)
        p.line((6, y), (14.5, y))


@glyph
def minus(g):
    g().line((3, 8), (13, 8), w=1.8)


@glyph
def picture(g):
    p = g()
    p.rect(1.5, 2.5, 14.5, 13.5, r=0.5)
    p.line((2, 12.5), (6, 7.5), (9, 10.5), (11, 8.8), (14, 11.8))
    p.circle(11, 5.6, 1.2, fill=True)


@glyph
def shield(g):
    p = g()
    p.line((8, 1.5), (14, 3.5), (13.3, 9.5), (8, 14.5), (2.7, 9.5), (2, 3.5), (8, 1.5))
    p.line((5.4, 7.8), (7.3, 9.8), (10.8, 5.8))


@glyph
def spider(g):
    p = g()
    p.circle(8, 8, 2.6, fill=True)
    for dx in (-1, 1):
        p.line((8 + 2 * dx, 7), (8 + 4.5 * dx, 3.5), (8 + 6.5 * dx, 4.5), w=1.1)
        p.line((8 + 2.5 * dx, 8), (8 + 6.5 * dx, 7.5), w=1.1)
        p.line((8 + 2.5 * dx, 9), (8 + 5.5 * dx, 11), (8 + 6.5 * dx, 13.5), w=1.1)
        p.line((8 + 1.5 * dx, 10), (8 + 2.5 * dx, 14), w=1.1)


@glyph
def table(g):
    p = g()
    p.rect(1.8, 2.8, 14.2, 13.2, r=0.5)
    for y in (6.2, 9.7):
        p.line((2, y), (14, y), w=1.2)
    for x in (6, 10):
        p.line((x, 3), (x, 13), w=1.2)


@glyph
def filter_(g):
    p = g()
    p.line((1.8, 2.5), (14.2, 2.5), (9.5, 8.5), (9.5, 14), (6.5, 12), (6.5, 8.5), (1.8, 2.5))


@glyph
def ultimap(g):
    p = g()
    p.line((1.5, 3.8), (5.5, 2), (10.5, 4), (14.5, 2.2), (14.5, 12.2), (10.5, 14), (5.5, 12), (1.5, 13.8), (1.5, 3.8))
    p.line((5.5, 2), (5.5, 12), w=1.2)
    p.line((10.5, 4), (10.5, 14), w=1.2)


@glyph
def ultimap2(g):
    ultimap(g)
    p = g()
    p.clear_circle(12, 11.5, 4)
    p.circle(12, 11.5, 2.4, fill=True)


@glyph
def zeros(g):
    p = g()
    p.rect(2, 3.5, 6.5, 12.5, r=2.2)
    p.rect(9.5, 3.5, 14, 12.5, r=2.2)


@glyph
def layers(g):
    p = g()
    p.line((8, 1.8), (14.5, 5), (8, 8.2), (1.5, 5), (8, 1.8))
    p.line((1.5, 8.2), (8, 11.4), (14.5, 8.2))
    p.line((1.5, 11.4), (8, 14.6), (14.5, 11.4))


@glyph
def find_window(g):
    p = g()
    window_shape(p)
    lens(p, 9.8, 9.8, 2.8)


@glyph
def zoom(g):
    lens(g(), 6.8, 6.8, 5)


@glyph
def zoom_in(g):
    p = g()
    lens(p, 6.8, 6.8, 5)
    plus(p, 6.8, 6.8, 2.4, w=1.4)


@glyph
def zoom_out(g):
    p = g()
    lens(p, 6.8, 6.8, 5)
    p.line((4.4, 6.8), (9.2, 6.8))


@glyph
def download(g):
    p = g()
    p.line((8, 1.8), (8, 9.5), w=1.6)
    p.head(8, 10.2, 'd', s=3.6, w=1.6)
    p.line((2, 10.5), (2, 14), (14, 14), (14, 10.5))


@glyph
def export(g):
    p = g()
    p.line((9, 4.5), (9, 1.5), (2.5, 1.5), (2.5, 14.5), (9, 14.5), (9, 11.5))
    p.line((6, 8), (13.5, 8), w=1.6)
    p.head(14.5, 8, 'r', s=3)


@glyph
def quotes(g):
    p = g()
    for x in (4.3, 11.3):
        p.circle(x, 5.6, 2.2, fill=True)
        p.line((x + 1.4, 6), (x + 0.6, 9.5), (x - 1.4, 11.5), w=1.5)


@glyph
def string_refs(g):
    p = g()
    for x in (3.8, 9.2):
        p.circle(x, 4.6, 1.8, fill=True)
        p.line((x + 1.1, 5), (x + 0.4, 7.6), (x - 1, 9), w=1.3)
    p.line((2, 13), (12.5, 13))
    p.head(14, 13, 'r', s=2.6)


@glyph
def func_refs(g):
    p = g()
    p.line((10, 2), (8, 2), (7, 3.5), (6, 11), (5, 12.5), (3, 12.5), w=1.5)
    p.line((3.8, 7), (9.5, 7))
    p.line((9, 12.5), (13.5, 12.5))
    p.head(14.8, 12.5, 'r', s=2.4)


@glyph
def field(g):
    p = g()
    p.rect(1.8, 4.8, 14.2, 11.2, r=0.5)
    p.line((5, 6.8), (5, 9.2), w=1.2)


@glyph
def text(g):
    p = g()
    p.line((3, 14), (8, 2), (13, 14), w=1.8)
    p.line((5, 9.8), (11, 9.8), w=1.6)


@glyph
def expand(g):
    p = g()
    for sx in (-1, 1):
        for sy in (-1, 1):
            tip = (8 + 6.3 * sx, 8 + 6.3 * sy)
            p.line((8 + 2 * sx, 8 + 2 * sy), tip)
            p.line((tip[0] - 3.4 * sx, tip[1]), tip, (tip[0], tip[1] - 3.4 * sy))


@glyph
def collapse(g):
    p = g()
    for sx in (-1, 1):
        for sy in (-1, 1):
            tip = (8 + 1.8 * sx, 8 + 1.8 * sy)
            p.line((8 + 6.5 * sx, 8 + 6.5 * sy), tip)
            p.line((tip[0] + 3.4 * sx, tip[1]), tip, (tip[0], tip[1] + 3.4 * sy))


@glyph
def columns(g):
    p = g()
    p.line((8, 1.5), (8, 14.5))
    p.line((1, 8), (4.5, 8))
    p.head(5.5, 8, 'r', s=2.6)
    p.line((15, 8), (11.5, 8))
    p.head(10.5, 8, 'l', s=2.6)


@glyph
def bulb(g):
    p = g()
    p.circle(8, 6, 4.4)
    p.line((6, 10), (6.5, 12.3), (9.5, 12.3), (10, 10))
    p.line((6.8, 14.5), (9.2, 14.5))


@glyph
def coin(g):
    p = g()
    p.circle(8, 8, 6.3)
    p.circle(8, 8, 2.8)


def align(vertical, side):
    """A guide line and two bars against one side of it, or centred on it."""
    def draw(g):
        p = g()
        guide = {'before': 13.8, 'centre': 8, 'after': 2.2}[side]

        def place(a, b, length):
            if side == 'before':
                lo, hi = guide - 2 - length, guide - 2
            elif side == 'after':
                lo, hi = guide + 2, guide + 2 + length
            else:
                lo, hi = guide - length / 2, guide + length / 2
            if vertical:     # the guide is a vertical line
                p.rect(lo, a, hi, b, r=0.5, fill=True)
            else:
                p.rect(a, lo, b, hi, r=0.5, fill=True)

        if vertical:
            p.line((guide, 1.5), (guide, 14.5), w=1.2)
        else:
            p.line((1.5, guide), (14.5, guide), w=1.2)
        place(3.5, 6.8, 10)
        place(9.2, 12.5, 6.5)

    return draw


for name, vertical, side in (('align_left_out', True, 'before'), ('align_left', True, 'after'),
                             ('align_center_v', True, 'centre'), ('align_right', True, 'before'),
                             ('align_right_out', True, 'after'), ('align_top_out', False, 'before'),
                             ('align_top', False, 'after'), ('align_center_h', False, 'centre'),
                             ('align_bottom', False, 'before'), ('align_bottom_out', False, 'after')):
    GLYPHS[name] = align(vertical, side)


# ---- which picture becomes which glyph ------------------------------------------------------------
# keyed by the hash of the stored picture: the same picture means the same thing in every form

GLYPH_OF = {
    'f95780d4bc': 'pause', '48cc2eac75': 'remove', 'c2ba2517fe': 'edit', 'd410ca20b5': 'replace',
    'c68141140c': 'nop', '8a3419c03b': 'undo', 'c5a32e1dd2': 'goto_code', '7229376954': 'find_page',
    '1bf130ab45': 'add', '2dadc122da': 'copy', 'cad2a6906f': 'save', 'b578c13d4a': 'select_all',
    'bfaeacc16c': 'info', '68ad22d585': 'run', '7f098e8f39': 'clear', '240e242602': 'arrow_down_right',
    '4ba8b41f19': 'gear', '31e79b239e': 'folder_up', 'c2b5f04c6c': 'save_as', '30b5c7e1be': 'folder_file',
    'b4bd1f8981': 'process', '703f207b47': 'zoom_in', 'd2e982beee': 'folder_add', '8376786217': 'lua',
    'c0e86b19f2': 'window_add', '395438d95a': 'sync', '7f2d439c16': 'power', '8191ece922': 'sync',
    '0656cc9375': 'window', '589b1acb3b': 'help', '41cf71373f': 'lock', '6380341882': 'tutorial',
    '8ced3cc521': 'tutorial64', '28192da529': 'camera', 'c25d76ec6c': 'gamepad', 'd4d8877d73': 'sign',
    '61a57c244b': 'cut', '43c31e47a4': 'paste', '0daad79470': 'binoculars', 'c3083cb06d': 'find_asm',
    '576e373098': 'colors', '88084be28d': 'plugin', 'a8be7eb616': 'run', '30c6f43090': 'step_into',
    'c61693ab38': 'step_over', '3a7dc435b1': 'step_out', 'd08bfc5fef': 'breakpoint', 'ab5cd1373d': 'page_add',
    '15df282d25': 'break_dot', 'af4955e66e': 'thread_new', '494e04548b': 'threads',
    'f14bf0f89f': 'breakpoint_list', '6689d5dc1f': 'forward', '93878da2ab': 'back', '8938168ddb': 'bookmark',
    '2d7629cbb5': 'bookmark_go', '0506503007': 'bug', '3615460d16': 'folder', '32bc745191': 'save',
    '0c420230e7': 'eye', 'd34b24dc71': 'history', '15b0cd8f8f': 'chip_edit', '335db1b624': 'code_page',
    '2116804603': 'syringe', '1494137ad3': 'compare', '5821f392bb': 'tree', '5eb6460cc6': 'goto_window',
    '8917bbdda5': 'list', 'b33cc3ac84': 'eye', '1976e2ce3e': 'minus', '0a0561aa71': 'code',
    '35763a9a55': 'key', 'fea29d00f7': 'picture', 'ad9871909d': 'redo', 'd86168d19d': 'shield',
    '4dcd92d227': 'spider', '6adb241482': 'chip', '8121b80380': 'table', '5e030f1999': 'filter',
    '3024815dfe': 'ultimap', '5a99487786': 'ultimap2', '14e4e9b72d': 'tree', '49304b2909': 'zeros',
    '349f7b95c6': 'dissect', '6e0ea6994b': 'zoom_out', '6771c8d11c': 'zoom', '849897b242': 'layers',
    '590725259f': 'window_add', 'f143b18df6': 'bug_page', '575b5f2b55': 'windows', '2fe1a026de': 'bug_clock',
    '5f884157d2': 'find_window', '35a0538f6d': 'find_page', 'e893cccbd1': 'chip', 'a36cb1cfb1': 'download',
    '16ce7bc336': 'string_refs', 'b053ffd334': 'func_refs', 'fcc65b0912': 'picture', '6c95bbbbbd': 'quotes',
    'e1e7c22ebd': 'run_till', 'f4257f0ed8': 'run_unhandled', '5190413324': 'folder', '552c775059': 'remove',
    '59bf2ab593': 'folder_file', 'ff8543acc8': 'field', '357aace295': 'text', 'e4a241f060': 'export',
    '0bdf665b9a': 'expand', '5110aa0ee6': 'tree_add', 'bbb7af0e5c': 'bulb', 'd2f50f2228': 'columns',
    'b43ddf60d7': 'collapse', 'ab7e3fa05f': 'up', 'ae3702b738': 'down', '310082884f': 'find_page',
    '55ba62c74c': 'copy', '6298345768': 'stop', '0b72659735': 'align_left_out',
    'ad8e3a1a2a': 'align_center_v', 'a83f0e4d1c': 'align_left', '2298cfc56e': 'align_right_out',
    '61f5b7f819': 'align_top_out', '48d8db1f08': 'align_center_h', '2312576b47': 'align_top',
    'c1218f8d07': 'align_bottom_out', 'aeb75aae6c': 'back', 'abb02520ec': 'run', 'a6a8da995f': 'step_over',
    '7db5061dc7': 'step_into', 'fac6086e19': 'step_out', 'aa219c35c2': 'stop', '97abc04571': 'breakpoint',
    '5d6c8d87cc': 'current', 'ee3b6422b9': 'breakpoint_current', '5841ff0d5c': 'coin',
    '68897dee46': 'coin', 'a60adca2db': 'line_dot', '5bb5ef45f9': 'current', 'c0cf129e91': 'breakpoint',
    'd19671a731': 'breakpoint_current',
}


# ---- the forms ------------------------------------------------------------------------------------

class Node:
    def __init__(self, name, cls):
        self.name, self.cls, self.props, self.kids = name, cls, {}, []


def parse(path):
    with open(path, encoding='utf-8', errors='replace') as handle:
        lines = handle.read().replace('\r', '').split('\n')
    root = Node('?', '?')
    stack = [root]
    i = 0
    while i < len(lines):
        s = lines[i].strip()
        m = re.match(r'(object|inherited|inline) (\w+)\s*:\s*(\w+)', s)
        if m:
            node = Node(m.group(2), m.group(3))
            stack[-1].kids.append(node)
            stack.append(node)
        elif s == 'end' and len(stack) > 1:
            stack.pop()
        elif '=' in s:
            key, value = [p.strip() for p in s.split('=', 1)]
            if value == '{':
                data = []
                i += 1
                while True:
                    t = lines[i].strip()
                    data.append(t.rstrip('}'))
                    if t.endswith('}'):
                        break
                    i += 1
                value = bytes.fromhex(''.join(data))
            elif value in ('(', '<'):
                close = ')' if value == '(' else '>'
                while not lines[i].rstrip().endswith(close):
                    i += 1
            stack[-1].props[key] = value
        i += 1
    return root


def list_pictures(data):
    """The pictures of an image list as the LCL streams it."""
    sig = data[:2]
    if sig not in (b'Lz', b'Li'):
        return None
    count, w, h = struct.unpack('<III', data[2:14])
    if sig == b'Lz':
        size = struct.unpack('<q', data[14:22])[0]
        raw = zlib.decompressobj().decompress(data[22:22 + size])
    else:
        raw = data[14:]
    return [Image.frombytes('RGBA', (w, h), raw[n * w * h * 4:(n + 1) * w * h * 4], 'raw', 'BGRA')
            for n in range(count)]


def button_picture(data):
    """Glyph.Data: a length and a bitmap."""
    n = struct.unpack('<I', data[:4])[0]
    return Image.open(BytesIO(data[4:4 + n])).convert('RGBA')


def picture_hash(picture):
    data = bytearray(picture.convert('RGBA').tobytes())
    for i in range(0, len(data), 4):
        if data[i + 3] == 0:
            data[i:i + 3] = b'\0\0\0'
    return hashlib.md5(bytes(data)).hexdigest()[:10]


def scan(folder):
    """Image lists and glyph buttons of every form: (key, [hash]) and (key, hash)."""
    lists, buttons = [], []
    for name in sorted(f for f in os.listdir(folder) if f.lower().endswith('.lfm')):
        if name in SKIP_FORMS:
            continue
        root = parse(os.path.join(folder, name))
        if not root.kids:
            continue
        owner = root.kids[0].cls
        stack = [root.kids[0]]
        while stack:
            node = stack.pop(0)
            stack = node.kids + stack
            if node.cls == 'TImageList' and isinstance(node.props.get('Bitmap'), bytes):
                pictures = list_pictures(node.props['Bitmap'])
                if pictures:
                    lists.append(('%s.%s' % (owner, node.name), [picture_hash(p) for p in pictures]))
            elif node.cls == 'TSpeedButton' and isinstance(node.props.get('Glyph.Data'), bytes):
                buttons.append(('%s.%s' % (owner, node.name), picture_hash(button_picture(node.props['Glyph.Data']))))
    return lists, buttons


# ---- output ---------------------------------------------------------------------------------------

def mask_of(pen):
    """4 bits of opacity per pixel, two pixels per byte."""
    values = [(v * 15 + 127) // 255 for v in pen.image.resize((SIZE, SIZE), Image.BOX).tobytes()]
    return bytes((values[i] << 4) | values[i + 1] for i in range(0, len(values), 2))


def wrap(items, per_line, indent='    '):
    return ',\n'.join(indent + ', '.join(items[i:i + per_line]) for i in range(0, len(items), per_line))


def preview(names, path):
    colours = {'gtText': (236, 236, 239), 'gtDanger': (240, 96, 90), 'gtSuccess': (76, 195, 107),
               'gtAccent': (248, 110, 0), 'gtInfo': (108, 176, 245)}
    cols = 12
    rows = (len(names) + cols - 1) // cols
    sheet = Image.new('RGB', (cols * 76, rows * 66), (43, 43, 43))
    d = ImageDraw.Draw(sheet)
    for n, name in enumerate(names):
        x, y = (n % cols) * 76, (n // cols) * 66
        g = Glyph()
        GLYPHS[name](g)
        for size, left, top in ((16, 6, 4), (32, 30, 4)):
            for tone, pen in g.pens.items():
                alpha = pen.image.resize((size, size), Image.BOX)
                sheet.paste(colours[tone], (x + left, y + top), alpha)
        d.text((x + 4, y + 44), name[:12], fill=(150, 150, 150))
    sheet.save(path)


def generate(forms, out, preview_path=None):
    lists, buttons = scan(forms)
    used = []
    for _, hashes in lists:
        used += [GLYPH_OF.get(h) for h in hashes]
    used += [GLYPH_OF.get(h) for _, h in buttons]
    used += [name for names_ in EXTRA.values() for name in names_]
    unknown = [(key, i) for key, hashes in lists for i, h in enumerate(hashes) if h not in GLYPH_OF]
    unknown += [(key, 'glyph') for key, h in buttons if h not in GLYPH_OF]
    for item in unknown:
        print('menu icons: no glyph for %s [%s], the picture stays' % item)
    names = sorted(set(n for n in used if n))

    masks, layers, glyphs = [], [], []
    for name in names:
        g = Glyph()
        GLYPHS[name](g)
        first = len(layers)
        for tone in TONES:
            if tone in g.pens:
                layers.append('(Mask: %d; Tone: %s)' % (len(masks), tone))
                masks.append(mask_of(g.pens[tone]))
        glyphs.append('(First: %d; Count: %d)' % (first, len(layers) - first))

    def number(h):
        return names.index(GLYPH_OF[h]) if h in GLYPH_OF else -1

    list_glyphs, list_maps = [], []
    for key, hashes in lists:
        extra = EXTRA.get(key, [])
        list_maps.append("(Key: '%s'; First: %d; Count: %d; Extra: %d)" % (key, len(list_glyphs), len(hashes), len(extra)))
        list_glyphs += [str(number(h)) for h in hashes] + [str(names.index(name)) for name in extra]
    button_maps = ["(Key: '%s'; Glyph: %d)" % (key, number(h)) for key, h in buttons if number(h) >= 0]

    text = ['unit ragemenuicons;', '',
            '{ Generated by tools/make_icons.py from the .lfm forms. Do not edit. }', '',
            '{$mode objfpc}{$H+}', '', 'interface', '', 'type',
            '  TRageTone = (%s);' % ', '.join(TONES),
            '  TRageGlyphLayer = record Mask: Word; Tone: TRageTone; end;',
            '  TRageGlyphInfo = record First, Count: Word; end;',
            '  // Count pictures of the form, then Extra ones appended to the list',
            '  TRageListMap = record Key: string; First, Count, Extra: Word; end;',
            '  TRageButtonMap = record Key: string; Glyph: Word; end;', '',
            'const',
            '  RageGlyphSize = %d;' % SIZE, '',
            '  // opacity of each pixel, row by row, 4 bits per pixel, the left one in the high half',
            '  RageMasks: array[0..%d, 0..%d] of Byte = (' % (len(masks) - 1, SIZE * SIZE // 2 - 1),
            ',\n'.join('    (\n' + wrap([str(b) for b in m], 32, '      ') + ')' for m in masks) + ');', '',
            '  RageLayers: array[0..%d] of TRageGlyphLayer = (' % (len(layers) - 1),
            wrap(layers, 3) + ');', '',
            '  // ' + ' '.join(names),
            '  RageGlyphs: array[0..%d] of TRageGlyphInfo = (' % (len(glyphs) - 1),
            wrap(glyphs, 3) + ');', '',
            '  // the glyph of each picture of each image list; -1 keeps the stored picture',
            '  RageListGlyphs: array[0..%d] of SmallInt = (' % (len(list_glyphs) - 1),
            wrap(list_glyphs, 20) + ');', '',
            '  RageListMaps: array[0..%d] of TRageListMap = (' % (len(list_maps) - 1),
            wrap(list_maps, 1) + ');', '',
            '  RageButtonMaps: array[0..%d] of TRageButtonMap = (' % (len(button_maps) - 1),
            wrap(button_maps, 1) + ');', '',
            'implementation', '', 'end.', '']
    with open(out, 'w', newline='\n') as handle:
        handle.write('\n'.join(text))
    print('menu icons: %d glyphs, %d image lists, %d buttons' % (len(names), len(lists), len(button_maps)))
    if preview_path:
        preview(names, preview_path)
