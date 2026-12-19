/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/* ctest's $ORIGIN program (/usr/lib/ctest-origin/bin/ctest-origin): its
   library is found through RUNPATH $ORIGIN/../lib, which must name the
   folder of the program's own file also when it was started through a
   symbolic link (the dlopen group runs it both ways). */

int origin_value(void);

int main(void) {
	return origin_value() == 4242 ? 0 : 1;
}
