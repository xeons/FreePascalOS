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

# LWJGL 3.2.2's native libraries for FreePascalOS, the compile and link
# of config/linux/build.xml without Ant: liblwjgl.so with dyncall (its
# calls, callbacks and library loading, which 3.2's Java side uses where
# 3.3 and later use libffi) compiled in, liblwjgl_opengl.so,
# liblwjgl_stb.so and liblwjgl_tinyfd.so.
#
#   build-natives.sh LWJGL-SOURCE DYNCALL-SOURCE JNI-HEADERS OUTPUT
#
# CC, CFLAGS and LDFLAGS are the cross compiler's (the ports tool sets
# them). wrap_memcpy.c (glibc's memcpy@GLIBC_2.2.5 under --wrap) is
# glibc's own and left out.
set -eu

source=$1
dyncall=$2
jni=$3
output=$4
modules=$source/modules/lwjgl
mkdir -p "$output"

common="-std=gnu11 -O2 -fPIC -pthread -DNDEBUG -DLWJGL_LINUX -DLWJGL_x64 -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64"
common="$common -I$jni -I$modules/core/src/main/c -I$modules/core/src/main/c/linux"
link="-shared -z noexecstack -pthread -Wl,--no-undefined -Wl,--version-script,$source/config/linux/version.script"

# library NAME FLAGS FILES... [-- LINK-ARGUMENTS...]: compiles the files
# into lib$NAME.so.
library() {
	name=$1
	flags=$2
	shift 2
	objects=$output/$name.objects
	rm -rf "$objects"
	mkdir -p "$objects"
	while [ $# -gt 0 ] && [ "$1" != "--" ]; do
		object=$objects/$(basename "$1" | sed 's/\.[cS]$//').o
		# shellcheck disable=SC2086
		$CC $CFLAGS $common $flags -c "$1" -o "$object"
		shift
	done
	[ $# -gt 0 ] && shift
	# shellcheck disable=SC2086
	$CC $LDFLAGS $link -o "$output/lib$name.so" "$objects"/*.o "$@"
	rm -rf "$objects"
}

# dyncall 1.0 (the release whose headers LWJGL 3.2.2 carries): the call
# VM, callbacks (their thunks in pages mapped writable and executable,
# which the Java VM's processes may have) and dynload with its ELF
# symbol listing.
dyncall_files="$dyncall/dyncall/dyncall_vector.c $dyncall/dyncall/dyncall_api.c $dyncall/dyncall/dyncall_callvm.c
$dyncall/dyncall/dyncall_callvm_base.c $dyncall/dyncall/dyncall_call.S $dyncall/dyncall/dyncall_callf.c
$dyncall/dyncall/dyncall_struct.c $dyncall/dyncallback/dyncall_alloc_wx.c $dyncall/dyncallback/dyncall_args.c
$dyncall/dyncallback/dyncall_callback.c $dyncall/dyncallback/dyncall_callback_arch.S
$dyncall/dyncallback/dyncall_thunk.c $dyncall/dynload/dynload.c $dyncall/dynload/dynload_syms.c"
dyncall_flags="-I$dyncall/dyncall -I$dyncall/dyncallback -I$dyncall/dynload"

# Core: memory, the dynamic linker, JNI helpers and dyncall.
core_files=$(ls "$modules"/core/src/main/c/*.c "$modules"/core/src/generated/c/*.c \
	"$modules"/core/src/generated/c/linux/*.c)
# shellcheck disable=SC2086
library lwjgl "-I$modules/core/src/main/c/dyncall $dyncall_flags" $core_files $dyncall_files -- -ldl

# OpenGL: the function pointers' JNI side (contexts come from GLFW).
gl_files=$(ls "$modules"/opengl/src/generated/c/*.c | grep -v org_lwjgl_opengl_WGL.c)
# shellcheck disable=SC2086
library lwjgl_opengl "-Wfatal-errors -I$modules/opengl/src/main/c" $gl_files

# stb: image loading and writing, fonts, Vorbis and the rest, compiled in.
# shellcheck disable=SC2086
library lwjgl_stb "-Wfatal-errors -I$modules/stb/src/main/c" "$modules"/stb/src/generated/c/*.c -- -lm

# tinyfiledialogs: message boxes and file choosers (through the console
# when no dialog program is there).
# shellcheck disable=SC2086
library lwjgl_tinyfd "-I$modules/tinyfd/src/main/c" "$modules"/tinyfd/src/main/c/tinyfiledialogs.c \
	"$modules"/tinyfd/src/generated/c/*.c
