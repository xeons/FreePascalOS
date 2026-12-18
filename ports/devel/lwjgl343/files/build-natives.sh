#!/bin/sh
# LWJGL 3.4.3's shared libraries for FreePascalOS, built as config/linux/build.xml
# builds them for Linux (LWJGL's Ant build needs a JDK on the build
# machine, and only its "compile-native-platform" step makes C): the
# same sources, flags and version script, with the system's libffi.
#
#   build-natives.sh SOURCE JNI-HEADERS SYSROOT OUTPUT
#
# CC, CXX, CFLAGS, CXXFLAGS and LDFLAGS come from the ports system (the cross compiler
# and the sysroot, which holds libffi.a).
set -eu

source=$1
jni=$2
sysroot=$3
output=$4
modules=$source/modules/lwjgl
mkdir -p "$output"

common="-std=gnu11 -O2 -fPIC -pthread -DNDEBUG -DLWJGL_LINUX -DLWJGL_x64 -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64"
common="$common -I$jni -I$modules/core/src/main/c -I$modules/core/src/main/c/linux"
link="-shared -z noexecstack -pthread -Wl,--no-undefined -Wl,--version-script,$source/config/linux/version.script"

# library NAME FLAGS FILES... [-- LINK-ARGUMENTS...]: compiles the files
# into lib$NAME.so; C++ files (.cpp) with C++20 and linked by the C++
# compiler, as LWJGL's lang="c++" modules are.
library() {
	name=$1
	flags=$2
	shift 2
	objects=$output/$name.objects
	linker=$CC
	rm -rf "$objects"
	mkdir -p "$objects"
	while [ $# -gt 0 ] && [ "$1" != "--" ]; do
		case $1 in
		*.cpp)
			object=$objects/$(basename "$1" .cpp).o
			# shellcheck disable=SC2086
			$CXX $CXXFLAGS $(echo "$common" | sed 's/-std=gnu11/-std=gnu++2a/') $flags -c "$1" -o "$object"
			linker=$CXX
			;;
		*)
			object=$objects/$(basename "$1" .c).o
			# shellcheck disable=SC2086
			$CC $CFLAGS $common $flags -c "$1" -o "$object"
			;;
		esac
		shift
	done
	[ $# -gt 0 ] && shift
	# shellcheck disable=SC2086
	$linker $LDFLAGS $link -o "$output/lib$name.so" "$objects"/*.o "$@"
	rm -rf "$objects"
}

# Core: memory, the dynamic linker, JNI helpers and libffi for calls and
# upcalls. liburing (io_uring) is Linux's own and left out: its Java
# classes find no native methods, and nothing loads them unasked.
core_files=$(ls "$modules"/core/src/main/c/*.c "$modules"/core/src/generated/c/*.c \
	"$modules"/core/src/generated/c/linux/*.c | grep -v liburing)
# shellcheck disable=SC2086
library lwjgl "-Werror -Wall -Wextra -pedantic" $core_files -- "$sysroot/usr/local/lib/libffi.a" -ldl

# OpenGL: the function pointers' JNI side (contexts come from GLFW and EGL).
gl_files=$(ls "$modules"/opengl/src/generated/c/*.c | grep -v org_lwjgl_opengl_WGL.c)
# shellcheck disable=SC2086
library lwjgl_opengl "-Werror -Wfatal-errors -I$modules/opengl/src/main/c" $gl_files

# stb: image loading and writing, fonts, Vorbis and the rest, compiled in.
# shellcheck disable=SC2086
library lwjgl_stb "-Werror -Wfatal-errors -I$modules/stb/src/main/c" "$modules"/stb/src/generated/c/*.c -- -lm

# tinyfiledialogs: message boxes and file choosers (through the console
# when no dialog program is there).
# shellcheck disable=SC2086
library lwjgl_tinyfd "-I$modules/tinyfd/src/main/c" "$modules"/tinyfd/src/main/c/tinyfiledialogs.c \
	"$modules"/tinyfd/src/generated/c/*.c

# The Vulkan Memory Allocator (C++), with LWJGL's Vulkan headers: Vulkan's
# functions are handed to it (VmaVulkanFunctions), so it links to no
# Vulkan library.
# shellcheck disable=SC2086
library lwjgl_vma "-I$modules/vma/src/main/c -I$modules/vulkan/src/main/c" "$modules"/vma/src/generated/c/*.cpp
