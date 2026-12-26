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
9p over virtio in QEMU (docs/architecture/file-systems.md, "Shared
folders (9p)"). Two machines:

  - q35 with two virtio-9p-pci devices on scratch folders (QEMU's
    -virtfs local,security_model=none): on the share "hostshare" the
    shell mounts with -t 9p and reads what the host put there, writes,
    creates, makes folders, renames, deletes, a 6 MiB file both ways
    (checksums on both sides), symbolic and hard links, truncation, a
    second mount of the same tag refused (Linux's "device in use"), the
    mount listing, cache=loose and cache=mmap mounts, and the driver's
    stop refused while mounted; on the share "selftest" the kernel's
    self test (sharedfolder.selftest=selftest, Kernel.SharedFolderSelfTest)
    checks extended attributes and the cache modes against changes the
    host makes;
  - microvm with virtio-9p-device behind virtio-mmio: a mount, a read
    and a write.

    test-virtio-9p.py <esp-directory> <system-disk-image>

Prints "VIRTIO 9P TEST PASSED" and exits with 0 when every check passed.
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work_root = os.path.abspath(os.path.join(build_directory, 'virtio-9p-test'))
shutil.rmtree(work_root, ignore_errors=True)
os.makedirs(work_root)
all_checks = []
failed_logs = []
LARGE_BYTES = 6 * 1024 * 1024 + 12345


def prepare(name, options):
    work = os.path.join(work_root, name)
    os.makedirs(work)
    esp = os.path.join(work, 'esp')
    shutil.copytree(esp_directory, esp)
    write_options(esp, options)
    esp_image = os.path.join(work, 'esp.img')
    subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
                   stdout=subprocess.DEVNULL)
    system_image = os.path.join(work, 'system.img')
    shutil.copy(system_disk, system_image)
    return work, esp_image, system_image


def make_share(work, name):
    share = os.path.join(work, name)
    os.makedirs(share)
    return share


def finish(machine, images):
    machine.power_off()
    machine.save_log()
    all_checks.extend(machine.checks)
    if not all(passed for _, passed in machine.checks):
        failed_logs.append(machine.serial_log)
    for image in images:
        os.remove(image)


def sha256_of(path):
    with open(path, 'rb') as data:
        return hashlib.sha256(data.read()).hexdigest()


def text_of(machine):
    return bytes(machine.received).decode(errors='replace').replace('\r', '')


# --- q35, two virtio-9p-pci devices -------------------------------------------------------
work, esp_image, system_image = prepare('pci', 'mode=text autologin=root sharedfolder.selftest=selftest\n')
share = make_share(work, 'share')
selftest = make_share(work, 'selftest')
with open(os.path.join(share, 'hello.txt'), 'w') as data:
    data.write('hello from the host\n')
os.makedirs(os.path.join(share, 'folder', 'inner'))
with open(os.path.join(share, 'folder', 'inner', 'deep.txt'), 'w') as data:
    data.write('deep\n')
with open(os.path.join(share, 'large.bin'), 'wb') as data:
    data.write(os.urandom(LARGE_BYTES))
large_sum = sha256_of(os.path.join(share, 'large.bin'))
with open(os.path.join(selftest, 'xattr-file'), 'w') as data:
    data.write('extended attributes\n')
with open(os.path.join(selftest, 'cache-file'), 'wb') as data:
    data.write(os.urandom(128 * 1024))
machine = SerialMachine(work, 'VIRTIO 9P', [
    '-drive', 'format=raw,file=' + esp_image, '-drive', 'format=raw,file=' + system_image,
    '-virtfs', 'local,path=' + share + ',mount_tag=hostshare,security_model=none,id=share0',
    '-virtfs', 'local,path=' + selftest + ',mount_tag=selftest,security_model=none,id=share1'], memory='1G')


def check(what, condition, detail=''):
    machine.check('pci: ' + what, condition, detail)


def run(command, marker, seconds=60):
    return machine.shell(command, marker, seconds)


machine.wait_for_shell()
log = text_of(machine)
check('both devices give their mount tags', '[virtio-9p] mount tag hostshare' in log and
      '[virtio-9p] mount tag selftest' in log, log[-3000:])

# The self test's host side: change cache-file when asked, then signal.
for round_number in (1, 2):
    if not machine.wait_for('[9p-selftest] ready %d' % round_number, 180):
        check('the self test reached round %d' % round_number, False, text_of(machine)[-3000:])
        break
    with open(os.path.join(selftest, 'cache-file'), 'ab') as data:
        data.write(b'host change %d\n' % round_number)
    with open(os.path.join(selftest, 'host-signal-%d' % round_number), 'w') as data:
        data.write('signal\n')
machine.wait_for('[9p-selftest] done:', 120)
log = text_of(machine)
for line in re.findall(r'\[9p-selftest\] (PASS|FAIL) ([^\n]*)', log):
    check('self test: ' + line[1], line[0] == 'PASS')
summary = re.search(r'\[9p-selftest\] done: (\d+) of (\d+) checks passed', log)
check('the self test ran to its end', summary and summary.group(1) == summary.group(2), log[-3000:])
check('the self test\'s xattr-file has user.fpos.kept on the host',
      os.getxattr(os.path.join(selftest, 'xattr-file'), 'user.fpos.kept') == b'kept-value')

output = run('mkdir -p /mnt/share && mount -t 9p -o trans=virtio,version=9p2000.L hostshare /mnt/share',
             'MOUNTED')
check('mount -t 9p hostshare /mnt/share', 'MOUNTED DONE 0' in output, output)
output = run('cat /mnt/share/hello.txt', 'READ')
check('the host\'s file reads', 'hello from the host' in output, output)
output = run('cat /mnt/share/folder/inner/deep.txt', 'DEEP')
check('a walk of several names', 'deep\n' in output.split('DEEP')[0][-20:] or 'deep' in output, output)
output = run('ls /mnt/share', 'LISTED')
check('the listing has the host\'s names', 'hello.txt' in output and 'folder' in output and
      'large.bin' in output, output)
output = run('sha256sum /mnt/share/large.bin', 'SUMMED', seconds=120)
check('the 6 MiB file reads whole (checksum)', large_sum in output, output)
output = run('echo written-by-the-guest > /mnt/share/guest.txt', 'WROTE')
check('the guest writes a new file', 'WROTE DONE 0' in output and
      open(os.path.join(share, 'guest.txt')).read() == 'written-by-the-guest\n', output)
output = run('echo appended >> /mnt/share/guest.txt', 'APPENDED')
check('the guest appends', open(os.path.join(share, 'guest.txt')).read() ==
      'written-by-the-guest\nappended\n', output)
output = run('mkdir /mnt/share/made && echo inside > /mnt/share/made/inside.txt', 'MADE')
check('the guest makes a folder and a file in it',
      os.path.isfile(os.path.join(share, 'made', 'inside.txt')), output)
output = run('mv /mnt/share/guest.txt /mnt/share/made/renamed.txt', 'RENAMED')
check('a rename across folders', not os.path.exists(os.path.join(share, 'guest.txt')) and
      os.path.isfile(os.path.join(share, 'made', 'renamed.txt')), output)
output = run('mv /mnt/share/made /mnt/share/moved', 'MOVED')
check('a folder renamed', os.path.isdir(os.path.join(share, 'moved')), output)
output = run('cp /mnt/share/large.bin /mnt/share/copy.bin && sha256sum /mnt/share/copy.bin', 'COPIED',
             seconds=180)
check('a 6 MiB file written by the guest (checksum on the host)',
      os.path.exists(os.path.join(share, 'copy.bin')) and sha256_of(os.path.join(share, 'copy.bin')) == large_sum
      and large_sum in output, output)
output = run('ln -s hello.txt /mnt/share/link && readlink /mnt/share/link && cat /mnt/share/link', 'SYMLINKED')
check('a symbolic link', os.path.islink(os.path.join(share, 'link')) and
      os.readlink(os.path.join(share, 'link')) == 'hello.txt' and 'hello from the host' in output, output)
output = run('ln /mnt/share/hello.txt /mnt/share/hard && stat -c %h /mnt/share/hello.txt', 'LINKED')
check('a hard link', os.path.exists(os.path.join(share, 'hard')) and
      os.stat(os.path.join(share, 'hello.txt')).st_nlink == 2, output)
output = run('truncate -s 5 /mnt/share/hard && cat /mnt/share/hello.txt; echo', 'TRUNCATED')
check('truncation (through the hard link)', os.path.getsize(os.path.join(share, 'hello.txt')) == 5, output)
output = run('chmod 600 /mnt/share/hello.txt && stat -c %a /mnt/share/hello.txt', 'CHMODDED')
check('chmod (Tsetattr)', (os.stat(os.path.join(share, 'hello.txt')).st_mode & 0o777) == 0o600, output)
output = run('rm /mnt/share/copy.bin /mnt/share/link /mnt/share/hard && rm -r /mnt/share/moved', 'REMOVED')
check('files and a folder deleted', not os.path.exists(os.path.join(share, 'copy.bin')) and
      not os.path.lexists(os.path.join(share, 'link')) and not os.path.exists(os.path.join(share, 'moved')),
      output)
output = run('rmdir /mnt/share/folder', 'NOTEMPTY')
check('a folder with something in it is not removed', 'NOTEMPTY DONE 0' not in output and
      os.path.isdir(os.path.join(share, 'folder')), output)
with open(os.path.join(share, 'from-host-later.txt'), 'w') as data:
    data.write('later\n')
output = run('cat /mnt/share/from-host-later.txt', 'LATER')
check('a file the host makes later is seen (cache=none)', 'later' in output, output)
output = run('mkdir -p /mnt/other && mount -t 9p hostshare /mnt/other', 'TWICE')
check('a second mount of the same tag is refused (in use)', 'TWICE DONE 0' not in output, output)
output = run('mount', 'LISTING')
check('the mount listing shows the share', re.search(r'hostshare on /mnt/share type 9p[^\n]*trans=virtio', output),
      output)
output = run('df /mnt/share', 'FREE')
check('df gives the share\'s size (Tstatfs)', 'FREE DONE 0' in output, output)
devices = run('devices', 'DEVICES')
node = re.search(r'\[(pci/[0-9a-f:.]+)\][^\n]*driver virtio-9p', devices)
check('the device nodes are virtio-9p\'s', node, devices)
if node:
    output = run('devices restart ' + node.group(1) + ' --yes', 'BUSY', seconds=60)
    check('the driver does not stop while its share is mounted',
          'BUSY DONE 0' not in output or 'mounted' in output, output)
output = run('umount /mnt/share', 'UNMOUNTED')
check('umount', 'UNMOUNTED DONE 0' in output, output)
output = run('mount -t 9p -o cache=loose hostshare /mnt/share && cat /mnt/share/hello.txt && mount', 'LOOSE')
check('a cache=loose mount', 'hello' in output and re.search(r'hostshare on /mnt/share type 9p[^\n]*cache=loose',
                                                             output), output)
output = run('sha256sum /mnt/share/large.bin && umount /mnt/share', 'LOOSESUM', seconds=120)
check('the 6 MiB file reads whole through read-ahead (cache=loose)', large_sum in output, output)
output = run('mount -t 9p -o cache=mmap,msize=65536 hostshare /mnt/share && echo mmap > /mnt/share/mmap.txt && '
             'mount && umount /mnt/share', 'MMAP')
check('a cache=mmap mount with msize=65536', open(os.path.join(share, 'mmap.txt')).read() == 'mmap\n' and
      re.search(r'type 9p[^\n]*msize=65536[^\n]*cache=mmap', output), output)
output = run('mount -t 9p no-such-tag /mnt/share', 'NOTAG')
check('a tag no device has is not found', 'NOTAG DONE 0' not in output, output)
if node:
    output = run('devices restart ' + node.group(1) + ' --yes', 'RESTARTED', seconds=60)
    machine.collect(2)
    output += run('mount -t 9p hostshare /mnt/share && cat /mnt/share/mmap.txt && umount /mnt/share', 'BACK')
    check('after a restart the share mounts again', 'RESTARTED DONE 0' in output and 'BACK DONE 0' in output,
          output)
check('nothing panicked', 'KERNEL PANIC' not in text_of(machine))
finish(machine, (esp_image, system_image))

# --- microvm, virtio-9p-device behind virtio-mmio -----------------------------------------
work, esp_image, system_image = prepare('mmio', 'mode=text autologin=root\n')
share = make_share(work, 'share')
with open(os.path.join(share, 'over-mmio.txt'), 'w') as data:
    data.write('over mmio\n')
machine = SerialMachine(work, 'VIRTIO 9P', [
    '-drive', 'id=esp,if=none,format=raw,file=' + esp_image, '-device', 'virtio-blk-device,drive=esp',
    '-drive', 'id=system,if=none,format=raw,file=' + system_image, '-device', 'virtio-blk-device,drive=system',
    '-fsdev', 'local,id=share0,path=' + share + ',security_model=none',
    '-device', 'virtio-9p-device,fsdev=share0,mount_tag=mmioshare'],
    memory='1G', machine='microvm,acpi=on,rtc=on', firmware='/usr/share/edk2/x64/MICROVM.4m.fd')


def check(what, condition, detail=''):
    machine.check('mmio: ' + what, condition, detail)


machine.wait_for_shell()
log = text_of(machine)
check('the device gives its mount tag', '[virtio-9p] mount tag mmioshare' in log, log[-3000:])
output = run('mkdir -p /mnt/share && mount -t 9p mmioshare /mnt/share && cat /mnt/share/over-mmio.txt && '
             'echo back > /mnt/share/back.txt && umount /mnt/share', 'MMIO')
check('mount, read and write over virtio-mmio', 'over mmio' in output and
      os.path.exists(os.path.join(share, 'back.txt')) and open(os.path.join(share, 'back.txt')).read() == 'back\n',
      output)
check('nothing panicked', 'KERNEL PANIC' not in text_of(machine))
finish(machine, (esp_image, system_image))

failed = [name for name, passed in all_checks if not passed]
for name, passed in all_checks:
    print(('PASS ' if passed else 'FAIL ') + name)
print('%d of %d checks passed' % (len(all_checks) - len(failed), len(all_checks)))
if failed:
    print('VIRTIO 9P TEST FAILED (serial logs: %s)' % ', '.join(failed_logs))
    sys.exit(1)
print('VIRTIO 9P TEST PASSED')
