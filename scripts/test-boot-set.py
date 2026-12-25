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
Boot set test (docs/architecture/boot-set.md): boots q35 with the
storage, USB and PS/2 drivers as boot modules, which the UEFI loader
reads from the ESP's \\FreePascalOS\\boot and the kernel links before
any disk is there.

- The system volume on each storage type, its driver a boot module: an
  AHCI disk, a virtio block device, an NVMe namespace, a USB stick and
  an SD card. Each boot: the loader read the whole boot set, the kernel
  linked it from the loader's copies (signatures verified), found the
  system volume on that disk and started the shell; the USB keyboard
  and PS/2 are there too.
- One boot module missing from the ESP (ahci, the system disk on AHCI):
  the loader and the kernel name it, and with no system volume the
  storage summary says again which boot module is missing.
- A boot module missing that the system disk does not need (usb-hid):
  named, then loaded from /lib/modules by the boot pass for the USB
  keyboard (the fallback).
- driver.builtin-only on such an image: no boot module links, no system
  volume comes, and the storage summary says the option kept ahci out.
- The library module missing (usb-core): its dependents (usb-storage,
  usb-hid) are refused for it, and the boot pass loads it from
  /lib/modules, then them, for the keyboard and a USB stick.
- A bad signature on a boot module (usb-storage): the kernel refuses it
  naming the signature, the boot pass loads the system volume's copy
  for a USB stick.
- A file that is no module (sdhci): the loader says so and skips it.
- No boot-set file: the loader and the kernel say the boot set is
  missing, naming the modules this kernel's build expected.

    test-boot-set.py [--storage-only] <esp-directory> <system-disk-image>

Exits with 0 when every check passed. --storage-only boots only the
five storage types (an image with some boot modules built in: BUILTIN=).
"""
import os
import re
import shutil
import struct
import subprocess
import sys
import time

storage_only = len(sys.argv) > 1 and sys.argv[1] == '--storage-only'
if storage_only:
    sys.argv.pop(1)
esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'boot-set-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
checks = []
logs = []

with open(os.path.join(esp_directory, 'FreePascalOS', 'boot', 'boot-set')) as stream:
    boot_set = [line.split()[1] for line in stream if line.startswith('module ')]

# An SD card's size must be a power of two: the system disk's copy for
# it is padded (its GPT's backup header then is not at the end, which
# the partition reader accepts as the primary one is good).
sd_image = os.path.join(work, 'system-sd.img')
shutil.copy(system_disk, sd_image)
size = 1
while size < os.path.getsize(sd_image):
    size *= 2
os.truncate(sd_image, size)
# A blank USB stick for the boot pass to find a driver for.
blank_stick = os.path.join(work, 'blank-stick.img')
with open(blank_stick, 'wb') as stream:
    stream.truncate(16 * 1024 * 1024)


def system_disk_arguments(kind, image):
    drive = 'if=none,id=system,format=raw,snapshot=on,file=' + image
    if kind == 'ahci':
        return ['-drive', 'format=raw,snapshot=on,file=' + image]
    if kind == 'virtio-blk':
        return ['-drive', drive, '-device', 'virtio-blk-pci,drive=system']
    if kind == 'nvme':
        return ['-drive', drive, '-device', 'nvme,serial=fpossystem,drive=system']
    if kind == 'usb-storage':
        return ['-drive', drive, '-device', 'usb-storage,bus=xhci.0,drive=system']
    if kind == 'sd':
        return ['-device', 'sdhci-pci,sd-spec-version=3', '-drive', drive, '-device', 'sd-card,drive=system']
    raise ValueError(kind)


def elf_section(data, wanted):
    section_offset, = struct.unpack_from('<Q', data, 40)
    entry_size, count, names = struct.unpack_from('<HHH', data, 58)
    sections = [struct.unpack_from('<IIQQQQIIQQ', data, section_offset + index * entry_size)
                for index in range(count)]
    name_table = sections[names][4]
    for fields in sections:
        start = name_table + fields[0]
        if data[start:data.index(b'\0', start)].decode() == wanted:
            return fields[4], fields[5]
    raise KeyError(wanted)


class Machine:
    def __init__(self, name, options, disk, devices=(), change_esp=None):
        self.name = name
        self.directory = os.path.join(work, name)
        os.makedirs(self.directory)
        esp = os.path.join(self.directory, 'esp')
        shutil.copytree(esp_directory, esp)
        if change_esp:
            change_esp(os.path.join(esp, 'FreePascalOS', 'boot'))
        with open(os.path.join(esp, 'FreePascalOS', 'options.txt'), 'w') as file:
            file.write(('mode=text autologin=root ' + options + ' ' +
                        os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        os.mkfifo(os.path.join(self.directory, 'serial.out'))
        os.mkfifo(os.path.join(self.directory, 'serial.in'))
        accelerator = ['-accel', 'kvm'] if os.access('/dev/kvm', os.W_OK) else []
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + esp,
            '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
            '-device', 'usb-kbd,bus=xhci.0'] + disk + list(devices) + [
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.received = bytearray()

    def wait_for(self, pattern, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 65536)
                if chunk:
                    self.received.extend(chunk)
                    if re.search(pattern, self.log(), re.M):
                        return True
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)
        return re.search(pattern, self.log(), re.M) is not None

    def log(self):
        return self.received.decode('utf-8', 'replace')

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        path = os.path.join(self.directory, 'serial.log')
        with open(path, 'wb') as output:
            output.write(self.received)
        logs.append(path)


def check(name, passed):
    checks.append((name, bool(passed)))


def has(text, pattern):
    return re.search(pattern, text, re.M) is not None


SHELL = r'fpos:/\$ '
NO_SYSTEM_VOLUME = r'\[init\] No system volume'
# The storage summary after the wait, ending with what the boot set lacks.
STORAGE_SEEN = r'\[init\] Storage seen'

# --- the system volume on each storage type ----------------------------------

# What the disk's [block] line names: each driver's description.
volume_devices = {'ahci': r'\) QEMU HARDDISK$', 'virtio-blk': r'\) virtio block device$', 'nvme': r'\) QEMU NVMe',
                  'usb-storage': r'\) QEMU QEMU HARDDISK$', 'sd': r'\) SD card '}
for kind, image in (('ahci', system_disk), ('virtio-blk', system_disk), ('nvme', system_disk),
                    ('usb-storage', system_disk), ('sd', sd_image)):
    machine = Machine(kind, '', system_disk_arguments(kind, image))
    shell = machine.wait_for(SHELL, 180)
    log = machine.log()
    machine.stop()
    count = len(boot_set)
    check(kind + ': the loader read the boot set',
          has(log, r'Boot set: %d of %d modules read' % (count, count)))
    check(kind + ': the kernel linked it from the loader\'s copies, signatures verified',
          has(log, r'\[bootset\] linked %d of the %d modules the loader passed' % (count, count)) and
          all(has(log, r'\[modules\] linked %s at .*signature verified.*from the boot set' % re.escape(name))
              for name in boot_set))
    found = re.search(r'\[init\] System volume: /(disk\d+)', log)
    disk_line = re.search(r'^\[block\] %s: .*$' % found.group(1), log, re.M) if found else None
    check(kind + ': the system volume is on that disk (' + (disk_line.group(0).strip() if disk_line else 'none') + ')',
          disk_line is not None and re.search(volume_devices[kind], disk_line.group(0).strip()) is not None)
    check(kind + ': the shell started', shell)
    check(kind + ': no boot module loaded again from the system volume',
          not any(has(log, r'\[modules\] linked %s at (?!.*from the boot set)' % re.escape(name))
                  for name in boot_set))
    if kind == 'ahci':
        check('ahci: the USB keyboard has its driver (usb-hid, from the boot set)',
              has(log, r'\[devices\] \S+ \S+ .*: started, keyboard') or has(log, r'usb-hid.*from the boot set'))
        check('ahci: PS/2 started from the boot set (i8042)',
              has(log, r'\[modules\] linked i8042 at .*from the boot set'))


def finish():
    failed = False
    for name, passed in checks:
        print('[boot-set] ' + ('pass: ' if passed else 'FAIL: ') + name)
        failed = failed or not passed
    if failed:
        print('[boot-set] serial logs: ' + ' '.join(logs))
        print('BOOT SET TEST FAILED')
        sys.exit(1)
    shutil.rmtree(work, ignore_errors=True)
    print('BOOT SET TEST PASSED: %d checks' % len(checks))
    sys.exit(0)


if storage_only:
    finish()

# --- a boot module missing: the system disk's driver ---------------------------


def remove(name):
    def change(folder):
        os.remove(os.path.join(folder, name + '.fmod'))
    return change


machine = Machine('missing-ahci', 'rootwait=2', system_disk_arguments('ahci', system_disk),
                  change_esp=remove('ahci'))
machine.wait_for(STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: [^\n]+\n', 180)
log = machine.log()
machine.stop()
check('missing ahci: the loader names it',
      has(log, r'Boot set: ahci: not on the boot volume, skipped'))
check('missing ahci: the kernel names it with its file',
      has(log, r'\[bootset\] ahci: not on the boot volume \(\\FreePascalOS\\boot\\ahci\.fmod\)'))
check('missing ahci: no system volume, said',
      has(log, NO_SYSTEM_VOLUME) or has(log, r'\[init\] Still waiting'))
check('missing ahci: the storage summary names the missing boot module again',
      has(log, STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: not on the boot volume'))

# --- a boot module missing the system volume does not need: the fallback --------

machine = Machine('missing-usb-hid', '', system_disk_arguments('ahci', system_disk), change_esp=remove('usb-hid'))
shell = machine.wait_for(SHELL, 180)
log = machine.log()
machine.stop()
check('missing usb-hid: named', has(log, r'\[bootset\] usb-hid: not on the boot volume'))
check('missing usb-hid: the boot pass loads it from /lib/modules for the keyboard',
      has(log, r'\[modules\] usb-hid for \S+') and has(log, r'\[modules\] linked usb-hid at (?!.*from the boot set)'))
check('missing usb-hid: the shell started', shell)

# --- driver.builtin-only: nothing linked, and said where the volume is missed ------

machine = Machine('builtin-only', 'driver.builtin-only rootwait=2', system_disk_arguments('ahci', system_disk))
machine.wait_for(STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: [^\n]+\n', 180)
log = machine.log()
machine.stop()
check('driver.builtin-only: no boot module linked, and the storage summary says why ahci is not there',
      has(log, r'\[bootset\] linked 0 of the %d modules' % len(boot_set)) and
      has(log, STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: not linked: driver\.builtin-only'))

# --- the library module missing: its dependents refused, all from /lib/modules -----

machine = Machine('missing-usb-core', '', system_disk_arguments('ahci', system_disk),
                  ['-drive', 'if=none,id=stick,format=raw,snapshot=on,file=' + blank_stick,
                   '-device', 'usb-storage,bus=xhci.0,drive=stick'],
                  change_esp=remove('usb-core'))
shell = machine.wait_for(SHELL, 180)
log = machine.log()
machine.stop()
check('missing usb-core: named, and its dependents refused for it',
      has(log, r'\[bootset\] usb-core: not on the boot volume') and
      all(has(log, r'\[modules\] %s refused: a library module it depends on is not loaded \(usb-core' % name) and
          has(log, r'\[bootset\] %s: refused: a library module it depends on is not loaded' % name)
          for name in ('usb-storage', 'usb-hid')))


def linked_from_volume(log, name):
    """Where the log says name was linked from /lib/modules, or -1."""
    found = re.search(r'\[modules\] linked %s at (?!.*from the boot set)' % re.escape(name), log)
    return found.start() if found else -1


core_at = linked_from_volume(log, 'usb-core')
check('missing usb-core: the boot pass loads it from /lib/modules, then the keyboard\'s and the stick\'s drivers',
      core_at >= 0 and all(linked_from_volume(log, name) > core_at for name in ('usb-hid', 'usb-storage')))
check('missing usb-core: the shell started', shell)

# --- a bad signature ---------------------------------------------------------------


def damage_signature(name):
    def change(folder):
        path = os.path.join(folder, name + '.fmod')
        with open(path, 'rb') as stream:
            data = bytearray(stream.read())
        offset, size = elf_section(bytes(data), '.fpos.signature')
        data[offset + size - 1] ^= 0x40
        with open(path, 'wb') as stream:
            stream.write(data)
    return change


machine = Machine('bad-signature', '', system_disk_arguments('ahci', system_disk),
                  ['-drive', 'if=none,id=stick,format=raw,snapshot=on,file=' + blank_stick,
                   '-device', 'usb-storage,bus=xhci.0,drive=stick'],
                  change_esp=damage_signature('usb-storage'))
shell = machine.wait_for(SHELL, 180)
log = machine.log()
machine.stop()
check('bad signature: the kernel refuses usb-storage naming its signature',
      has(log, r'\[modules\] usb-storage refused: .*signature') and
      has(log, r'\[bootset\] usb-storage: refused: .*signature'))
check('bad signature: the system volume\'s copy loads for the USB stick',
      has(log, r'\[modules\] linked usb-storage at .*signature verified(?!.*from the boot set)'))
check('bad signature: the shell started', shell)

# --- a file that is no module --------------------------------------------------


def overwrite(name):
    def change(folder):
        with open(os.path.join(folder, name + '.fmod'), 'wb') as stream:
            stream.write(b'this is not a module\n' * 64)
    return change


machine = Machine('not-module', '', system_disk_arguments('ahci', system_disk), change_esp=overwrite('sdhci'))
shell = machine.wait_for(SHELL, 180)
log = machine.log()
machine.stop()
check('no module: the loader says so', has(log, r'Boot set: sdhci: not a module of this machine, skipped'))
check('no module: the kernel names it', has(log, r'\[bootset\] sdhci: its file is no module of this machine'))
check('no module: the rest linked',
      has(log, r'\[bootset\] linked %d of the %d modules' % (len(boot_set) - 1, len(boot_set))))
check('no module: the shell started', shell)

# --- no boot-set file ----------------------------------------------------------------


def remove_set(folder):
    os.remove(os.path.join(folder, 'boot-set'))


machine = Machine('no-boot-set', 'rootwait=2', system_disk_arguments('ahci', system_disk), change_esp=remove_set)
machine.wait_for(STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: [^\n]+\n', 180)
log = machine.log()
machine.stop()
check('no boot set: the loader says so', has(log, r'Boot set: no \\FreePascalOS\\boot\\boot-set'))
check('no boot set: the kernel names the modules its build expected',
      has(log, r'\[bootset\] the loader found no \\FreePascalOS\\boot\\boot-set: this kernel\'s boot set is '
               r'missing \(' + re.escape(' '.join(boot_set))))
check('no boot set: no system volume, and the summary names ahci',
      has(log, STORAGE_SEEN + r'[\s\S]*\[bootset\] ahci: missing: the loader read no boot set'))

finish()
