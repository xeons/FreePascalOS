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
# Builds a disk image to write to a USB stick and boot a real UEFI PC
# from: everything on one stick, writable, for trying drivers on real
# machines (and bringing their logs and hardware reports back).
#
#   make-usb-image.sh <esp-directory> <system-disk-image> <usb-files-directory> <output-image>
#
# Layout (GPT):
#   1  EFI system partition, FAT32, USB_ESP_MIB (256) MiB, label FPOSBOOT:
#      \EFI\BOOT\BOOTX64.EFI (or BOOTAA64.EFI), \FreePascalOS\kernel.elf,
#      and from <usb-files-directory> options.txt and menu.txt (the boot
#      menu: normal, safe graphics, text mode, hardware report, ...);
#      \FreePascalOS\reports is where hwreport puts its reports.
#   2  the system volume (ext4, label FPOSROOT; USB_SYSTEM_PARTITION_NAME
#      names the partition) of <system-disk-image>,
#      grown to fill the rest of USB_IMAGE_MIB (7400) MiB: room for the
#      boot logs (/var/log/boot-N.log), reports, packages (the JDK takes
#      about 270 MiB) and whatever is tried there. 7400 MiB fits any
#      stick sold as 8 GB (8,000,000,000 bytes or a little less, about
#      7450-7630 MiB).
#
# The image is sparse: the stick takes about the files' size plus the
# partition tables, whatever the partitions' sizes. Needs sfdisk, mtools
# and e2fsprogs (e2fsck, resize2fs); no root privileges.

set -euo pipefail

esp_directory="$1"
system_disk_image="$2"
usb_files_directory="$3"
output_image="$4"

esp_mib=${USB_ESP_MIB:-256}
image_mib=${USB_IMAGE_MIB:-7400}
# The system partition's GPT name (the installer image's is FPOSLIVE).
system_partition_name=${USB_SYSTEM_PARTITION_NAME:-FPOSROOT}
sector_size=512
first_partition_sector=2048          # 1 MiB, the usual alignment
efi_system_partition_type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
linux_file_system_type=0FC63DAF-8483-4772-8E79-3D69D8477DE4

for tool in sfdisk mformat mcopy mmd e2fsck resize2fs; do
    command -v "$tool" > /dev/null || { echo "$tool is needed (util-linux, mtools, e2fsprogs)"; exit 1; }
done

work_directory="$output_image.parts"
rm -rf "$work_directory"
mkdir -p "$work_directory"
trap 'rm -rf "$work_directory"' EXIT

# The system disk image is a GPT disk with one partition: take the
# partition out, check it and grow it.
read -r system_start system_sectors < <(sfdisk --dump "$system_disk_image" |
    sed -n 's/.*start= *\([0-9]*\), size= *\([0-9]*\).*/\1 \2/p' | head -n 1)
system_partition="$work_directory/system.ext4"
dd if="$system_disk_image" of="$system_partition" bs=$sector_size skip="$system_start" \
    count="$system_sectors" conv=sparse status=none
# The image: 1 MiB before the first partition, 1 MiB after the last for
# the backup GPT.
system_mib=$(( image_mib - 1 - esp_mib - 1 ))
content_mib=$(( system_sectors * sector_size / 1048576 ))
if (( system_mib < content_mib )); then
    echo "make-usb-image: USB_IMAGE_MIB=$image_mib MiB leaves the system volume $system_mib MiB;" \
        "its files need $content_mib MiB" >&2
    exit 1
fi
e2fsck -fy "$system_partition" > /dev/null 2>&1 || [[ $? -le 1 ]]
resize2fs -f "$system_partition" "${system_mib}M" > /dev/null 2>&1

# The EFI system partition.
esp_partition="$work_directory/esp.fat"
truncate -s "${esp_mib}M" "$esp_partition"
mformat -i "$esp_partition" -F -v FPOSBOOT ::
(cd "$esp_directory" && find . -mindepth 1 -type d | sort) | while read -r directory; do
    mmd -i "$esp_partition" "::/${directory#./}"
done
(cd "$esp_directory" && find . -type f | sort) | while read -r file; do
    mcopy -i "$esp_partition" "$esp_directory/${file#./}" "::/${file#./}"
done
mmd -i "$esp_partition" ::/FreePascalOS/reports 2> /dev/null || true
for file in options.txt menu.txt; do
    if [[ -f "$usb_files_directory/$file" ]]; then
        mcopy -o -i "$esp_partition" "$usb_files_directory/$file" "::/FreePascalOS/$file"
    fi
done

# The whole disk: the two partitions and room for the backup GPT.
system_first_sector=$(( first_partition_sector + esp_mib * 2048 ))
total_mib=$(( 1 + esp_mib + system_mib + 1 ))
rm -f "$output_image"
truncate -s "${total_mib}M" "$output_image"
sfdisk --quiet "$output_image" <<EOF
label: gpt
start=${first_partition_sector}, size=${esp_mib}MiB, type=${efi_system_partition_type}, name="EFI System"
start=${system_first_sector}, size=${system_mib}MiB, type=${linux_file_system_type}, name="${system_partition_name}"
EOF
dd if="$esp_partition" of="$output_image" bs=1M seek=1 conv=notrunc,sparse status=none
dd if="$system_partition" of="$output_image" bs=$sector_size seek="$system_first_sector" \
    conv=notrunc,sparse status=none

used_mib=$(du -m "$output_image" | cut -f1)
echo "USB image: $output_image ($total_mib MiB: EFI system partition $esp_mib MiB," \
    "system volume $system_mib MiB grown from $content_mib MiB; $used_mib MiB used)"
