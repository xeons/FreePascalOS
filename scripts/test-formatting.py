#!/usr/bin/env python3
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

"""
mkfs in the system: boots in text mode with root on the serial console
and a blank 256 MiB virtio disk, then

  - finds the blank disk (a marker the test wrote at its start);
  - for exFAT, FAT32 and ext4 in turn: mkfs makes the file system on the
    disk, mount mounts it with the system's own driver, a file is
    written and read back (and after mounting it again), mkfs refuses
    the disk while it is mounted, umount;
  - the disk gets a GPT (partition, libpartitions) with an EFI system
    partition and a Linux one; mkfs makes FAT32 and ext4 on them
    (diskNp1, diskNp2), both are mounted, written and measured
    (mkfs --bounds);
  - mkfs makes an ext4 and a FAT32 image file on the system volume and
    reports their bounds;
  - the host then checks the partitions (e2fsck -fn on the ext4 one
    with the files the system wrote, fsck.fat on the FAT32 one, whose
    hidden sectors must be its first sector) and, taken out of the
    system disk with debugfs, the image files with e2fsck and
    fsck.fat.

    test-formatting.py <esp-directory> <system-disk-image>

Prints "FORMATTING TEST PASSED" and exits with 0 when every check passed.
"""
import os
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'formatting-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
write_options(os.path.join(work, 'esp'), 'mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
blank = os.path.join(work, 'blank.img')
marker = b'FORMATTINGTESTBLANKDISK'
with open(blank, 'wb') as handle:
    handle.write(marker)
os.truncate(blank, 256 * 1024 * 1024)

machine = SerialMachine(work, 'FORMATTING', [
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-drive', 'if=none,id=blank,format=raw,file=' + blank,
    '-device', 'virtio-blk-pci,drive=blank'])
machine.wait_for_shell()
check = machine.check
shell = machine.shell

found = shell('for d in /dev/disk0 /dev/disk1 /dev/disk2 /dev/disk3 /dev/disk4 /dev/disk5; do '
              'if [ "$(head -c 23 $d 2>/dev/null)" = "' + marker.decode() + '" ]; then echo "blank=$d"; fi; '
              'done', 'FIND')
disk = None
for line in found.splitlines():
    if line.startswith('blank=/dev/disk'):
        disk = line.split('=', 1)[1].strip()
if disk is None:
    machine.give_up('the blank disk is not there:\n' + found)

shell('mkdir -p /mnt/formatted /fmtwork; head -c 300000 /bin/mkfs > /fmtwork/sample.bin; sha256sum /fmtwork/sample.bin',
      'SAMPLE')
for kind, label in (('exfat', 'GuestExFat'), ('fat32', 'GUESTFAT'), ('ext4', 'guest-ext4')):
    made = shell('mkfs -t %s -L %s %s' % (kind, label, disk), 'MKFS_' + kind)
    check('mkfs -t %s on the disk' % kind, 'DONE 0' in made and 'clusters:' in made, made)
    mounted = shell('mount %s /mnt/formatted && cp /fmtwork/sample.bin /mnt/formatted/sample.bin && '
                    'mkdir /mnt/formatted/folder && echo written > /mnt/formatted/folder/note.txt && '
                    'sha256sum /fmtwork/sample.bin /mnt/formatted/sample.bin && sync' % disk, 'MOUNT_' + kind)
    sums = [line.split()[0] for line in mounted.splitlines() if 'sample.bin' in line and len(line.split()[0]) == 64]
    check('the %s volume mounts and takes a file' % kind,
          'DONE 0' in mounted and len(sums) == 2 and sums[0] == sums[1], mounted)
    listed = shell('mount | grep /mnt/formatted', 'LISTED_' + kind)
    check('mount lists it as %s' % kind, kind[:3] in listed.split('LISTED_')[0].lower() or
          kind in listed.lower(), listed)
    refused = shell('mkfs -q -t %s %s' % (kind, disk), 'REFUSED_' + kind)
    check('mkfs refuses the disk while %s is mounted' % kind, 'DONE 0' not in refused and
          'mounted volume' in refused, refused)
    shell('umount /mnt/formatted', 'UMOUNT_' + kind)
    again = shell('mount %s /mnt/formatted && sha256sum /fmtwork/sample.bin /mnt/formatted/sample.bin && '
                  'cat /mnt/formatted/folder/note.txt' % disk, 'AGAIN_' + kind)
    sums = [line.split()[0] for line in again.splitlines() if 'sample.bin' in line and len(line.split()[0]) == 64]
    check('the %s volume keeps its files after mounting it again' % kind,
          len(sums) == 2 and sums[0] == sums[1] and 'written' in again, again)
    if kind != 'ext4':
        shell('umount /mnt/formatted', 'UMOUNT2_' + kind)
shell('umount /mnt/formatted; sync', 'UMOUNT_LAST')

name = disk[len('/dev/'):]
table = shell('partition create-table %s gpt && partition add %s -t efi -s 100m && partition add %s -t linux && '
              'ls /dev/%sp1 /dev/%sp2' % (name, name, name, name, name), 'TABLE')
check('the disk gets a GPT with two partitions', 'DONE 0' in table, table)
for number, kind in ((1, 'fat32'), (2, 'ext4')):
    partition = '%sp%d' % (name, number)
    made = shell('mkfs -t %s -L PART%d %s && mount /dev/%s /mnt/formatted && '
                 'cp /fmtwork/sample.bin /mnt/formatted/sample.bin && echo part > /mnt/formatted/part.txt && '
                 'sha256sum /fmtwork/sample.bin /mnt/formatted/sample.bin && umount /mnt/formatted && '
                 'mkfs --bounds %s' % (kind, number, partition, partition, partition), 'PART%d' % number)
    sums = [line.split()[0] for line in made.splitlines() if 'sample.bin' in line and len(line.split()[0]) == 64]
    check('mkfs -t %s on partition %s, mounted and written' % (kind, partition),
          'DONE 0' in made and len(sums) == 2 and sums[0] == sums[1] and 'shrinks to' in made, made)

images = shell('mkfs -t ext4 -L imagefile -s 64m /fmtwork/ext4.img && mkfs -t fat32 -s 48m /fmtwork/fat32.img && '
               'mkfs --bounds /fmtwork/ext4.img && sync', 'IMAGES', seconds=120)
check('mkfs makes image files and measures them', 'DONE 0' in images and 'shrinks to' in images, images)
machine.power_off()

e2fsck = shutil.which('e2fsck') or '/usr/sbin/e2fsck'
debugfs = shutil.which('debugfs') or '/usr/sbin/debugfs'
fsck_fat = shutil.which('fsck.fat') or '/usr/sbin/fsck.fat'


def partition_start(image, number):
    """The first sector of GPT partition number (entries at LBA 2)."""
    with open(image, 'rb') as handle:
        handle.seek(1024 + (number - 1) * 128 + 32)
        first = int.from_bytes(handle.read(8), 'little')
        last = int.from_bytes(handle.read(8), 'little')
    return first, last


first, last = partition_start(blank, 2)
result = subprocess.run([e2fsck, '-fn', '%s?offset=%d' % (blank, first * 512)], capture_output=True, text=True)
check('e2fsck finds the ext4 partition the system made and wrote clean', result.returncode == 0,
      result.stdout + result.stderr)
listing = subprocess.run([debugfs, '-R', 'ls -l /', '%s?offset=%d' % (blank, first * 512)],
                         capture_output=True, text=True)
check('the file the system wrote is there for debugfs', 'part.txt' in listing.stdout, listing.stdout)
first, last = partition_start(blank, 1)
fat_copy = os.path.join(work, 'partition1.img')
with open(blank, 'rb') as source, open(fat_copy, 'wb') as target:
    source.seek(first * 512)
    target.write(source.read((last - first + 1) * 512))
result = subprocess.run([fsck_fat, '-n', fat_copy], capture_output=True, text=True)
check('fsck.fat finds the FAT32 partition clean', result.returncode == 0, result.stdout + result.stderr)
with open(fat_copy, 'rb') as handle:
    boot = handle.read(512)
check('its hidden sectors are the partition\'s first sector', int.from_bytes(boot[28:32], 'little') == first)
os.remove(fat_copy)
with open(os.path.join(work, 'system.img'), 'rb') as handle:
    # The system volume is the first GPT partition.
    handle.seek(1024 + 32)
    system_volume = '%s?offset=%d' % (os.path.join(work, 'system.img'),
                                      int.from_bytes(handle.read(8), 'little') * 512)
for name, checker in (('ext4.img', [e2fsck, '-fn']), ('fat32.img', [fsck_fat, '-n'])):
    copy = os.path.join(work, name)
    subprocess.run([debugfs, '-R', 'dump /fmtwork/%s %s' % (name, copy), system_volume], capture_output=True)
    if not os.path.exists(copy):
        check('the image file %s is on the system disk' % name, False)
        continue
    result = subprocess.run(checker + [copy], capture_output=True, text=True)
    check('the %s image the system made checks clean' % name, result.returncode == 0,
          result.stdout + result.stderr)
    os.remove(copy)

machine.finish()
for name in ('system.img', 'blank.img'):
    os.remove(os.path.join(work, name))
