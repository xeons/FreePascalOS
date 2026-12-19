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
USB hub test: devices behind hubs on QEMU's xHCI (qemu-xhci, whose
usb-hub is a full speed USB 1.1 hub with 8 ports), and the wait for a
system volume that comes late.

The machine starts with no system disk and rootwait=90:

    root port 1: hub A
        port 1: USB keyboard
        port 3: hub B (port power switched per port: port-power=on)
            port 2: USB tablet
            port 4: (the system stick, plugged in later)
    root port 2: a chain of five hubs (QEMU's limit too), the fifth with
        port 1: a USB mouse (depth 5: as deep as USB goes)

and checks that

  - every hub is taken (depths 0-4) and every device behind them set
    up;
  - the first program says it waits for the system volume; the system
    stick (a copy of the system disk) plugged in behind hub B ends the
    wait, and the system starts from it (root logged in);
  - the keyboard behind hub A types;
  - a disk plugged in behind hub A while the system runs is mounted,
    and a hub plugged in with a disk behind it takes it; unplugging that
    hub takes the disk away with it (its volume leaves the list).

    test-usb-hubs.py <esp-directory> <system-disk-image> [<usb-test-disk-image>]

Prints "USB HUB TEST PASSED" and exits with 0 when every check passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
usb_test_disk = sys.argv[3] if len(sys.argv) > 3 else os.path.join(build_directory, 'test-disk-usb.img')
work = os.path.abspath(os.path.join(build_directory, 'usb-hub-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root rootwait=90 bootlog=off\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
if not os.path.exists(usb_test_disk):
    print('USB HUB TEST FAILED: ' + usb_test_disk + ' is missing (make test-disk builds it)')
    sys.exit(1)
for name in ('late-disk.img', 'hub-disk.img'):
    shutil.copy(usb_test_disk, os.path.join(work, name))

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

# The chain on root port 2: hubs at 2, 2.1, 2.1.1, 2.1.1.1 and 2.1.1.1.1.
chain = ['2', '2.1', '2.1.1', '2.1.1.1', '2.1.1.1.1']
chain_devices = []
for index, port in enumerate(chain):
    chain_devices += ['-device', 'usb-hub,bus=xhci.0,port=' + port + ',id=chain' + str(index)]

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '512M', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
    '-device', 'usb-hub,bus=xhci.0,port=1,id=huba',
    '-device', 'usb-kbd,bus=xhci.0,port=1.1,id=hubkeyboard',
    '-device', 'usb-hub,bus=xhci.0,port=1.3,id=hubb,port-power=on',
    '-device', 'usb-tablet,bus=xhci.0,port=1.3.2',
    *chain_devices,
    '-device', 'usb-mouse,bus=xhci.0,port=2.1.1.1.1.1',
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
    print('USB HUB TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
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


def wait_for_pattern(pattern, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        found = re.search(pattern, bytes(received[start:]))
        if found:
            return found
    return None


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.02)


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


def log_has(pattern, start=0):
    return re.search(pattern, bytes(received[start:])) is not None


checks = []

# Start-up: the hubs and what is behind them, then the wait.
waiting = wait_for('[init] Waiting up to 90 s for the system volume', 150)
if not waiting:
    give_up('the first program did not wait for the system volume')
hub_a = re.search(rb'\[usb\] Port (1-\d+): hub, 8 ports, USB 2, depth 0', bytes(received))
root_a = hub_a.group(1).decode() if hub_a else 'none'
checks.append(('hub A on a root port is taken', hub_a is not None))
checks.append(('the keyboard behind hub A',
               log_has(rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.1: interface 0 class 03/01/01 .*driver hid')))
checks.append(('hub B behind hub A, its ports powered one by one',
               log_has(rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.3: hub, 8 ports, USB 2, power per port, depth 1')))
checks.append(('the tablet behind hub B',
               log_has(rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.3\.2: interface 0 class 03/00/00 .*driver hid')))
depths = [int(depth) for depth in re.findall(rb'\[usb\] Port 1-\d+[.\d]*: hub, 8 ports, USB 2, (?:power per port, )?depth (\d)',
                                             bytes(received))]
checks.append(('a chain of five hubs (depths 0 to 4)', all(depth in depths for depth in range(5))))
checks.append(('the mouse at depth 5, behind the fifth hub',
               log_has(rb'\[usb\] Port 1-\d+\.1\.1\.1\.1\.1: interface 0 class 03/01/02 .*driver hid')))

# The system stick, plugged in behind hub B while the first program
# waits.
start = len(received)
send_to_monitor('drive_add 0 if=none,id=systemstick,format=raw,file=' + os.path.join(work, 'system.img') + '\n')
send_to_monitor('device_add usb-storage,bus=xhci.0,port=1.3.4,drive=systemstick,id=systemstick\n')
selected = wait_for('[init] System volume: /', 60, start)
checks.append(('the system stick behind hub B ends the wait for the system volume', selected and
               log_has(rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.3\.4: interface 0 class 08/06/50 .*driver usb-storage',
                       start)))
if not selected:
    give_up('the system stick was not taken as the system volume')
if not wait_for('fpos:/$ ', 180, start) and not wait_for('fpos:/# ', 5, start):
    give_up('the shell did not start')
collect(3)

# The keyboard behind hub A types (QEMU sends keys to the newest
# keyboard: the USB one).
KEY_NAMES = {' ': 'spc', '-': 'minus'}


def type_on_keyboard(text):
    for character in text:
        if character in KEY_NAMES:
            name = KEY_NAMES[character]
        elif character.isupper():
            name = 'shift-' + character.lower()
        else:
            name = character
        send_to_monitor('sendkey ' + name + '\n')


start = len(received)
type_on_keyboard('echo Hub-Keyboard')
send_to_monitor('sendkey ret\n')
checks.append(('the keyboard behind hub A types', wait_for('\nHub-Keyboard', 15, start)))

# A disk plugged in behind hub A while the system runs.
start = len(received)
send_to_monitor('drive_add 0 if=none,id=latedisk,format=raw,file=' + os.path.join(work, 'late-disk.img') + '\n')
send_to_monitor('device_add usb-storage,bus=xhci.0,port=1.5,drive=latedisk,id=latedisk\n')
checks.append(('a disk plugged in behind hub A is set up', wait_for_pattern(
    rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.5: interface 0 class 08/06/50 .*driver usb-storage', 30, start)
    is not None))

# A hub plugged in with a disk behind it, then unplugged: the disk goes
# with it.
start = len(received)
send_to_monitor('device_add usb-hub,bus=xhci.0,port=1.6,id=hubc\n')
hub_c = wait_for_pattern(rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.6: hub, 8 ports', 30, start)
send_to_monitor('drive_add 0 if=none,id=hubdisk,format=raw,file=' + os.path.join(work, 'hub-disk.img') + '\n')
send_to_monitor('device_add usb-storage,bus=xhci.0,port=1.6.1,drive=hubdisk,id=hubdisk\n')
hub_disk = wait_for_pattern(
    rb'\[usb\] Port ' + re.escape(root_a.encode()) + rb'\.6\.1: interface 0 class 08/06/50 .*driver usb-storage', 30, start)
checks.append(('a hub plugged in while the system runs, and a disk behind it', hub_c is not None and hub_disk is not None))
hub_volume = wait_for_pattern(rb'\[fs\] (disk\d+p\d+): ', 30, start)
checks.append(('the disk behind the new hub is mounted', hub_volume is not None))
collect(2)
start = len(received)
send_to_monitor('device_del hubc\n')
taken = wait_for_pattern(rb'\[usb\] Port ' + re.escape(root_a.encode()) +
                         rb'\.6(\.1: device taken away with its hub|: device unplugged)', 30, start)
collect(3)
checks.append(('unplugging the hub takes the disk behind it away',
               taken is not None and log_has(rb'\.6\.1: device taken away with its hub', start) and
               log_has(rb'\.6: device unplugged', start)))
if hub_volume is not None:
    checks.append(('its volume goes with it', wait_for('[fs] ' + hub_volume.group(1).decode() + ': gone', 20, start)))
start = len(received)
type_on_serial(b'echo STILL-$((40+2))\r')
checks.append(('the system goes on', wait_for('STILL-42', 20, start)))

# Suspend to RAM: the hubs are set up again before the devices behind
# them, which come back in place (the system volume behind hub B keeps
# working, the keyboard behind hub A types).
start = len(received)
type_on_serial(b'suspend; echo RESUMED $((1+1))\r')
asleep = wait_for('suspending to RAM', 20, start)
time.sleep(3)
send_to_monitor('system_wakeup\n')
woke = wait_for('RESUMED 2', 90, start)
checks.append(('suspend to RAM: the machine slept and woke', asleep and woke))
collect(2)
checks.append(('suspend to RAM: every device behind the hubs set up again in place',
               woke and not log_has(rb'not set up again after waking', start) and
               not log_has(rb'taken away', start)))
type_on_serial(b'head -c 5 /etc/passwd; echo; echo READ-$((3+4))\r')
checks.append(('suspend to RAM: the system volume behind hub B reads', wait_for('root:\r\nREAD-7', 20, start) or
               wait_for('root:\nREAD-7', 1, start)))
start = len(received)
type_on_keyboard('echo Woken-Keyboard')
send_to_monitor('sendkey ret\n')
checks.append(('suspend to RAM: the keyboard behind hub A types', wait_for('\nWoken-Keyboard', 15, start)))

save_log()
qemu.kill()
qemu.wait()
failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('ok    ' if passed else 'FAIL  ') + name)
if failed:
    print('USB HUB TEST FAILED (serial log in ' + serial_log + ')')
    sys.exit(1)
# KEEP_WORK=1 keeps the work directory (the serial log) after a pass.
if not os.environ.get('KEEP_WORK'):
    shutil.rmtree(work, ignore_errors=True)
print('USB HUB TEST PASSED')
