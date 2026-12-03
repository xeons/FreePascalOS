#!/bin/sh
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

# Stages the sources of the system's Free Pascal units in DESTINATION
# (/usr/share/fpcsrc/3.2.2 on the system), laid out as Free Pascal's
# source tree, for the Lazarus IDE's code tools (code completion, finding
# declarations, its check of the "FPC sources"):
#
#   rtl/inc, rtl/objpas, rtl/CPU  the generic runtime library
#   rtl/freepascalos              the system's own (rtl/fpc), with the
#                                 Abi include files it uses (shared)
#   packages/NAME                 Free Pascal's packages built for the
#                                 system, from their patched copy
#   packages/freepascalos/LIBRARY the system libraries whose units are
#                                 installed (userland/lib), with shared
#   compiler/version.pas          the compiler's version, which Lazarus
#                                 compares with the compiler's
#
# Tests, examples and the packages' build files are left out.
#
#   stage-sources.sh DESTINATION FPC_SOURCE PACKAGE_COPY CPU "PACKAGES" "LIBRARIES"

set -e

destination=$1
fpc_source=$2
package_copy=$3
cpu=$4
packages=$5
libraries=$6

rm -rf "$destination"
mkdir -p "$destination/rtl" "$destination/packages/freepascalos" "$destination/compiler"

for folder in inc objpas "$cpu"; do
    cp -R "$fpc_source/rtl/$folder" "$destination/rtl/$folder"
done
mkdir -p "$destination/rtl/freepascalos"
cp rtl/fpc/*.pp rtl/fpc/*.pas rtl/fpc/*.inc "$destination/rtl/freepascalos/"
cp shared/Abi.*.inc "$destination/rtl/freepascalos/"
cp "$fpc_source/compiler/version.pas" "$destination/compiler/"

for package in $packages; do
    cp -R "$package_copy/$package" "$destination/packages/$package"
done

mkdir -p "$destination/packages/freepascalos/shared"
cp shared/*.pas shared/*.inc "$destination/packages/freepascalos/shared/"
for library in $libraries; do
    cp -R "userland/lib/$library" "$destination/packages/freepascalos/$library"
done

find "$destination" -depth -type d \( -name tests -o -name test -o -name examples \) -exec rm -r {} +
find "$destination" -type f \( -name 'fpmake.pp' -o -name 'Makefile*' -o -name '*.o' -o -name '*.ppu' \
    -o -name '*.a' -o -name '.prepared' \) -delete
find "$destination" -depth -type d -empty -delete
touch "$destination/.staged"
