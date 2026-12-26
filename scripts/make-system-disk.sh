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
# Builds the system volume: an ext4 file system labelled FPOSROOT that the
# kernel uses as "/" for user programs.
#
#   make-system-disk.sh <user-build-directory> <output-image>
#
# Layout:
#   /bin   programs (from <user-build-directory>/bin)
#   /app   graphical programs, a folder each (from <user-build-directory>/app)
#   /lib   shared libraries (from <user-build-directory>/lib)
#   /etc   configuration (from userland/data/etc), with the service
#          definitions in /etc/services and the system's settings in
#          /etc/settings (empty: programs keep what root changes there)
#   /var/log  the services' logs (the service manager writes them)
#   /var/db/pkg, /var/cache/pkg, /etc/pkg/keys   pkg's database, its
#                   downloads and the keys of its repositories
#   /usr/local   ported software: the packages ports/image.list names,
#                   installed (and recorded in /var/db/pkg) by
#                   scripts/ports.py install-to-image into
#                   build/ARCH/ports/image-root, copied here with the
#                   package coretest installs (/var/cache/pkg)
#   /var/lib/network  the network service's state of each interface
#   /lib/contentblocking   the content blocker's catalogue of filter lists
#                   and, when make filter-lists downloaded them, the
#                   default lists compiled, with their licences, and
#                   their texts in lists/ (the browser compiles the
#                   user's choice from them offline) (and the Public
#                   Suffix List, also in /usr/share/publicsuffix)
#   /lib/pdf/cmaps  libpdf's predefined CMaps, compiled from Adobe's
#                   cmap-resources (make pdf-cmaps) or poppler-data's,
#                   with their licence
#   /lib/keyboard/layouts   the keyboard layouts (NAME.layout, from
#                   userland/data/keyboard/layouts, with xkeyboard-config's
#                   licence they were translated under)
#   /lib/fonts, /lib/pointers   the fonts and the pointer's shapes (its
#                   pictures too, from <user-build-directory>/pointers)
#   /usr/share/icons   the icon theme (from <user-build-directory>/icons)
#   /usr/share/zoneinfo   the IANA time zone database (tzdata.zi,
#                   zone.tab, zone1970.tab, iso3166.tab, its licence),
#                   from the build machine (<user-build-directory>/zoneinfo)
#   /usr/lib, /usr/bin  the C runtime (mlibc's ld.so and libc.so,
#                   libgcc_s, libstdc++, the C.UTF-8 locale in
#                   /usr/lib/locale) and the C test programs (from
#                   <user-build-directory>/usr, see toolchain/c-runtime.mk)
#   /lib/firmware   firmware devices load: the graphics, Wi-Fi,
#                   Bluetooth and Ethernet firmware of
#                   scripts/gpu-firmware.list, wifi-firmware.list,
#                   bluetooth-firmware.list and ethernet-firmware.list
#                   from a linux-firmware download,
#                   LINUX_FIRMWARE_DIRECTORY, when there is one
#                   (scripts/fetch-gpu-firmware.sh), with linux-firmware's
#                   licences and a WHENCE for each list
#   /lib/modules/VERSION  the kernel's modules (KERNEL_MODULE_DIRECTORY,
#                   build/ARCH/modules/lib/modules: scripts/build-modules.py),
#                   the signed .fmod files and their modules.index
#   /tmp, /home
#
# The image is a whole disk with a GPT partition table and one partition,
# populated with mke2fs -d, so no root privileges are needed.
#
# For other systems built from the same files (the installer image's
# live system, scripts/make-installer-image.sh):
#   SYSTEM_VOLUME_LABEL     the volume's label (FPOSROOT)
#   STAGING_NAME            the folder under <user-build-directory> the
#                           files are put together in (root)
#   EXTRA_ROOT_DIRECTORY    a folder copied over the files last (its files
#                           replace those of the same path)
#   EXTRA_DEBUGFS_SCRIPT    debugfs commands run after the ownership ones
#                           (owners and modes of what the extra folder
#                           brought)
#
# FIRST_BOOT=yes puts the first-boot marker /etc/firstboot on the disk
# (Sys.FirstBoot): an image to write to a machine ready-made, which asks
# for the language, time zone, keyboard, first user, computer name and
# network at its first boot (make system-disk FIRST_BOOT=yes).

set -euo pipefail

user_build_directory="$1"
output_image="$2"
# The image is at least 64 MiB, more when what goes on it needs it (the
# fonts, userland/data/fonts put in by scripts/install-fonts.py):
# its contents and a seventh more for the file system, with 24 MiB to
# spare, in whole 8 MiB.
minimum_image_size_mib=64
partition_start_sector=2048

script_directory=$(dirname "$0")
source_directory=$(cd "$script_directory/.." && pwd)
volume_label=${SYSTEM_VOLUME_LABEL:-FPOSROOT}
staging_directory="$user_build_directory/${STAGING_NAME:-root}"
partition_image="$output_image.partition"

rm -rf "$staging_directory"
mkdir -p "$staging_directory"/{bin,lib,etc,etc/settings,tmp,dev,dev/shm,home/user,var/log,var/lib/network}
mkdir -p "$staging_directory"/{var/db/pkg,var/cache/pkg,etc/pkg/keys}
# AUTHORIZED_KEYS (a public key file, e.g. ~/.ssh/id_ed25519.pub) lets
# that key log in as "user" over SSH: for a board on the desk.
if [[ -n "${AUTHORIZED_KEYS:-}" ]]; then
    mkdir -p "$staging_directory/home/user/.ssh"
    cp "$AUTHORIZED_KEYS" "$staging_directory/home/user/.ssh/authorized_keys"
fi
cp "$user_build_directory"/bin/* "$staging_directory/bin/"
cp "$user_build_directory"/lib/*.so "$staging_directory/lib/"
# The kernel's modules (/lib/modules/<version>/).
if [[ -n "${KERNEL_MODULE_DIRECTORY:-}" && -d "$KERNEL_MODULE_DIRECTORY" ]]; then
    mkdir -p "$staging_directory/lib/modules"
    cp -r "$KERNEL_MODULE_DIRECTORY"/. "$staging_directory/lib/modules/"
fi
# User-mode driver packages (/lib/drivers/<name>/: the library, which
# /bin/driverhost loads, and its manifest, driver.toml, which the driver
# service reads into the driver index).
if [[ -d "$user_build_directory/lib/drivers" ]]; then
    mkdir -p "$staging_directory/lib/drivers"
    for driver_library in "$user_build_directory"/lib/drivers/*.so; do
        driver_name=$(basename "$driver_library" .so)
        mkdir -p "$staging_directory/lib/drivers/$driver_name"
        cp "$driver_library" "$staging_directory/lib/drivers/$driver_name/"
        if [[ -f "$user_build_directory/lib/drivers/$driver_name.toml" ]]; then
            cp "$user_build_directory/lib/drivers/$driver_name.toml" \
                "$staging_directory/lib/drivers/$driver_name/driver.toml"
        fi
    done
fi
# The parity files (kernel/parity/<driver>.toml: what of the Linux
# driver it follows is done, partly done or missing), as
# /lib/drivers/<driver>/parity.toml for the Device Manager's Parity tab
# and drivers show.
for parity_file in "$source_directory"/kernel/parity/*.toml; do
    [[ -f "$parity_file" ]] || continue
    driver_name=$(basename "$parity_file" .toml)
    mkdir -p "$staging_directory/lib/drivers/$driver_name"
    cp "$parity_file" "$staging_directory/lib/drivers/$driver_name/parity.toml"
done
# The C runtime and the C test programs (/usr/lib, /usr/bin), when the
# C toolchain is built (make c-runtime).
if [[ -d "$user_build_directory/usr" ]]; then
    mkdir -p "$staging_directory/usr"
    cp -r "$user_build_directory"/usr/* "$staging_directory/usr/"
fi
# loadertest's crafted ELF files (scripts/make-crafted-elves.py) and a
# set-user-ID copy of true for its race through a swapped link.
if [[ -d "$user_build_directory/loadertest" ]]; then
    mkdir -p "$staging_directory/usr/lib/loadertest"
    cp "$user_build_directory"/loadertest/* "$staging_directory/usr/lib/loadertest/"
    if [[ -f "$staging_directory/bin/true" ]]; then
        cp "$staging_directory/bin/true" "$staging_directory/usr/lib/loadertest/suid-true"
    fi
fi
# The graphical programs, each in a folder of its own (/app/NAME: the
# executable, program.info and its own icons), without the build's
# stamps. Only programs the source still has (userland/apps/NAME or
# userland/apps/demos/NAME with a program.info): a folder an older
# build left for a program since removed or renamed stays off the disk.
if [[ -d "$user_build_directory/app" ]]; then
    mkdir -p "$staging_directory/app"
    for app_folder in "$user_build_directory"/app/*/; do
        app_name=$(basename "$app_folder")
        if [[ -f "$source_directory/userland/apps/$app_name/program.info" ||
              -f "$source_directory/userland/apps/demos/$app_name/program.info" ]]; then
            cp -r "$app_folder" "$staging_directory/app/$app_name"
        else
            echo "make-system-disk: leaving out $app_name (no such program in the source)"
        fi
    done
    find "$staging_directory/app" -name .installed -delete
fi
# The fonts graphical programs draw with (libfont).
if [[ -d "$user_build_directory/fonts" ]]; then
    mkdir -p "$staging_directory/lib/fonts"
    cp -r "$user_build_directory"/fonts/* "$staging_directory/lib/fonts/"
fi
# The content blocker's filters: the catalogue of lists and, when the
# default lists were downloaded (make filter-lists), their compiled image
# with licence notes and their texts (lists/); the Public Suffix List with
# them, also where programs look for it.
if [[ -d "$user_build_directory/filters" ]]; then
    mkdir -p "$staging_directory/lib/contentblocking"
    cp -r "$user_build_directory"/filters/* "$staging_directory/lib/contentblocking/"
    if [[ -f "$user_build_directory/filters/public_suffix_list.dat" ]]; then
        mkdir -p "$staging_directory/usr/share/publicsuffix"
        cp "$user_build_directory/filters/public_suffix_list.dat" "$staging_directory/usr/share/publicsuffix/"
    fi
fi
# libpdf's predefined CMaps, compiled (Pdf.CompactCMaps), with their
# licence: when they were downloaded (make pdf-cmaps) or the build
# machine has poppler-data's.
if [[ -f "$user_build_directory/pdf-cmaps/LICENSE" ]]; then
    mkdir -p "$staging_directory/lib/pdf/cmaps"
    cp "$user_build_directory"/pdf-cmaps/* "$staging_directory/lib/pdf/cmaps/"
fi
# The keyboard layouts (Sys.KeyboardLayoutFiles reads them; the kernel
# has only US of its own).
if compgen -G "$source_directory/userland/data/keyboard/layouts/*.layout" > /dev/null; then
    mkdir -p "$staging_directory/lib/keyboard/layouts"
    cp "$source_directory"/userland/data/keyboard/layouts/* "$staging_directory/lib/keyboard/layouts/"
fi
# The pointer's shapes, which the display server reads (it has built-in
# ones for any that are missing).
if compgen -G "$source_directory/userland/data/pointers/*.pointer" > /dev/null; then
    mkdir -p "$staging_directory/lib/pointers"
    cp "$source_directory"/userland/data/pointers/*.pointer "$staging_directory/lib/pointers/"
fi
# The pointer's pictures in several sizes (drawn at build time), which
# the display server prefers to the patterns above.
if compgen -G "$user_build_directory/pointers/*.cur" > /dev/null; then
    mkdir -p "$staging_directory/lib/pointers"
    cp "$user_build_directory"/pointers/*.cur "$staging_directory/lib/pointers/"
fi
# The icon theme (drawn at build time); programs draw their own pictures
# for any icon missing here.
if compgen -G "$user_build_directory/icons/*.ico" > /dev/null; then
    mkdir -p "$staging_directory/usr/share/icons"
    cp "$user_build_directory"/icons/*.ico "$user_build_directory"/icons/index.txt "$staging_directory/usr/share/icons/"
fi
# The time zone database (Sys.TimeZones has a built-in table of the
# common zones for a disk without it).
if [[ -f "$user_build_directory/zoneinfo/tzdata.zi" ]]; then
    mkdir -p "$staging_directory/usr/share/zoneinfo"
    cp "$user_build_directory"/zoneinfo/* "$staging_directory/usr/share/zoneinfo/"
fi
# The firmware drivers load into their devices (the graphics, Wi-Fi,
# Bluetooth and Ethernet firmware the scripts/*-firmware.list files
# name), from a
# linux-firmware download (scripts/fetch-gpu-firmware.sh) when
# LINUX_FIRMWARE_DIRECTORY names one that is there: never part of this
# repository, so skipped without a word otherwise.
copy_listed_firmware() {
    local firmware_directory="$1" list="$2" kind="$3" whence="$4" target="$staging_directory/lib/firmware"
    local pattern licence file copied=0 licences=()
    while read -r pattern licence; do
        [[ -z "$pattern" || "$pattern" == \#* ]] && continue
        for file in "$firmware_directory"/$pattern; do
            if [[ ! -f "$file" ]]; then
                # A name linux-firmware's install makes as a link
                # (WHENCE "Link: intel/ibt-0040-4150.sfi -> ibt-0040-0041.sfi"):
                # the file it points at, under the linked name.
                local link
                link=$(sed -n "s|^Link: $pattern -> ||p" "$firmware_directory/WHENCE" 2> /dev/null | head -n 1)
                [[ -n "$link" && -f "$firmware_directory/$(dirname "$pattern")/$link" ]] || continue
                mkdir -p "$target/$(dirname "$pattern")"
                cp "$firmware_directory/$(dirname "$pattern")/$link" "$target/$pattern"
                copied=$((copied + 1))
                [[ " ${licences[*]} " == *" $licence "* ]] || licences+=("$licence")
                continue
            fi
            mkdir -p "$target/$(dirname "$pattern")"
            cp "$file" "$target/$(dirname "$pattern")/"
            copied=$((copied + 1))
            [[ " ${licences[*]} " == *" $licence "* ]] || licences+=("$licence")
        done
    done < "$list"
    (( copied > 0 )) || return 0
    for licence in "${licences[@]}"; do
        for file in "$firmware_directory/LICENSES/$licence" "$firmware_directory/$licence"; do
            if [[ -f "$file" ]]; then
                cp "$file" "$target/$licence"
                break
            fi
        done
    done
    {
        echo "$kind firmware, copied unmodified from linux-firmware"
        echo "(https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git,"
        echo "commit $(git -C "$firmware_directory" log -1 --format='%H, %cs' 2> /dev/null || echo unknown))."
        echo "It is not part of FreePascalOS and not covered by its licence: it is"
        echo "distributed under its vendors' terms, in ${licences[*]} beside this file"
        echo "(linux-firmware's WHENCE has each file's entry)."
    } > "$target/$whence"
    echo "$kind firmware: $copied files from $firmware_directory"
}
if [[ -n "${LINUX_FIRMWARE_DIRECTORY:-}" && -d "${LINUX_FIRMWARE_DIRECTORY:-}" ]]; then
    copy_listed_firmware "$LINUX_FIRMWARE_DIRECTORY" "$source_directory/scripts/gpu-firmware.list" Graphics WHENCE.gpu
    copy_listed_firmware "$LINUX_FIRMWARE_DIRECTORY" "$source_directory/scripts/wifi-firmware.list" Wi-Fi WHENCE.wifi
    copy_listed_firmware "$LINUX_FIRMWARE_DIRECTORY" "$source_directory/scripts/bluetooth-firmware.list" Bluetooth WHENCE.bluetooth
    copy_listed_firmware "$LINUX_FIRMWARE_DIRECTORY" "$source_directory/scripts/ethernet-firmware.list" Ethernet WHENCE.ethernet
fi
# The Raspberry Pis' Bluetooth patches (scripts/bluetooth-firmware-rpi.list)
# from Raspberry Pi's bluez-firmware download beside linux-firmware's
# (scripts/fetch-gpu-firmware.sh), under the names its package installs.
rpi_bluetooth_directory="${RPI_BLUETOOTH_FIRMWARE_DIRECTORY:-}"
if [[ -z "$rpi_bluetooth_directory" && -n "${LINUX_FIRMWARE_DIRECTORY:-}" ]]; then
    rpi_bluetooth_directory="$(dirname "$LINUX_FIRMWARE_DIRECTORY")/bluez-firmware-rpi"
fi
if [[ -n "$rpi_bluetooth_directory" && -d "$rpi_bluetooth_directory" ]]; then
    rpi_copied=0
    rpi_licences=()
    while read -r path name licence; do
        [[ -z "$path" || "$path" == \#* ]] && continue
        [[ -f "$rpi_bluetooth_directory/$path" ]] || continue
        mkdir -p "$staging_directory/lib/firmware/$(dirname "$name")"
        cp "$rpi_bluetooth_directory/$path" "$staging_directory/lib/firmware/$name"
        rpi_copied=$((rpi_copied + 1))
        if [[ -f "$rpi_bluetooth_directory/$licence" ]]; then
            cp "$rpi_bluetooth_directory/$licence" "$staging_directory/lib/firmware/$(dirname "$name")/$(basename "$licence")"
            [[ " ${rpi_licences[*]} " == *" $(basename "$licence") "* ]] || rpi_licences+=("$(basename "$licence")")
        fi
    done < "$source_directory/scripts/bluetooth-firmware-rpi.list"
    if (( rpi_copied > 0 )); then
        {
            echo "Raspberry Pi Bluetooth firmware, copied unmodified from Raspberry Pi's bluez-firmware"
            echo "(https://github.com/RPi-Distro/bluez-firmware,"
            echo "commit $(git -C "$rpi_bluetooth_directory" log -1 --format='%H, %cs' 2> /dev/null || echo unknown))."
            echo "It is not part of FreePascalOS and not covered by its licence: it is"
            echo "distributed under its vendor's terms, in ${rpi_licences[*]} beside the files."
        } > "$staging_directory/lib/firmware/WHENCE.bluetooth-rpi"
        echo "Raspberry Pi Bluetooth firmware: $rpi_copied files from $rpi_bluetooth_directory"
    fi
fi
# The native Free Pascal compiler (/bin/fpc, /bin/ppcx64 or ppca64,
# /etc/fpc.cfg, the units in /usr/lib/fpc), when it was built
# (toolchain/fpc/fpc.mk; NATIVE_FPC=no leaves it out). Of Free Pascal's
# packages (the folders marked .built) only those NATIVE_FPC_PACKAGES
# names go on the disk ("all": every one).
if [[ -d "$user_build_directory/fpc-root" && "${NATIVE_FPC:-yes}" == yes ]]; then
    cp -r "$user_build_directory"/fpc-root/. "$staging_directory/"
    find "$staging_directory/usr/lib/fpc" -name .staged -delete
    native_fpc_packages=" ${NATIVE_FPC_PACKAGES:-all} "
    while IFS= read -r built_marker; do
        package_directory=$(dirname "$built_marker")
        if [[ "$native_fpc_packages" != *" all "* && "$native_fpc_packages" != *" $(basename "$package_directory") "* ]]; then
            rm -r "${package_directory:?}"
        else
            rm "$built_marker"
        fi
    done < <(find "$staging_directory/usr/lib/fpc" -name .built)
fi
if compgen -G "$source_directory/userland/data/etc/*" > /dev/null; then
    cp -r "$source_directory"/userland/data/etc/* "$staging_directory/etc/"
fi
# Ported software installed as packages (ports/ports.mk makes this
# folder: ports/image.list's packages and pkg's database of them;
# PORTS_IMAGE_ROOT names it, the checked build's being the normal
# build's).
ports_image_root="${PORTS_IMAGE_ROOT:-$user_build_directory/../ports/image-root}"
if [[ -d "$ports_image_root" ]]; then
    cp -a "$ports_image_root"/. "$staging_directory/"
fi
# Programs that behave differently by the name they are started as:
# "[" is test, chgrp is chown, dir and vdir are ls, unexpand is expand,
# egrep and fgrep are grep, more is less, gunzip and zcat are gzip.
copy_program() {
    if [[ -f "$staging_directory/bin/$1" ]]; then
        cp "$staging_directory/bin/$1" "$staging_directory/bin/$2"
    fi
}
copy_program test "["
copy_program chown chgrp
copy_program ls dir
copy_program ls vdir
copy_program expand unexpand
copy_program grep egrep
copy_program grep fgrep
copy_program less more
copy_program pgrep pkill
copy_program gzip gunzip
copy_program gzip zcat

if [[ -n "${EXTRA_ROOT_DIRECTORY:-}" ]]; then
    cp -a "$EXTRA_ROOT_DIRECTORY"/. "$staging_directory/"
fi
rm -f "$staging_directory/etc/firstboot"
if [[ "${FIRST_BOOT:-no}" == yes ]]; then
    echo 'This system is set up at its first boot (Sys.FirstBoot).' > "$staging_directory/etc/firstboot"
fi

staged_mib=$(du -sm "$staging_directory" | cut -f1)
image_size_mib=$(( (staged_mib + staged_mib / 7 + 24 + 2 + 7) / 8 * 8 ))
if (( image_size_mib < minimum_image_size_mib )); then
    image_size_mib=$minimum_image_size_mib
fi
partition_size_mib=$((image_size_mib - 2))
rm -f "$partition_image"
mke2fs -q -t ext4 -L "$volume_label" -d "$staging_directory" -E root_owner=0:0 \
    "$partition_image" "${partition_size_mib}M"

# mke2fs -d copies the building user's ids: everything belongs to root,
# except the home of "user". /tmp is world writable (sticky), the
# password file readable by root only, and su and passwd run as root.
ownership_script="$partition_image.debugfs"
{
    (cd "$staging_directory" && find . -mindepth 1) | while read -r path; do
        echo "set_inode_field \"${path#.}\" uid 0"
        echo "set_inode_field \"${path#.}\" gid 0"
    done
    echo 'set_inode_field /home/user uid 1000'
    echo 'set_inode_field /home/user gid 1000'
    echo 'set_inode_field /home/user mode 040755'
    if [[ -n "${AUTHORIZED_KEYS:-}" ]]; then
        echo 'set_inode_field /home/user/.ssh uid 1000'
        echo 'set_inode_field /home/user/.ssh gid 1000'
        echo 'set_inode_field /home/user/.ssh mode 040700'
        echo 'set_inode_field /home/user/.ssh/authorized_keys uid 1000'
        echo 'set_inode_field /home/user/.ssh/authorized_keys gid 1000'
        echo 'set_inode_field /home/user/.ssh/authorized_keys mode 0100600'
    fi
    echo 'set_inode_field /tmp mode 041777'
    echo 'set_inode_field /etc/settings mode 040755'
    echo 'set_inode_field /etc/shadow mode 0100600'
    echo 'set_inode_field /bin/su mode 0104755'
    echo 'set_inode_field /bin/passwd mode 0104755'
    # loadertest's and ctest's set-user-ID helpers.
    if [[ -f "$staging_directory/usr/lib/loadertest/suid-true" ]]; then
        echo 'set_inode_field /usr/lib/loadertest/suid-true mode 0104755'
    fi
    if [[ -f "$staging_directory/usr/bin/ctest-suid" ]]; then
        echo 'set_inode_field /usr/bin/ctest-suid mode 0104755'
    fi
    if [[ -n "${EXTRA_DEBUGFS_SCRIPT:-}" ]]; then
        cat "$EXTRA_DEBUGFS_SCRIPT"
    fi
} > "$ownership_script"
debugfs -w -f "$ownership_script" "$partition_image" > /dev/null 2>&1
rm -f "$ownership_script"

rm -f "$output_image"
truncate -s "${image_size_mib}M" "$output_image"
printf 'label: gpt\nstart=%d, size=%dMiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=%s\n' \
    "$partition_start_sector" "$partition_size_mib" "$volume_label" | sfdisk --quiet "$output_image"
dd if="$partition_image" of="$output_image" bs=512 seek=$partition_start_sector \
    conv=notrunc status=none
rm -f "$partition_image"
echo "System disk: $output_image (${image_size_mib} MiB, ${staged_mib} MiB of files)"
