# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""Table games: Solitaire (a fan of cards), Blackjack (an ace and a
king over a chip) and Checkers (a board with a red and a black piece).
The cards are this project's own: ivory, with the pips drawn here."""

import math

from .catalog import icon, group
from .pen import lighter, darker, outline_of
from .shapes import RED, INK, GOLD, GOLD_LIGHT, GOLD_DEEP

group('Programs')

CARD_PAPER_TOP = '#fffdf6'
CARD_PAPER_BOTTOM = '#ece4d0'
CARD_EDGE = '#8a8170'
CARD_RED = '#c4232f'
CARD_BLACK = '#1d2026'
BACK_BLUE = '#2f5fa8'


def heart(pen, x, y, size):
    ctx = pen.ctx
    ctx.new_path()
    ctx.move_to(x, y + size * 0.45)
    ctx.curve_to(x - size * 0.75, y - size * 0.05, x - size * 0.4, y - size * 0.6, x, y - size * 0.22)
    ctx.curve_to(x + size * 0.4, y - size * 0.6, x + size * 0.75, y - size * 0.05, x, y + size * 0.45)
    ctx.close_path()


def spade(pen, x, y, size):
    ctx = pen.ctx
    ctx.new_path()
    ctx.move_to(x, y - size * 0.5)
    ctx.curve_to(x + size * 0.75, y + size * 0.0, x + size * 0.45, y + size * 0.5, x + size * 0.06, y + size * 0.18)
    ctx.line_to(x + size * 0.2, y + size * 0.52)
    ctx.line_to(x - size * 0.2, y + size * 0.52)
    ctx.line_to(x - size * 0.06, y + size * 0.18)
    ctx.curve_to(x - size * 0.45, y + size * 0.5, x - size * 0.75, y + size * 0.0, x, y - size * 0.5)
    ctx.close_path()


def card(pen, x, y, width, height, angle, face=True, mark=None):
    """A card with its top left corner at x, y (before turning by
    angle degrees about its centre). mark(pen, cx, cy) draws its face."""
    ctx = pen.ctx
    ctx.save()
    ctx.translate(x + width / 2, y + height / 2)
    ctx.rotate(math.radians(angle))
    radius = min(width, height) * 0.12
    ctx.new_path()
    pen.rounded(-width / 2, -height / 2, width, height, radius)
    if face:
        paint = pen.vertical(CARD_PAPER_TOP, CARD_PAPER_BOTTOM, -height / 2, height / 2)
        pen.fill(paint, CARD_EDGE)
        if mark is not None:
            mark(pen, 0.0, 0.0)
    else:
        paint = pen.vertical(lighter(BACK_BLUE, 0.15), darker(BACK_BLUE, 0.25), -height / 2, height / 2)
        pen.fill(paint, outline_of(BACK_BLUE))
        inset = width * 0.14
        ctx.new_path()
        pen.rounded(-width / 2 + inset, -height / 2 + inset, width - 2 * inset, height - 2 * inset, radius * 0.6)
        pen.stroke(('#ffffff', 0.7), pen.line)
        if not pen.small:
            # A diamond lattice inside the frame.
            ctx.save()
            ctx.new_path()
            pen.rounded(-width / 2 + inset, -height / 2 + inset, width - 2 * inset, height - 2 * inset, radius * 0.6)
            ctx.clip()
            step = width * 0.22
            ctx.new_path()
            for i in range(-8, 9):
                ctx.move_to(-width + i * step, -height)
                ctx.line_to(width + i * step, height)
                ctx.move_to(width + i * step, -height)
                ctx.line_to(-width + i * step, height)
            pen.stroke(('#ffffff', 0.35), pen.thin)
            ctx.restore()
    ctx.restore()


def pip(kind, size, shift=0.0):
    def mark(pen, cx, cy):
        cx += shift
        if kind == 'heart':
            heart(pen, cx, cy, size)
            pen.fill(CARD_RED)
        else:
            spade(pen, cx, cy, size)
            pen.fill(CARD_BLACK)
    return mark


@icon('app-solitaire', 'Solitaire')
def draw_solitaire(pen):
    # Three cards fanned from a point below: a back, a spade, a heart.
    width, height = (19.0, 26.0) if not pen.small else (21.0, 28.0)
    pivot_x, pivot_y = 24.0, 46.0
    ctx = pen.ctx
    fans = ((-26, False, None), (0, True, pip('spade', 9.0, -3.5)), (26, True, pip('heart', 10.0)))
    if pen.small:
        fans = ((-18, False, None), (16, True, pip('heart', 12.0)))
    for angle, face, mark in fans:
        ctx.save()
        ctx.translate(pivot_x, pivot_y)
        ctx.rotate(math.radians(angle))
        card(pen, -width / 2, -height - 6.0, width, height, 0, face, mark)
        ctx.restore()


def chip(pen, x, y, radius, colour):
    ctx = pen.ctx
    ctx.new_path()
    pen.ellipse(x, y + radius * 0.16, radius, radius * 0.55)
    pen.fill(darker(colour, 0.35), outline_of(colour))
    ctx.new_path()
    pen.ellipse(x, y, radius, radius * 0.55)
    pen.fill(pen.vertical(lighter(colour, 0.2), colour, y - radius * 0.55, y + radius * 0.55), outline_of(colour))
    if not pen.small:
        ctx.new_path()
        pen.ellipse(x, y, radius * 0.66, radius * 0.36)
        pen.stroke(('#ffffff', 0.85), pen.line * 1.4)


def ace_mark(pen, cx, cy):
    spade(pen, cx - 2.5, cy, 10.0)
    pen.fill(CARD_BLACK)


def king_mark(pen, cx, cy):
    # A small gold crown over a heart.
    ctx = pen.ctx
    ctx.new_path()
    pen.polygon([(cx - 5.0, cy - 1.0), (cx - 6.0, cy - 7.0), (cx - 2.7, cy - 4.0), (cx, cy - 8.5),
                 (cx + 2.7, cy - 4.0), (cx + 6.0, cy - 7.0), (cx + 5.0, cy - 1.0)])
    pen.fill(pen.vertical(GOLD_LIGHT, GOLD_DEEP, cy - 8.5, cy - 1.0), outline_of(GOLD))
    heart(pen, cx, cy + 4.5, 8.0)
    pen.fill(CARD_RED)


@icon('app-blackjack', 'Blackjack')
def draw_blackjack(pen):
    # An ace and a king, overlapped and tilted, over a stack of chips.
    width, height = (19.0, 26.0) if not pen.small else (21.0, 29.0)
    card(pen, 4.0, 8.0, width, height, -10, True, ace_mark)
    card(pen, 18.0, 6.0, width, height, 8, True, king_mark if not pen.small else pip('heart', 13.0))
    radius = 9.0 if not pen.small else 10.0
    base = 42.0
    stack = 3 if not pen.small else 2
    for index in range(stack):
        chip(pen, 34.0, base - index * 3.4, radius, RED if index % 2 == 0 else '#23874f')


@icon('app-checkers', 'Checkers')
def draw_checkers(pen):
    # A board seen from above at a slant, a red king and a black man on it.
    ctx = pen.ctx
    squares = 4 if not pen.small else 2
    left, top, size = 4.0, 8.0, 40.0
    ctx.save()
    # A gentle perspective: squash vertically.
    ctx.translate(24.0, 26.0)
    ctx.scale(1.0, 0.78)
    ctx.translate(-24.0, -26.0)
    ctx.new_path()
    pen.rounded(left - 2.0, top - 2.0, size + 4.0, size + 4.0, 3.0)
    pen.fill(pen.vertical('#3a5a4e', '#1f332b', top, top + size), INK)
    cell = size / squares
    for row in range(squares):
        for column in range(squares):
            ctx.new_path()
            ctx.rectangle(left + column * cell, top + row * cell, cell, cell)
            pen.fill('#efe6d2' if (row + column) % 2 == 0 else '#3e6f5d')
    ctx.restore()
    radius = 7.5 if not pen.small else 9.0

    def piece(x, y, colour, crowned):
        ctx.new_path()
        pen.ellipse(x, y + 2.6, radius, radius * 0.62)
        pen.fill(darker(colour, 0.45), outline_of(colour))
        ctx.new_path()
        pen.ellipse(x, y, radius, radius * 0.62)
        pen.fill(pen.vertical(lighter(colour, 0.3), colour, y - radius * 0.62, y + radius * 0.62),
                 outline_of(colour))
        if crowned and not pen.small:
            ctx.new_path()
            pen.polygon([(x - 4.0, y + 1.5), (x - 4.6, y - 2.6), (x - 2.0, y - 0.6), (x, y - 3.6),
                         (x + 2.0, y - 0.6), (x + 4.6, y - 2.6), (x + 4.0, y + 1.5)])
            pen.fill(pen.vertical(GOLD_LIGHT, GOLD_DEEP, y - 3.6, y + 1.5), outline_of(GOLD))

    if pen.small:
        piece(16.0, 34.0, '#2a2d34', False)
        piece(32.0, 22.0, RED, True)
    else:
        piece(15.0, 34.0, '#2a2d34', False)
        piece(32.5, 23.0, RED, True)
