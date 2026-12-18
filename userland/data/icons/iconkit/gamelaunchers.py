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
corner, a green play triangle on its front face). Drawn here, not taken
from any game."""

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
