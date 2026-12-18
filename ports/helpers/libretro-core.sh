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
#
# Building and installing libretro cores (ports/emulators), from a
# port's [build.steps] through ${PORTS}:
#
#   libretro-core.sh build SYSROOT JOBS DIRECTORY [MAKE ARGUMENTS...]
#       the core's own libretro Makefile in DIRECTORY (relative to the
#       source tree) for platform=unix, with the cross compilers (the
#       sysroot in CC and CXX themselves, as a Makefile that sets CFLAGS
#       or LDFLAGS of its own would lose it otherwise)
#   libretro-core.sh install PREFIX_IN_STAGE CORE [CORE...]
#       each core (NAME_libretro.so) into lib/libretro, where frontends
#       look for cores; their .info files come from libretro-core-info
#
# CC, CXX, AR, CFLAGS, LDFLAGS and the rest come from the port's
# environment (scripts/portstool/toolchain.py).
set -e

command=$1
shift
case "$command" in
build)
	sysroot=$1 jobs=$2 directory=$3
	shift 3
	exec make -j"$jobs" -C "$directory" platform=unix \
		CC="$CC --sysroot=$sysroot" CXX="$CXX --sysroot=$sysroot" \
		AR="$AR" RANLIB="$RANLIB" STRIP=true "$@"
	;;
install)
	destination=$1/lib/libretro
	shift
	mkdir -p "$destination"
	for core in "$@"; do
		install -m 0755 "$core" "$destination/$(basename "$core")"
	done
	;;
*)
	echo "libretro-core.sh: build or install, not $command" >&2
	exit 2
	;;
esac
