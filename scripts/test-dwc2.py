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
DWC2 test (docs/architecture/driver-framework-status.md, "DWC2"): boots
the native AArch64 image on QEMU's raspi4b with the Pi 4 device tree
(its USB node made mainline's brcm,bcm2835-usb, host mode) and, on the
DWC2's one root port, QEMU's hub (full speed) holding a USB keyboard and
a USB stick that is a copy of the system disk. Checks:

- the dwc2 driver's start line (the Broadcom parameters: 8 channels,
  FIFOs 774/1024/500 words) and the device tree node started by dwc2;
- the hub, the keyboard (hid) and the stick (usb-storage) set up behind
  the root port, and the system volume (FPOSROOT) mounted from the
  stick: the boot comes up from it;
- through the serial shell: a file written on the stick, synced and read
  back (bulk OUT and IN), and the stick's blocks read whole (dd);
- keys typed on the USB keyboard (QEMU's sendkey: interrupt IN through
  the hub) make a file the serial shell then sees;
- after QEMU ends, the file is on the stick's image (debugfs).

    test-dwc2.py <fpos.img> <system-disk-image> <pi4-firmware-zip>

The device tree comes from the Pi 4 UEFI firmware zip
(RPi4_UEFI_Firmware_v1.53.zip, bcm2711-rpi-4-b.dtb). Exits with 0 when
every check passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import zipfile

image, system_disk, firmware_zip = sys.argv[1], sys.argv[2], sys.argv[3]
build_directory = os.path.dirname(os.path.dirname(image))

work = os.path.join(build_directory, 'dwc2-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)

if not os.path.exists(firmware_zip):
    print('DWC2 TEST FAILED: no Pi 4 firmware zip at ' + firmware_zip +
          ' (RPi4_UEFI_Firmware_v1.53.zip from github.com/pftf/RPi4)')
    sys.exit(1)
tree = os.path.join(work, 'dwc2-test.dtb')
with zipfile.ZipFile(firmware_zip) as archive:
    with archive.open('bcm2711-rpi-4-b.dtb') as source, open(tree, 'wb') as target:
        shutil.copyfileobj(source, target)
for arguments in (['-t', 's', tree, '/soc/usb@7e980000', 'compatible', 'brcm,bcm2835-usb'],
                  ['-t', 's', tree, '/soc/usb@7e980000', 'status', 'okay'],
                  ['-t', 's', tree, '/soc/usb@7e980000', 'dr_mode', 'host']):
    subprocess.run(['fdtput'] + arguments, check=True)

stick = os.path.join(work, 'stick.img')
shutil.copy(system_disk, stick)
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
monitor_path = os.path.join(work, 'monitor.sock')

qemu = subprocess.Popen([
    'qemu-system-aarch64', '-M', 'raspi4b', '-kernel', image, '-dtb', tree,
    '-append', ('mode=text watchdog=0 autologin=root ' + os.environ.get('TEST_KERNEL_OPTIONS', '')).strip(),
    '-display', 'none', '-no-reboot',
    '-serial', 'pipe:' + os.path.join(work, 'serial'), '-serial', 'null',
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-device', 'usb-hub,bus=usb-bus.0,port=1',
    '-device', 'usb-kbd,bus=usb-bus.0,port=1.1',
    '-drive', 'if=none,id=stick,format=raw,file=' + stick,
    '-device', 'usb-storage,bus=usb-bus.0,port=1.2,drive=stick'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
serial_in = None
deadline = time.time() + 60
while serial_in is None and time.time() < deadline and qemu.poll() is None:
    try:
        descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
        os.set_blocking(descriptor, True)
        serial_in = os.fdopen(descriptor, 'wb', buffering=0)
    except OSError:
        time.sleep(0.1)
received = bytearray()


def collect(seconds):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for(text, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return text.encode() in received[start:]


def type_line(text):
    for byte in text.encode() + b'\r':
        serial_in.write(bytes([byte]))
        time.sleep(0.01)


def run(command, marker, seconds=60):
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    # The marker's own line, with the status (the command's echo has the
    # marker too, and log lines the services write can split it).
    pattern = re.compile(r'^' + re.escape(marker) + r'-(\d+)\s*$', re.M)
    end = time.time() + seconds
    found = None
    while found is None and time.time() < end and qemu.poll() is None:
        collect(0.2)
        found = pattern.search(received[start:].decode('utf-8', 'replace'))
    text = received[start:].decode('utf-8', 'replace')
    return text, found is not None and found.group(1) == '0'


monitor = None


def to_monitor(command):
    global monitor
    if monitor is None:
        monitor = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        monitor.connect(monitor_path)
    monitor.sendall((command + '\n').encode())
    time.sleep(0.08)


KEY_NAMES = {' ': 'spc', '-': 'minus', '.': 'dot', '/': 'slash', '>': 'shift-dot'}


def type_on_keyboard(text):
    for character in text:
        to_monitor('sendkey ' + KEY_NAMES.get(character, character))
    to_monitor('sendkey ret')


failures = []


def check(condition, what):
    print(('ok   ' if condition else 'FAIL ') + what)
    if not condition:
        failures.append(what)


log = ''
try:
    booted = wait_for('fpos:/', 240)
    log = received.decode('utf-8', 'replace')
    check(re.search(r'\[usb\] DWC2 controller 1 \(/soc/usb@7e980000\): Broadcom BCM2835, core [0-9.a-f]+, '
                    r'8 channels, FIFOs 774/1024/500', log) is not None, 'dwc2 start line with the Broadcom parameters')
    check('/soc/usb@7e980000 usb (brcm,bcm2835-usb): started, dwc2' in log, 'the device tree node started by dwc2')
    check(re.search(r'Port 1-1: hub, \d+ ports', log) is not None, 'the hub on the root port')
    check(re.search(r'Port 1-1\.1: interface 0 class 03/01/01 .*driver hid', log) is not None,
          'the keyboard behind the hub bound to hid')
    check(re.search(r'Port 1-1\.2: interface 0 class 08/06/50 .*driver usb-storage', log) is not None,
          'the stick behind the hub bound to usb-storage')
    check(re.search(r'ext4 "FPOSROOT".*mounted', log) is not None, 'the system volume mounted from the stick')
    check(booted, 'the shell prompt (booted from the stick)')
    if booted:
        text, passed = run('echo dwc2-write-check > /dwc2-test.txt && sync && cat /dwc2-test.txt', 'W1')
        check(passed and re.search(r'^dwc2-write-check\s*$', text, re.M) is not None,
              'a file written to the stick, synced, read back')
        text, passed = run('dd if=/dev/disk0 of=/dev/null bs=65536', 'D1', 180)
        check(passed, 'the whole stick read (dd, 64 KiB transfers)')
        type_on_keyboard('echo typed > /dwc2-keys.txt')
        time.sleep(2)
        text, passed = run('cat /dwc2-keys.txt', 'K1')
        check(passed and re.search(r'^typed\s*$', text, re.M) is not None,
              'keys typed on the USB keyboard reached a shell')
        run('sync', 'S1')
finally:
    collect(0.5)
    with open(os.path.join(work, 'serial.log'), 'wb') as output:
        output.write(received)
    if monitor is not None:
        try:
            to_monitor('quit')
        except OSError:
            pass
    try:
        qemu.wait(10)
    except subprocess.TimeoutExpired:
        qemu.kill()
        qemu.wait()

# The file on the stick's ext4 partition (it starts at block 2048).
partition = os.path.join(work, 'partition.img')
with open(stick, 'rb') as source, open(partition, 'wb') as target:
    source.seek(2048 * 512)
    shutil.copyfileobj(source, target)
found = subprocess.run(['debugfs', '-R', 'cat /dwc2-test.txt', partition],
                       capture_output=True, text=True).stdout
check('dwc2-write-check' in found, 'the written file is on the stick image')
os.remove(partition)

if failures:
    print('DWC2 TEST FAILED: %d of the checks (serial log: %s)' % (len(failures),
                                                                 os.path.join(work, 'serial.log')))
    sys.exit(1)
print('DWC2 TEST PASSED')
