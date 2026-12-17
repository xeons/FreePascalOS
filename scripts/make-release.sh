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
# Packs the release files into dist/ (make release-images):
#
#   make-release.sh <version> <usb-image> <output-directory>
#
#   FreePascalOS-<version>-amd64-usb.img.xz   the USB stick image (make usb-image):
#                                              boots a UEFI PC or QEMU, system volume included
#   SHA256SUMS                                 the files' SHA-256 checksums
#
# The image is sparse; xz keeps the holes out of the download. Write it with
#   xz -dc FreePascalOS-<version>-amd64-usb.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync

set -euo pipefail

if [ $# -ne 3 ]; then
    echo "usage: make-release.sh <version> <usb-image> <output-directory>" >&2
    exit 2
fi
version=$1
usb_image=$2
output=$3

case "$version" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) echo "make-release: '$version' is not a version (shared/SystemVersion.pas)" >&2; exit 1 ;;
esac

mkdir -p "$output"
name="FreePascalOS-$version-amd64-usb.img.xz"
xz -T0 -6 -c "$usb_image" > "$output/$name.part"
mv "$output/$name.part" "$output/$name"
(cd "$output" && sha256sum "$name" > SHA256SUMS)
echo "release files in $output:"
ls -l "$output"
