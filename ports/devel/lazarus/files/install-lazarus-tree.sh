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

# Copies the parts of the Lazarus source tree that lazbuild needs on the
# system into DESTINATION (/usr/local/share/lazarus): the package links
# and registrations it loads at start, the IDE's static base packages
# (LazUtils, FreeType, CodeTools, BuildIntf, LazEdit, the LCL with its
# nogui and freepascalos interfaces, IDEIntf, SynEdit, the debugger
# interfaces, LazControls,
# the IDE's own packages ...), which lazbuild loads every time.
# Units compiled on the build machine are left out (lazbuild compiles
# the packages again with the system's compiler, into the package's
# folder when it may write there, else under ~/.lazarus).
#
#   install-lazarus-tree.sh SOURCE DESTINATION

set -e

source=$1
destination=$2

copy_folder() {
    mkdir -p "$destination/$(dirname "$1")"
    cp -R "$source/$1" "$destination/$1"
}

copy_file() {
    mkdir -p "$destination/$(dirname "$1")"
    cp "$source/$1" "$destination/$1"
}

copy_folder packager/registration
copy_folder packager/globallinks
copy_folder components/lazutils
copy_folder components/freetype
copy_folder components/codetools
copy_folder components/buildintf
# The rest of the IDE's static base packages: lazbuild loads every one
# at start and stops when a package file is missing (and the IDE's
# docking, which is installed in it).
for package in lazedit ideintf synedit lazdebuggers debuggerintf fpdebug lazdebuggergdbmi lazcontrols \
        lclextensions virtualtreeview anchordocking; do
    copy_folder components/$package
done
copy_folder ide/packages
mkdir -p "$destination/lcl/interfaces"
for entry in "$source"/lcl/*; do
    name=$(basename "$entry")
    case $name in
        interfaces) ;;
        *) cp -R "$entry" "$destination/lcl/$name" ;;
    esac
done
for entry in "$source"/lcl/interfaces/*; do
    [ -f "$entry" ] && cp "$entry" "$destination/lcl/interfaces/"
done
copy_folder lcl/interfaces/nogui
# The system's own widget set, which LCL programs built there use.
copy_folder lcl/interfaces/freepascalos
copy_file ide/packages/ideconfig/version.inc
copy_file ide/lazarus.lpi

# What the build left behind, and what only serves Lazarus's own
# development.
find "$destination" -depth -type d \( -name 'x86_64-*' -o -name 'aarch64-*' -o -name 'i386-*' \
    -o -name tests -o -name test -o -name examples \) -exec rm -r {} +
find "$destination" -type f \( -name '*.ppu' -o -name '*.o' -o -name '*.a' -o -name '*.compiled' \
    -o -name '*.rsj' -o -name '*.lrt' -o -name '*.bak' \) -delete
find "$destination" -depth -type d -empty -delete
