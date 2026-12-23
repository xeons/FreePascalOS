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
USB device nodes test (docs/architecture/device-nodes.md, "USB"): boots
q35 with QEMU's xHCI holding a keyboard, a tablet, a USB disk, a USB
audio device left to driver.disable=audio, and a hub with a mouse
behind it, and checks through the serial shell and devquery:

- the [devices] list's USB part: the keyboard's and tablet's interfaces
  bound to hid, the disk's to usb-storage, the hub's to hub and the
  mouse behind it to hid, the devices to the generic driver usb, the
  audio control interface disabled with its driver named;
- the tree: the devices below the xHCI function's node, the interfaces
  below their device, the mouse below the hub;
- a keyboard interface's binding: the game pad driver tried first and
  declined, hid won by its interface class rule (usb:ic03, a class);
- the drivers list (audio disabled) and a driver's rules;
- a USB disk plugged in through QEMU's monitor (device_add) gets nodes
  bound to usb and usb-storage and its disk appears; unplugged
  (device_del), its nodes are removed and the disk goes; a keyboard
  likewise, bound to hid; an open waiting for events was told: added,
  bound, removed.

    test-usb-nodes.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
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

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'usb-nodes-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root driver.disable=audio ' +
                   os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
for name in ('boot.img', 'hot.img'):
    with open(os.path.join(work, name), 'wb') as image:
        image.truncate(16 * 1024 * 1024)
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
monitor_path = os.path.join(work, 'monitor.sock')

accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
    '-device', 'usb-kbd,bus=xhci.0',
    '-device', 'usb-tablet,bus=xhci.0',
    '-drive', 'if=none,id=bootdisk,format=raw,file=' + os.path.join(work, 'boot.img'),
    '-device', 'usb-storage,bus=xhci.0,drive=bootdisk',
    '-audiodev', 'none,id=sound0', '-device', 'usb-audio,bus=xhci.0,audiodev=sound0',
    '-device', 'usb-hub,bus=xhci.0,port=8',
    '-device', 'usb-mouse,bus=xhci.0,port=8.1',
    '-drive', 'if=none,id=hot,format=raw,file=' + os.path.join(work, 'hot.img'),
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-display', 'none', '-no-reboot'],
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


def run(command, marker, seconds=30):
    """Runs command in the shell; the text it printed (between the
    command line and the marker's line)."""
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    wait_for(marker + '-', seconds, start)
    collect(0.3)
    text = received[start:].decode('utf-8', 'replace')
    found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
    return text, found is not None and found.group(1) == '0'


def monitor(command):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.connect(monitor_path)
        connection.settimeout(5)
        time.sleep(0.3)
        try:
            connection.recv(65536)
        except socket.timeout:
            pass
        connection.sendall(command.encode() + b'\n')
        time.sleep(1)
        try:
            return connection.recv(65536).decode('utf-8', 'replace')
        except socket.timeout:
            return ''


def tree_line(text, pattern):
    """The tree line matching pattern: its indentation, node and text."""
    found = re.search(r'^( *)(\d+) ' + pattern, text, re.M)
    if found is None:
        return None
    return len(found.group(1)), int(found.group(2)), found.group(0)


def count_disks():
    text, ok = run('ls /dev | grep -c "^disk[0-9]*$"', 'COUNT' + str(len(received)))
    found = re.search(r'^(\d+)\s*$', text, re.M)
    return int(found.group(1)) if found else None


checks = []
shell = serial_in is not None and wait_for('fpos:/$ ', 150)
checks.append(('the shell runs', shell))
log = received.decode('utf-8', 'replace')
usb_lines = re.findall(r'\[devices\] (\d+-[\d.]+(?::\d+\.\d+)?) ([0-9A-F]{4}:[0-9A-F]{4}) ([^\r\n]*)', log)
listed = [' '.join(line) for line in usb_lines]


def listed_has(pattern):
    return any(re.search(pattern, line) for line in listed)


checks.append(('the [devices] list has the keyboard interface bound to hid',
               listed_has(r':1\.0 0627:0001 USB HID boot keyboard: started, hid')))
checks.append(('and the tablet\'s', listed_has(r':1\.0 0627:0001 USB HID: started, hid')))
checks.append(('and the disk\'s to usb-storage', listed_has(r':1\.0 \S+ USB mass storage: started, usb-storage')))
checks.append(('and the devices to the generic driver', listed_has(r'^\d+-\d+ 0627:0001 USB device: started, usb$')))
checks.append(('and the hub to the generic driver', listed_has(r'^\d+-\d+ \S+ USB hub: started, usb$')))
checks.append(('and the hub\'s interface to hub', listed_has(r'^\d+-\d+:1\.0 \S+ USB hub: started, hub$')))
checks.append(('and the mouse behind the hub to hid',
               listed_has(r'^\d+-\d+\.1:1\.0 0627:0001 USB HID boot mouse: started, hid')))
checks.append(('and the audio control interface disabled with its driver named',
               listed_has(r'USB audio control: disabled \([^\n]*driver\.disable=audio')))
checks.append(('and the audio streaming interface without a driver', listed_has(r'USB audio streaming: no driver')))
if shell:
    text, ok = run('devquery', 'TREE')
    nodes_before = set(int(found) for found in re.findall(r'^ *(\d+) ', text, re.M))
    controller = tree_line(text, r'\S+ USB controller \(xHCI\): started, xhci')
    keyboard_interface = tree_line(text, r'(\d+-[\d.]+):1\.0 USB HID boot keyboard: started, hid')
    keyboard = None
    if keyboard_interface is not None:
        location = re.search(r' (\d+-[\d.]+):1\.0 ', keyboard_interface[2]).group(1)
        keyboard = tree_line(text, re.escape(location) + r' USB device: started, usb')
    hub = tree_line(text, r'(\d+-\d+) USB hub: started, usb')
    mouse = None
    if hub is not None:
        location = re.search(r' (\d+-\d+) USB hub', hub[2]).group(1)
        mouse = tree_line(text, re.escape(location) + r'\.1 USB device: started, usb')
    checks.append(('devquery shows the xHCI controller', ok and controller is not None))
    checks.append(('with the keyboard below it', controller is not None and keyboard is not None and
                   keyboard[0] > controller[0]))
    checks.append(('and its interface below the keyboard', keyboard is not None and keyboard_interface is not None and
                   keyboard_interface[0] > keyboard[0]))
    checks.append(('and the mouse below the hub', hub is not None and mouse is not None and mouse[0] > hub[0]))
    if keyboard_interface is not None:
        text, ok = run('devquery show ' + str(keyboard_interface[1]), 'SHOW')
        checks.append(('the keyboard interface was bound to hid by its interface class rule',
                       ok and 'driver: hid by usb:ic03 (class)' in text))
        checks.append(('the game pad driver was tried first and declined',
                       re.search(r'candidate gamepad by usb:ic03 \(class\): declined', text) is not None))
        checks.append(('its identifiers name the interface class', 'usb:ic03isc01ip01' in text))
        checks.append(('and its properties the interface', 'property usb.interface-class = 3' in text))
    else:
        checks.append(('the keyboard interface is in the tree', False))
    text, ok = run('devquery drivers', 'DRIVERS')
    checks.append(('the drivers list has audio disabled', ok and re.search(r'audio \(usb\): .*disabled', text) is not None))
    checks.append(('and usb-storage with one device', re.search(r'usb-storage \(usb\): \d+ rules, 1 devices', text) is not None))
    text, ok = run('devquery driver gamepad', 'GAMEPAD')
    checks.append(('the game pad driver\'s rules are xpad\'s', ok and 'usb:v045EicFFisc5Dip01 (class)' in text))
    disks_before = count_disks()


    def new_line(text, pattern):
        """A tree line matching pattern of a node that was not there at first."""
        for found in re.finditer(r'^( *)(\d+) ' + pattern, text, re.M):
            if int(found.group(2)) not in nodes_before:
                return len(found.group(1)), int(found.group(2)), found.group(0)
        return None


    # The disk plugged in and out, with an open waiting for events.
    type_line('devquery events -t 60 > /tmp/events.log &')
    collect(2)
    answer = monitor('device_add usb-storage,bus=xhci.0,drive=hot,id=hotdisk')
    checks.append(('QEMU added the USB disk', 'Error' not in answer))
    collect(8)
    text, ok = run('devquery', 'PLUGGED')
    disk_device = new_line(text, r'\d+-[\d.]+ USB device: started, usb')
    disk_interface = new_line(text, r'\d+-[\d.]+:1\.0 USB mass storage: started, usb-storage')
    checks.append(('the plugged disk has a node bound to usb', disk_device is not None))
    checks.append(('and its interface one bound to usb-storage', disk_interface is not None))
    disks_plugged = count_disks()
    checks.append(('and its disk is there', disks_before is not None and disks_plugged == disks_before + 1))
    answer = monitor('device_del hotdisk')
    checks.append(('QEMU took the USB disk away', 'Error' not in answer))
    collect(6)
    text, ok = run('devquery', 'UNPLUGGED')
    checks.append(('its nodes are removed', disk_device is not None and disk_interface is not None and
                   re.search(r'^ *' + str(disk_device[1]) + r' \S+ USB device: removed', text, re.M) is not None and
                   re.search(r'^ *' + str(disk_interface[1]) + r' \S+ USB mass storage: removed', text, re.M)
                   is not None))
    checks.append(('and its disk is gone', count_disks() == disks_before))
    text, ok = run('devquery drivers', 'DRIVERS2')
    checks.append(('usb-storage has one device again', re.search(r'usb-storage \(usb\): \d+ rules, 1 devices', text)
                   is not None))

    # A keyboard likewise.
    answer = monitor('device_add usb-kbd,bus=xhci.0,id=hotkbd')
    checks.append(('QEMU added a keyboard', 'Error' not in answer))
    collect(6)
    text, ok = run('devquery', 'KEYBOARD')
    hot_keyboard = new_line(text, r'\d+-[\d.]+:1\.0 USB HID boot keyboard: started, hid')
    checks.append(('the plugged keyboard\'s interface is bound to hid', hot_keyboard is not None))
    monitor('device_del hotkbd')
    collect(6)
    text, ok = run('devquery', 'KEYBOARD2')
    checks.append(('and removed when unplugged', hot_keyboard is not None and
                   re.search(r'^ *' + str(hot_keyboard[1]) + r' \S+ USB HID boot keyboard: removed', text, re.M)
                   is not None))
    collect(40)
    text, ok = run('cat /tmp/events.log', 'EVENTS')
    if disk_interface is not None:
        node = str(disk_interface[1])
        checks.append(('the waiting open was told the disk interface was added',
                       re.search(r'node ' + node + r' added', text) is not None))
        checks.append(('bound to usb-storage', re.search(r'node ' + node + r' bound, started, usb-storage', text)
                       is not None))
        checks.append(('and removed', re.search(r'node ' + node + r' removed, removed', text) is not None))
    else:
        checks.append(('the waiting open was told of the disk', False))
if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = False
for name, passed in checks:
    print('[usb-nodes] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[usb-nodes] serial log in ' + os.path.join(work, 'serial.log'))
    print('USB NODES TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('USB NODES TEST PASSED')
