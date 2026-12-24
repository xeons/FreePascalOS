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
# Builds the installer image (make installer-image): a disk image to
# write to a USB stick, which boots a live system that installs
# FreePascalOS (docs/architecture/installer-image.md).
#
#   make-installer-image.sh <esp-directory> <user-build-directory> <ports-directory> <output-image>
#
# Layout (GPT, as make-usb-image.sh makes it):
#   1  EFI system partition, FAT32, label FPOSBOOT: the loader, the
#      kernel, options.txt ("live autologin=live") and the boot menu
#      (try or install; safe graphics; text mode, which offers setup;
#      no hardware report: the live system writes nothing to the stick,
#      the USB image's menu has it)
#   2  the live system's volume: ext4 labelled FPOSLIVE, the system disk's
#      files and
#        - a user "live" (no password, in wheel), logged in by autologin
#        - ~live/Desktop/Install FreePascalOS: a shortcut to
#          /bin/liveinstaller (set-user-ID root; starts
#          /app/installer/installer), which the desktop also starts by
#          itself (Desktop/StartupPrograms in /etc/settings)
#        - the text console's service: liveinstaller --console (setup
#          once a boot, then the live user's shell)
#        - /var/cache/installer/packages: the packages of
#          ports/image.list the system disk carries, with a repository
#          index (scripts/ports.py repo), for the installer to install
#          offline
#        - /var/cache/installer/esp: the EFI system partition's files
#          for the installed system (loader, kernel)
#        - /var/cache/installer/system: the files the live system
#          replaces (the account files, the console's service) as an
#          installed system has them, for the installer to put back
#        - /etc/live-image: the image's version (the installer checks it)
#      sized to its files: the live system writes to memory (kernel
#      option live, Io.LiveMedium), never to the stick.
#
# ISO: a hybrid ISO (the same image bootable from a CD/DVD and a USB
# stick) needs xorriso (or mkisofs and isohybrid) on the build machine;
# without them only the USB image is made. The live system itself runs
# from a read-only medium already (the overlay takes every write).
#
# Needs what make-system-disk.sh and make-usb-image.sh need; no root.

set -euo pipefail

esp_directory="$1"
user_build_directory="$2"
ports_directory="$3"
output_image="$4"

script_directory=$(dirname "$0")
source_directory=$(cd "$script_directory/.." && pwd)
# Its own work folder (installer, installer-minecraft, ...), so a
# flavour's image and the default one are made apart.
work_directory="$(dirname "$output_image")/$(basename "$output_image" .img)"
# The ports the live system carries (a flavour's own, ports/ports.mk).
ports_image_root="${PORTS_IMAGE_ROOT:-$ports_directory/image-root}"
export PORTS_IMAGE_ROOT="$ports_image_root"
live_root="$work_directory/live-root"
boot_files="$work_directory/boot"
live_volume_image="$work_directory/live-volume.img"
debugfs_script="$work_directory/owners.debugfs"
live_user_id=1001
version=$(sed -n "s/^  SystemVersionText = '\(.*\)';/\1/p" "$source_directory/shared/SystemVersion.pas")

rm -rf "$work_directory"
mkdir -p "$live_root"/{etc/services,etc/settings,home/live/Desktop,var/cache/installer/packages} "$boot_files"

# The live user: no password, in wheel (su to root with root's password
# still asks for it); autologin=live logs it in.
etc="$source_directory/userland/data/etc"
cp "$etc/passwd" "$etc/group" "$etc/shadow" "$live_root/etc/"
echo "live:x:$live_user_id:$live_user_id:Live user:/home/live:/bin/sh" >> "$live_root/etc/passwd"
echo "live::" >> "$live_root/etc/shadow"
sed -i "s/^wheel:x:10:root$/wheel:x:10:root,live/" "$live_root/etc/group"
echo "live:x:$live_user_id:" >> "$live_root/etc/group"

# The installer starts with the desktop, and from the desktop's shortcut.
cat > "$live_root/etc/settings/Desktop.settings" <<'EOF'
# The installer image's live system: the desktop starts the installer.
StartupPrograms = ["/bin/liveinstaller"]
EOF
ln -s /bin/liveinstaller "$live_root/home/live/Desktop/Install FreePascalOS"

# The text console (mode=text): setup once a boot, then a shell.
cat > "$live_root/etc/services/console.service" <<'EOF'
# The installer image's console: liveinstaller offers setup (the text
# installer) once a boot, then logs the live user in (login -a).
description   = The installer on the console
program       = /bin/liveinstaller
arguments     = --console
console       = yes
modes         = text
restart       = always
restart-limit = 0
restart-delay = 0.5
EOF

echo "$version" > "$live_root/etc/live-image"

# The files replaced above as an installed system has them: the
# installer puts them back on the system it installs
# (Installation.LiveLeftovers).
originals="$live_root/var/cache/installer/system"
mkdir -p "$originals/etc/services"
cp "$etc/passwd" "$etc/group" "$etc/shadow" "$originals/etc/"
cp "$etc/services/console.service" "$originals/etc/services/"

# The package cache: the packages the system disk carries installed.
cache="$live_root/var/cache/installer/packages"
if [[ -d "$ports_image_root/var/db/pkg" ]]; then
    for installed in "$ports_image_root"/var/db/pkg/*/; do
        name=$(basename "$installed")
        found=no
        for package in "$ports_directory"/packages/"$name"-[0-9]*.pkg.tar.zst; do
            [[ -f "$package" ]] || continue
            cp "$package" "$cache/"
            found=yes
        done
        [[ $found == yes ]] || echo "make-installer-image: no package file for $name in $ports_directory/packages"
    done
fi
if compgen -G "$cache/*.pkg.tar.zst" > /dev/null; then
    python3 -I "$source_directory/scripts/ports.py" repo --name installer "$cache" > /dev/null
fi

# The installed system's boot files.
mkdir -p "$live_root/var/cache/installer/esp"
cp -r "$esp_directory"/. "$live_root/var/cache/installer/esp/"

# Owners and modes of what is the live system's own.
{
    echo "set_inode_field /home/live uid $live_user_id"
    echo "set_inode_field /home/live gid $live_user_id"
    echo "set_inode_field /home/live mode 040755"
    echo "set_inode_field /home/live/Desktop uid $live_user_id"
    echo "set_inode_field /home/live/Desktop gid $live_user_id"
    echo "set_inode_field \"/home/live/Desktop/Install FreePascalOS\" uid $live_user_id"
    echo "set_inode_field \"/home/live/Desktop/Install FreePascalOS\" gid $live_user_id"
    echo "set_inode_field /bin/liveinstaller mode 0104755"
    echo "set_inode_field /etc/shadow mode 0100600"
    echo "set_inode_field /var/cache/installer/system/etc/shadow mode 0100600"
} > "$debugfs_script"

SYSTEM_VOLUME_LABEL=FPOSLIVE STAGING_NAME="live-staging$(basename "$output_image" .img | sed 's/^installer//')" EXTRA_ROOT_DIRECTORY="$live_root" \
    EXTRA_DEBUGFS_SCRIPT="$debugfs_script" \
    "$source_directory/scripts/make-system-disk.sh" "$user_build_directory" "$live_volume_image"
rm -rf "${user_build_directory:?}/live-staging$(basename "$output_image" .img | sed 's/^installer//')"

# The boot options and menu.
cat > "$boot_files/options.txt" <<'EOF'
live autologin=live
EOF
cat > "$boot_files/menu.txt" <<'EOF'
# The FreePascalOS installer's boot menu (\FreePascalOS\menu.txt): one
# choice a line, "TITLE | OPTIONS", added to options.txt's (live
# autologin=live). See boot/usb/menu.txt for the options.

timeout = 5

Try or install FreePascalOS | panicreset=0
Safe graphics: firmware framebuffer only | gpu=safe panicreset=0
Text mode: the text installer (setup) | mode=text gpu=safe panicreset=0
Write a hardware report onto this stick, then power off | mode=report gpu=safe
AMD graphics: the firmware's display as KMS (Phoenix eDP too) | gpu.only=amdgpu amdgpu.stage=7 panicreset=0
AMD graphics: probe only, nothing changed (for the log) | gpu.only=amdgpu amdgpu.stage=1 amdgpu.dumpdiscovery panicreset=0
Kernel debug shell before the system starts | kshell gpu=safe panicreset=0
EOF

# The whole image: sized to its files (the live system writes nothing).
system_sectors=$(sfdisk --dump "$live_volume_image" |
    sed -n 's/.*start= *[0-9]*, size= *\([0-9]*\).*/\1/p' | head -n 1)
content_mib=$(( system_sectors * 512 / 1048576 ))
esp_mib=${USB_ESP_MIB:-256}
USB_IMAGE_MIB=$(( 1 + esp_mib + content_mib + 16 + 1 )) USB_ESP_MIB=$esp_mib USB_SYSTEM_PARTITION_NAME=FPOSLIVE \
    "$source_directory/scripts/make-usb-image.sh" "$esp_directory" "$live_volume_image" "$boot_files" "$output_image"
rm -f "$live_volume_image"

for tool in xorriso mkisofs genisoimage; do
    if command -v "$tool" > /dev/null; then
        echo "make-installer-image: $tool is here, but the hybrid ISO is not made yet (docs/architecture/installer-image.md)"
        break
    fi
done
echo "Installer image: $output_image (version $version)"
