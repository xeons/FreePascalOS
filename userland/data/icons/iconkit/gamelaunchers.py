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

"""Game launchers: the Minecraft launcher (a stone cube seen from a
corner, a green play triangle on its front face) and RetroArch (an old
television on its stand, a play triangle on its screen, a game pad in
front). Drawn here, not taken from any game or program."""

from .catalog import icon, group
from .pen import lighter, darker, outline_of

group('Programs')

STONE = '#8d939b'
STONE_TOP = '#b9bfc6'
STONE_SIDE = '#6c727a'
PLAY_GREEN = '#3fa34d'


@icon('app-mclauncher', 'Minecraft Launcher')
def draw_mclauncher(pen):
    # An isometric cube seen from above a corner: its top, left and
    # right faces, the top a diamond.
    cx, top, half, edge = 24.0, 5.0, 18.0, 20.0
    rise = half * 0.58
    mid = top + rise
    front = mid + rise
    pen.polygon([(cx, top), (cx + half, mid), (cx, front), (cx - half, mid)])
    pen.fill(pen.vertical(lighter(STONE_TOP, 0.2), STONE_TOP, top, front), outline_of(STONE))
    pen.polygon([(cx - half, mid), (cx, front), (cx, front + edge), (cx - half, mid + edge)])
    pen.fill(pen.vertical(STONE, darker(STONE, 0.2), mid, front + edge), outline_of(STONE))
    pen.polygon([(cx, front), (cx + half, mid), (cx + half, mid + edge), (cx, front + edge)])
    pen.fill(pen.vertical(STONE_SIDE, darker(STONE_SIDE, 0.25), mid, front + edge), outline_of(STONE_SIDE))
    # The play triangle on the left face, its edges slanted with the face.
    size = 6.5 if not pen.small else 8.0
    fx = cx - half * 0.5
    fy = (mid + front + edge) * 0.5 + 0.5
    slope = rise / half
    pen.polygon([(fx - size * 0.5, fy - size * 0.8 - size * 0.5 * slope),
                 (fx + size * 0.7, fy + size * 0.7 * slope),
                 (fx - size * 0.5, fy + size * 0.8 - size * 0.5 * slope)])
    pen.fill(pen.vertical(lighter(PLAY_GREEN, 0.25), PLAY_GREEN, fy - size, fy + size), outline_of(PLAY_GREEN))


TV_CASE = '#5a4a3c'
TV_SCREEN_TOP = '#3b6fb6'
TV_SCREEN_BOTTOM = '#17345e'
PAD_BODY = '#2b2f38'
PAD_RED = '#d64545'
PAD_BLUE = '#3f7fd6'


@icon('app-retroarch', 'RetroArch')
def draw_retroarch(pen):
    # The television: two antennae, a wooden case, a rounded screen.
    pen.polygon([(20.0, 9.5), (13.0, 2.5), (14.2, 1.6), (21.6, 9.0)])
    pen.fill(darker(TV_CASE, 0.3))
    pen.polygon([(26.4, 9.0), (34.0, 1.6), (35.2, 2.5), (28.0, 9.5)])
    pen.fill(darker(TV_CASE, 0.3))
    pen.rounded(4.0, 8.5, 40.0, 29.0, 5.0)
    pen.fill(pen.vertical(lighter(TV_CASE, 0.25), darker(TV_CASE, 0.2), 8.5, 37.5), outline_of(TV_CASE))
    pen.rounded(8.0, 12.0, 32.0, 22.0, 4.0)
    pen.fill(pen.vertical(TV_SCREEN_TOP, TV_SCREEN_BOTTOM, 12.0, 34.0), outline_of(darker(TV_CASE, 0.4)))
    # The play triangle on the screen
    pen.polygon([(19.5, 16.5), (30.5, 23.0), (19.5, 29.5)])
    pen.fill(pen.vertical(lighter(PLAY_GREEN, 0.3), PLAY_GREEN, 16.5, 29.5), outline_of(PLAY_GREEN))
    # The game pad in front, at the bottom right
    if pen.small:
        return
    pen.rounded(23.0, 34.0, 22.0, 11.0, 5.0)
    pen.fill(pen.vertical(lighter(PAD_BODY, 0.25), PAD_BODY, 34.0, 45.0), outline_of(PAD_BODY))
    pen.rounded(26.0, 38.8, 6.0, 1.8, 0.4)
    pen.fill('#e8e8e8')
    pen.rounded(28.1, 36.7, 1.8, 6.0, 0.4)
    pen.fill('#e8e8e8')
    pen.circle(38.0, 38.0, 1.6)
    pen.fill(PAD_RED)
    pen.circle(41.5, 41.0, 1.6)
    pen.fill(PAD_BLUE)
