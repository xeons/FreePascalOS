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
# Downloads the graphics firmware scripts/gpu-firmware.list names and the
# Wi-Fi firmware scripts/wifi-firmware.list names, the Bluetooth
# firmware scripts/bluetooth-firmware.list names and the Ethernet
# firmware scripts/ethernet-firmware.list names, from
# linux-firmware's official repository, into DIRECTORY (default
# ~/Downloads/sources/linux-firmware): a shallow clone that checks out
# only those files, their licences and WHENCE. Run again, it updates the
# clone to linux-firmware's newest commit.
#
#   fetch-gpu-firmware.sh [DIRECTORY]
#
# The files are never put in this repository; make system-disk copies
# them into the system disk's /lib/firmware when they are there.

set -euo pipefail

repository=https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git
directory="${1:-$HOME/Downloads/sources/linux-firmware}"
lists=("$(dirname "$0")/gpu-firmware.list" "$(dirname "$0")/wifi-firmware.list"
       "$(dirname "$0")/wifi-firmware-test.list" "$(dirname "$0")/bluetooth-firmware.list"
       "$(dirname "$0")/ethernet-firmware.list")

patterns=(/WHENCE)
for list in "${lists[@]}"; do
    while read -r pattern licence; do
        [[ -z "$pattern" || "$pattern" == \#* ]] && continue
        patterns+=("/$pattern" "/LICENSES/$licence" "/$licence")
    done < "$list"
done

if [[ ! -d "$directory/.git" ]]; then
    git clone --depth 1 --filter=blob:none --no-checkout "$repository" "$directory"
    git -C "$directory" sparse-checkout set --no-cone "${patterns[@]}"
    git -C "$directory" checkout -f
else
    git -C "$directory" sparse-checkout set --no-cone "${patterns[@]}"
    git -C "$directory" fetch --depth 1 origin
    git -C "$directory" reset --hard FETCH_HEAD
fi
echo "linux-firmware $(git -C "$directory" log -1 --format='%h (%cs)') in $directory:"
(cd "$directory" && find amdgpu i915 intel rtw88 rtw89 mediatek ath10k ath11k rtl_nic -type f 2> /dev/null | wc -l | xargs echo "  files:")

# The Raspberry Pis' Bluetooth patches (scripts/bluetooth-firmware-rpi.list)
# from Raspberry Pi's bluez-firmware repository, beside the linux-firmware
# download: the same kind of shallow, sparse clone.
rpi_repository=https://github.com/RPi-Distro/bluez-firmware
rpi_directory="$(dirname "$directory")/bluez-firmware-rpi"
rpi_patterns=()
while read -r path name licence; do
    [[ -z "$path" || "$path" == \#* ]] && continue
    rpi_patterns+=("/$path" "/$licence")
done < "$(dirname "$0")/bluetooth-firmware-rpi.list"
if [[ ! -d "$rpi_directory/.git" ]]; then
    git clone --depth 1 --filter=blob:none --no-checkout "$rpi_repository" "$rpi_directory"
    git -C "$rpi_directory" sparse-checkout set --no-cone "${rpi_patterns[@]}"
    git -C "$rpi_directory" checkout -f
else
    git -C "$rpi_directory" sparse-checkout set --no-cone "${rpi_patterns[@]}"
    git -C "$rpi_directory" fetch --depth 1 origin
    git -C "$rpi_directory" reset --hard FETCH_HEAD
fi
echo "bluez-firmware (Raspberry Pi) $(git -C "$rpi_directory" log -1 --format='%h (%cs)') in $rpi_directory"
