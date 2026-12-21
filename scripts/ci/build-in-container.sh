#!/usr/bin/env bash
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
# The continuous integration build, inside an Arch Linux container
# (scripts/ci/run-container.sh starts it; .github/workflows/ use both):
#
#   build-in-container.sh check     the loader, kernel, userland and disks,
#                                   then a boot of the system under QEMU
#                                   (KVM when /dev/kvm is there) running coretest
#   build-in-container.sh release   check's build with everything a release
#                                   carries: the C toolchain and the C ports,
#                                   firmware, the content blocker's lists and
#                                   the PDF CMaps; a live boot of the installer
#                                   image; then the release files in dist/
#   build-in-container.sh checked   check's build as the checked build
#                                   (make CHECKED=1: range and overflow checks
#                                   in the kernel and the userland, in
#                                   build/amd64-checked), booted with coretest,
#                                   then the panic trace test (a failed check
#                                   must name its line); no release files.
#                                   Its system disk takes the normal build's
#                                   ports (made once in build/amd64/ports;
#                                   without the C toolchain, as in check, no
#                                   C port is built)
#
# The source is at /source; downloads go to ~/Downloads/sources as on a
# developer's machine (the workflows keep that folder and the toolchain
# between runs).

set -euo pipefail

mode=${1:-check}
case "$mode" in
    check|release|checked) ;;
    *) echo "usage: build-in-container.sh check|release|checked" >&2; exit 2 ;;
esac

# The packages docs/Building.md lists, with what the C toolchain, the
# ports and the downloads need.
packages=(
    base-devel git curl wget xz zstd unzip gnupg
    fpc fpc-src patch
    mtools dosfstools exfatprogs e2fsprogs ntfs-3g ntfsprogs util-linux
    python python-pillow python-cairo freetype2
    openssl terminus-font
    qemu-system-x86 edk2-ovmf
    cmake meson ninja pkgconf m4
)
# What the release's C ports run on the build machine (their port.toml's
# host and host_python dependencies): Mesa's llvm-config, Clang,
# SPIRV-Tools, glslangValidator and its generators' PyYAML and packaging,
# and mupen64plus-next's nasm.
if [ "$mode" = release ]; then
    packages+=(llvm clang spirv-tools glslang python-yaml python-packaging nasm)
fi
pacman -Syu --noconfirm --needed "${packages[@]}"

cd /source
git config --global --add safe.directory /source
jobs=$(nproc)

section() {
    echo "::group::$*"
}
end_section() {
    echo "::endgroup::"
}

if [ "$mode" = checked ]; then
    export CHECKED=1
    build_directory=build/amd64-checked
else
    build_directory=build/amd64
fi

# The Pascal builds' output is kept for the warning check below: no
# compiler warning in our own sources (docs/architecture/toolchain.md,
# "Warnings").
build_log=$(mktemp)

section "Compiler, loader and kernel"
make -j"$jobs" 2>&1 | tee -a "$build_log"
end_section

if [ "$mode" = release ]; then
    # A release carries every port of ports/image.list: one that cannot
    # be built (a tool missing, a download failing) fails the release
    # instead of leaving the port out.
    export PORTS_IMAGE_STRICT=1
    section "C toolchain"
    make c-toolchain JOBS="$jobs"
    end_section
    section "Firmware, filter lists and CMaps"
    make wifi-firmware
    make filter-lists
    make pdf-cmaps
    end_section
fi

section "Userland"
make userland 2>&1 | tee -a "$build_log"
end_section

section "System and test disks"
make system-disk test-disk 2>&1 | tee -a "$build_log"
end_section

section "Compiler warnings"
python3 -I scripts/check-build-warnings.py "$build_log"
end_section

section "Boot test (coretest)"
if [ -c /dev/kvm ] && [ -w /dev/kvm ]; then
    export ACCEL=kvm
fi
# Hosted runners are several times slower than a workstation: the last
# tests (graphics, software OpenGL) alone ran past test-qemu.sh's KVM
# limit of 420 seconds there, so CI allows 20 minutes either way.
export TEST_TIMEOUT=${TEST_TIMEOUT:-1200}
export TEST_SLOWNESS=${TEST_SLOWNESS:-3}
scripts/test-qemu.sh amd64 "$build_directory/esp" "$build_directory/test-disk.img" \
    "$build_directory/system-disk.img"
end_section

if [ "$mode" = checked ]; then
    section "Panic trace test (a failed check names its line)"
    scripts/test-panic-trace.sh amd64 "$build_directory/esp"
    end_section
    exit 0
fi

if [ "$mode" = release ]; then
    section "Installer image (live boot)"
    make installer-image
    scripts/test-installer-image.py build/amd64/installer.img
    end_section
fi

section "Release files"
make release-images
end_section
