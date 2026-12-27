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
USB Attached SCSI test (Drivers.UasTransport): QEMU's usb-uas disks,
one on a SuperSpeed port of a qemu-xhci (bulk streams), one on a
controller with only USB 2 ports (high speed: no streams, the data
waits for READ READY and WRITE READY), each holding a copy of the USB
test disk (an exFAT partition), and a Bulk-Only stick (usb-storage)
beside them. The kernel option fstest runs the file system read and
write tests on both UAS disks; then, in the kernel debug shell (kshell):

- both UAS interfaces are bound to uas, with streams on SuperSpeed and
  a queue depth of 32 without them on high speed; the Bulk-Only stick
  stays usb-storage's (uas declines it: no UAS setting);
- the file system tests pass on both UAS disks, and the host finds both
  images whole afterwards (scripts/verify-test-disk.sh: fsck and the
  files written);
- the SuperSpeed disk's interface rebound (device rebind: its streams
  freed, setting 0, then probed again) comes back bound to uas with
  its streams,
- its volumes kept through it (the block class holds the disk);
- the high speed disk unplugged through QEMU's monitor (usb-uas cannot
  be plugged in later), its disk goes;
- at the restart (kshell reboot) the UAS disk left is put back in
  setting 0 and reset (uas_shutdown), and nothing failed on the way.

    test-uas.py <esp-directory> <usb-test-disk-image>

Prints "UAS TEST PASSED" and exits with 0 when every check passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, usb_test_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
scripts = os.path.dirname(os.path.abspath(__file__))
work = os.path.abspath(os.path.join(build_directory, 'uas-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text kshell bootlog=off fstest\n')
super_disk = os.path.join(work, 'uas-super.img')
high_disk = os.path.join(work, 'uas-high.img')
stick = os.path.join(work, 'stick.img')
for path in (super_disk, high_disk):
    shutil.copy(usb_test_disk, path)
subprocess.run(['mkfs.fat', '-C', '-n', 'BOTSTICK', stick, '8192'], check=True, stdout=subprocess.DEVNULL)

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
    '-m', '1G', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    # Controller 1: USB 2 and USB 3 ports; the UAS disk takes SuperSpeed.
    '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
    '-device', 'usb-uas,id=uassuper,bus=xhci.0,port=1',
    '-drive', 'if=none,id=superdisk,format=raw,cache=unsafe,file=' + super_disk,
    '-device', 'scsi-hd,bus=uassuper.0,scsi-id=0,lun=0,drive=superdisk',
    '-drive', 'if=none,id=stick,format=raw,cache=unsafe,file=' + stick,
    '-device', 'usb-storage,bus=xhci.0,port=2,drive=stick',
    # Controller 2: USB 2 ports only, so the UAS disk runs at high speed.
    '-device', 'qemu-xhci,id=xhci2,p2=4,p3=0',
    '-device', 'usb-uas,id=uashigh,bus=xhci2.0,port=1',
    '-drive', 'if=none,id=highdisk,format=raw,cache=unsafe,file=' + high_disk,
    '-device', 'scsi-hd,bus=uashigh.0,scsi-id=0,lun=0,drive=highdisk',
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
    print('UAS TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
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
        if qemu.poll() is not None:
            collect(0.5)
            return text.encode() in received[start:]
    return False


def wait_for_pattern(pattern, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if re.search(pattern, bytes(received[start:])):
            return True
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.02)


def shell(command, seconds=30):
    """Runs a kshell command; the log from its echo on."""
    start = len(received)
    type_on_serial(command.encode() + b'\r')
    wait_for('kshell> ', seconds, start + len(command))
    return start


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
    time.sleep(0.2)


checks = []
if not wait_for('kshell> ', 240):
    give_up('the kernel debug shell did not start')
collect(1)
checks.append(('the SuperSpeed UAS disk uses streams', log_has(
    rb'\[usb\] Port 1-1: mass storage: USB Attached SCSI \(setting 0, queue depth \d+, streams\)')))
checks.append(('the high speed UAS disk has 32 tags and no streams', log_has(
    rb'\[usb\] Port 2-1: mass storage: USB Attached SCSI \(setting 0, queue depth 32, no streams\)')))
checks.append(('the SuperSpeed one is on a SuperSpeed link', log_has(rb'\[usb\] Port 1-1: device 46F4:0003, super speed')))
checks.append(('the high speed one is on a high speed link', log_has(rb'\[usb\] Port 2-1: device 46F4:0003, high speed')))
checks.append(('both UAS interfaces are bound to uas', log_has(
    rb'\[devices\] 1-1:1\.0 46F4:0003 USB mass storage: started, uas') and log_has(
    rb'\[devices\] 2-1:1\.0 46F4:0003 USB mass storage: started, uas')))
checks.append(('the Bulk-Only stick stays usb-storage\'s', log_has(
    rb'\[devices\] 1-2:1\.0 [0-9A-F:]+ USB mass storage: started, usb-storage')))
fs_passes = len(re.findall(rb'\[selftest\] filesystem exfat on [^\n]*passed', bytes(received)))
write_passes = len(re.findall(rb'\[selftest\] filesystem writes exfat on [^\n]*passed', bytes(received)))
checks.append(('the file system read tests pass on both UAS disks', fs_passes >= 2))
checks.append(('the file system write tests pass on both UAS disks', write_passes >= 2))

# The SuperSpeed disk's interface rebound.
start = shell('device rebind 1-1:1.0', 90)
wait_for_pattern(rb'\[fs\] disk\d+: exfat[^\n]*mounted', 60, start)
collect(2)
checks.append(('a rebound UAS interface is bound to uas again with its streams', log_has(
    rb'\[usb\] Port 1-1: mass storage: USB Attached SCSI \(setting 0, queue depth \d+, streams\)', start) and
    log_has(rb'1-1:1\.0[^\n]*uas', start)))
checks.append(('its disk is back with its driver (its volumes kept)', log_has(
    rb'\[block\] disk\d+: back with its driver', start)))

# The high speed one unplugged (QEMU's usb-uas is not hot-pluggable, so
# it is the one plugged in at boot).
start = len(received)
send_to_monitor('device_del uashigh\n')
checks.append(('unplugged, its disk goes', wait_for_pattern(rb'\[block\] disk\d+: unplugged', 30, start)))
collect(2)

# The restart.
start = len(received)
type_on_serial(b'reboot\r')
wait_for('[power] rebooting', 30, start)
qemu.wait(timeout=60)
collect(1)
checks.append(('at the restart the UAS disk left is reset (uas_shutdown)', log_has(
    rb'\[usb\] Port 1-1: reset on its port and set up again in place', start) and not log_has(
    rb'\[usb\] Port 2-1: reset', start)))
checks.append(('nothing failed on the way', not log_has(
    rb'\[usb\][^\n]*(over UAS:|given up|not set up again|could not be reset|not ready|refused)')))
save_log()

verified = True
for path in (super_disk, high_disk):
    result = subprocess.run([os.path.join(scripts, 'verify-test-disk.sh'), path], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    if result.returncode != 0:
        verified = False
        sys.stdout.write(result.stdout.decode(errors='replace'))
checks.append(('the host finds both UAS images whole (fsck, the files written)', verified))

failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('ok    ' if passed else 'FAIL  ') + name)
if failed:
    print('UAS TEST FAILED (serial log in ' + serial_log + ')')
    sys.exit(1)
# KEEP_WORK=1 keeps the work directory (the serial log) after a pass.
if not os.environ.get('KEEP_WORK'):
    shutil.rmtree(work, ignore_errors=True)
print('UAS TEST PASSED')
