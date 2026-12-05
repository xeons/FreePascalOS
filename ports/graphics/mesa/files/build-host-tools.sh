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
# The build machine's tools Mesa's iris and ANV need while building:
# mesa_clc (OpenCL C to SPIR-V, through Clang and SPIRV-LLVM-Translator)
# and vtn_bindgen2 (C++ bindings of the SPIR-V kernels). Built once per
# work folder, natively, with the build machine's compilers, LLVM and
# Clang: SPIRV-LLVM-Translator first (pinned SPIR-V headers), then a native
# Mesa configured with nothing but those tools. Writes host-tools/native.ini,
# the meson native file the cross build finds them through.
#
#     build-host-tools.sh WORK SOURCE JOBS

set -e
WORK=$1
SOURCE=$2
JOBS=$3
TOOLS=$WORK/host-tools
TRANSLATOR=$WORK/work/SPIRV-LLVM-Translator-23.1.4
HEADERS=$WORK/work/SPIRV-Headers-5c6004e758e0c80185ef2cee93ae5c10fa342a5b

if [ -x "$TOOLS/bin/mesa_clc" ] && [ -x "$TOOLS/bin/vtn_bindgen2" ] && [ -f "$TOOLS/native.ini" ]; then
    exit 0
fi

# Only the build machine's own settings.
unset CC CXX CFLAGS CXXFLAGS CPPFLAGS LDFLAGS PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
mkdir -p "$TOOLS/bin"

cmake -S "$TRANSLATOR" -B "$WORK/host-spirv" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER=cc -DCMAKE_CXX_COMPILER=c++ \
    -DLLVM_DIR="$(llvm-config --cmakedir)" -DLLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR="$HEADERS" \
    -DCMAKE_INSTALL_PREFIX="$TOOLS" -DLLVM_INCLUDE_TESTS=OFF -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
ninja -C "$WORK/host-spirv" -j"$JOBS" install

[ -d "$WORK/host-mesa/meson-private" ] || PKG_CONFIG_PATH="$TOOLS/lib/pkgconfig" meson setup "$WORK/host-mesa" "$SOURCE" \
    --buildtype=release -Dmesa-clc=enabled -Dinstall-mesa-clc=true \
    -Dgallium-drivers= -Dvulkan-drivers= -Dplatforms= -Dglx=disabled -Degl=disabled -Dgbm=disabled \
    -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Dllvm=enabled -Dshared-llvm=enabled \
    -Dbuild-tests=false -Dtools= -Dvideo-codecs= -Dzstd=disabled -Dexpat=disabled -Dxmlconfig=disabled \
    -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled
ninja -C "$WORK/host-mesa" -j"$JOBS" src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2
cp "$WORK/host-mesa/src/compiler/clc/mesa_clc" "$WORK/host-mesa/src/compiler/spirv/vtn_bindgen2" "$TOOLS/bin/"

cat > "$TOOLS/native.ini" <<EOF
[binaries]
mesa_clc = '$TOOLS/bin/mesa_clc'
vtn_bindgen2 = '$TOOLS/bin/vtn_bindgen2'
EOF
