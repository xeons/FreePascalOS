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
USB storage recovery test: a system stick that does not answer at
first, behind a hub, with a damaged partition table.

The machine starts with a hub on QEMU's xHCI and no system disk; while
the first program waits for the system volume, the system stick (a copy
of the system disk) is plugged in behind the hub, as a live USB stick
sits behind a laptop's USB-A expansion card (plugged in late, since
the firmware would mend the damaged table below at boot), with two
faults:

  - the kernel option usbstoragefaults=2: the first two tries of a READ
    lose their status, as if the device had stopped answering;
  - the stick's primary GPT entry array is overwritten (the damage a
    write to the wrong blocks would leave; its backup at the image's end
    is whole).

and checks that

  - the first failed try is written to the log (command, tag, stage)
    and followed by a Bulk-Only reset recovery, the second by a reset of
    the device on its hub port, set up again in place, and the third
    try works: no replug needed;
  - the damaged entry array is read twice (the same both times: damaged
    on the disk) and the backup GPT used, so the partitions are found;
  - the system starts from the stick (root logged in), and a file
    written to it reads back after a sync.

    test-usb-storage-recovery.py <esp-directory> <system-disk-image>

Prints "USB STORAGE RECOVERY TEST PASSED" and exits with 0 when every
check passed.
"""
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import time
import zlib

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'usb-storage-recovery-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root rootwait=90 bootlog=off usbstoragefaults=2\n')
stick = os.path.join(work, 'stick.img')
shutil.copy(system_disk, stick)


def damage_primary_entries(path):
    """Overwrites the primary GPT entry array; True if the image has a
    GPT whose backup is whole."""
    with open(path, 'r+b') as image:
        image.seek(512)
        header = image.read(92)
        if header[:8] != b'EFI PART':
            return False
        backup_lba, = struct.unpack('<Q', header[32:40])
        entries_lba, count, size = struct.unpack('<QII', header[72:88])
        image.seek(backup_lba * 512)
        backup = image.read(92)
        if backup[:8] != b'EFI PART':
            return False
        backup_entries_lba, = struct.unpack('<Q', backup[72:80])
        image.seek(backup_entries_lba * 512)
        if zlib.crc32(image.read(count * size)) != struct.unpack('<I', backup[88:92])[0]:
            return False
        image.seek(entries_lba * 512)
        image.write(bytes((index * 37 + 11) & 0xFF for index in range(count * size)))
    return True


if not damage_primary_entries(stick):
    print('USB STORAGE RECOVERY TEST FAILED: ' + system_disk + ' has no GPT with a whole backup')
    sys.exit(1)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

serial_log = os.path.join(work, 'serial.log')
monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '512M', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
    '-device', 'usb-hub,bus=xhci.0,port=1,id=hub',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-display', 'none', '-no-reboot'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
received = bytearray()


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def give_up(message):
    save_log()
    print('USB STORAGE RECOVERY TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
    qemu.kill()
    sys.exit(1)


def open_serial_input():
    deadline = time.time() + 60
    while time.time() < deadline:
        if qemu.poll() is not None:
            break
        try:
            descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(descriptor, True)
            return os.fdopen(descriptor, 'wb', buffering=0)
        except OSError:
            time.sleep(0.1)
    give_up('QEMU did not start (errors in ' + os.path.join(work, 'qemu-errors.log') + ')')


serial_in = open_serial_input()


def collect(seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.02)


def log_has(pattern, start=0):
    return re.search(pattern, bytes(received[start:])) is not None


monitor = None


def send_to_monitor(command):
    global monitor
    if monitor is None:
        for attempt in range(50):
            try:
                monitor = socket.socket(socket.AF_UNIX)
                monitor.connect(monitor_path)
                break
            except OSError:
                monitor = None
                time.sleep(0.1)
        if monitor is None:
            give_up('the QEMU monitor did not answer')
    monitor.sendall(command.encode())
    time.sleep(0.1)


checks = []
if not wait_for('[init] Waiting up to 90 s for the system volume', 150):
    give_up('the first program did not wait for the system volume')
send_to_monitor('drive_add 0 if=none,id=stick,format=raw,file=' + stick + '\n')
send_to_monitor('device_add usb-storage,bus=xhci.0,port=1.2,drive=stick,id=stick\n')
selected = wait_for('[init] System volume: /', 90)
stick_port = rb'Port 1-\d+\.2'
checks.append(('the first lost status is logged and gets a Bulk-Only reset recovery', log_has(
    rb'\[usb\] ' + stick_port + rb': mass storage READ\(10\) of \d+ bytes in \(tag \d+, try 1\): '
    rb'status stage timed out; Bulk-Only reset recovery, then the command again')))
checks.append(('the second gets the device reset on its hub port', log_has(
    rb'\[usb\] ' + stick_port + rb': mass storage READ\(10\) of \d+ bytes in \(tag \d+, try 2\): '
    rb'status stage timed out; the device reset on its port, then the command again')))
checks.append(('the device is set up again in place', log_has(
    rb'\[usb\] ' + stick_port + rb': reset on its port and set up again in place')))
checks.append(('no device was taken away or given up', not log_has(
    rb'\[usb\][^\n]*(taken away|given up|not set up again|could not be reset|not ready)')))
checks.append(('the damaged entry array is read twice and found damaged on the disk', log_has(
    rb'\[partitions\] disk\d+: a GPT entry array\'s checksum does not match, the same on a second read')))
checks.append(('the backup GPT is used', log_has(
    rb'\[partitions\] disk\d+: the primary GPT is damaged; the backup at block \d+ is used')))
checks.append(('the system starts from the stick', selected))
if not selected:
    give_up('the system stick was not taken as the system volume')
if not wait_for('fpos:/$ ', 180) and not wait_for('fpos:/# ', 5):
    give_up('the shell did not start')
collect(2)
start = len(received)
type_on_serial(b'echo RECOVERED-$((6*7)) > /recovery.txt; sync; cat /recovery.txt\r')
checks.append(('a file written to the stick reads back', wait_for('\nRECOVERED-42', 30, start)))

save_log()
qemu.kill()
qemu.wait()
failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('ok    ' if passed else 'FAIL  ') + name)
if failed:
    print('USB STORAGE RECOVERY TEST FAILED (serial log in ' + serial_log + ')')
    sys.exit(1)
# KEEP_WORK=1 keeps the work directory (the serial log) after a pass.
if not os.environ.get('KEEP_WORK'):
    shutil.rmtree(work, ignore_errors=True)
print('USB STORAGE RECOVERY TEST PASSED')
