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

# LWJGL 2's native library for FreePascalOS, liblwjgl64.so (the name
# LWJGL loads on 64-bit systems), as platform_build/linux_ant/build.xml
# builds Linux's: the common sources (memory, OpenAL and OpenGL's
# loaders), the generated OpenAL and OpenGL stubs and Linux's OpenAL
# loader (dlopen), with src/native/freepascalos in place of the X11 and
# GLX code (the display server's windows, Mesa's EGL). OpenCL, OpenGL ES
# and the AWT surface lock are left out: their classes find no natives,
# and nothing calls them unasked. Linux's version script keeps the JNI
# functions exported and nothing else.
#
#   build-natives.sh SOURCE JAVA-OUTPUT JDK OUTPUT
#
# CC and CFLAGS are the cross compiler's (the ports tool sets them);
# JAVA-OUTPUT is build-java.sh's (headers/, generated/native/); JDK gives
# jni.h and jni_md.h.
set -eu

source_tree=$1
java_output=$2
jdk=$3
output=$4
native="$source_tree/src/native"

mkdir -p "$output/objects"
flags="${CFLAGS:-} -O2 -Wall -Wno-unused-but-set-variable -Wno-unused-variable -Wno-pointer-sign -fPIC -std=gnu99
-I$jdk/include -I$jdk/include/linux -I$java_output/headers -I$native/common -I$native/common/opengl
-I$native/freepascalos"

sources=""
for file in "$native"/common/*.c; do
    case "$(basename "$file")" in
        extcl.c|org_lwjgl_opencl_*|org_lwjgl_opengl_AWTSurfaceLock.c) ;;
        *) sources="$sources $file" ;;
    esac
done
sources="$sources $(ls "$native"/common/opengl/*.c) $(ls "$java_output"/generated/native/openal/*.c)"
sources="$sources $(ls "$java_output"/generated/native/opengl/*.c) $native/linux/linux_al.c"
sources="$sources $(ls "$native"/freepascalos/*.c)"

objects=""
for file in $sources; do
    object="$output/objects/$(basename "$file" .c).o"
    # shellcheck disable=SC2086
    ${CC:-cc} $flags -c "$file" -o "$object"
    objects="$objects $object"
done
# shellcheck disable=SC2086
${CC:-cc} -shared -O2 -Wl,--version-script="$native/linux/lwjgl.map" -o "$output/liblwjgl64.so" $objects \
    ${LDFLAGS:-} -ldl -lm -lpthread
