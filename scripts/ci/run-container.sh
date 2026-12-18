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
# Runs scripts/ci/build-in-container.sh in an Arch Linux container with
# the repository at /source, docker or podman (whichever is there):
#
#   run-container.sh check|release [downloads-directory]
#
# downloads-directory (default ~/Downloads/sources) is the container's
# ~/Downloads/sources, so the downloads are kept between runs. /dev/kvm
# is passed in when the machine has it.

set -euo pipefail

mode=${1:-check}
downloads=${2:-$HOME/Downloads/sources}
source_directory=$(cd "$(dirname "$0")/../.." && pwd)
engine=${CONTAINER_ENGINE:-}
if [ -z "$engine" ]; then
    if command -v docker > /dev/null; then engine=docker; else engine=podman; fi
fi
image=${CI_IMAGE:-docker.io/library/archlinux:latest}

mkdir -p "$downloads"
devices=()
if [ -c /dev/kvm ]; then
    devices=(--device /dev/kvm)
fi
exec "$engine" run --rm "${devices[@]}" \
    --volume "$source_directory:/source" \
    --volume "$downloads:/root/Downloads/sources" \
    "$image" /source/scripts/ci/build-in-container.sh "$mode"
