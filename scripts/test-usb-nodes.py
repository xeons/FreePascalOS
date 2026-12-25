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
behind it, and checks through the serial shell and the devices command:

- the [devices] list's USB part: the keyboard's and tablet's interfaces
  bound to hid, the disk's to usb-storage, the hub's to hub and the
  mouse behind it to hid, the devices to the generic driver usb, the
  audio control interface disabled with its driver named;
- the tree: the devices below the xHCI function's node, the interfaces
  below their device, the mouse below the hub;
- a keyboard interface's binding: hid won by its interface class rule,
  the generic fallback (usb:ic03, Linux's hid-generic); the game pad
  driver's HID rule (usb:ic03isc00, no boot interface) is no candidate
  of a boot keyboard;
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


def node_line(text, node_id):
    """The devices tree line of node_id ("usb/1-1:1.0"): its indentation,
    the device manager's number and the line; None if it is not there."""
    found = re.search(r'^( *)\S.*\[' + re.escape(node_id) + r'\] #(\d+)([^\r\n]*)', text, re.M)
    if found is None:
        return None
    return len(found.group(1)), int(found.group(2)), found.group(0)


def listed_location(pattern):
    """The location of the [devices] line matching pattern."""
    for location, ids, rest in usb_lines:
        if re.search(pattern, location + ' ' + ids + ' ' + rest):
            return location
    return None


def connected_to(node_id):
    """The node devices show says node_id is connected to."""
    text, ok = run('devices show ' + node_id, 'PARENT' + str(len(received)))
    found = re.search(r'Connected to: [^\r\n]*\[([^\]\r\n]+)\]', text)
    return found.group(1) if found else None


def is_below(node_id, ancestor_id):
    """node_id is connected to ancestor_id, directly or through a root hub."""
    parent = connected_to(node_id)
    steps = 0
    while parent is not None and steps < 3:
        if parent == ancestor_id:
            return True
        parent = connected_to(parent)
        steps += 1
    return False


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
    text, ok = run('devices tree', 'TREE')
    nodes_before = set(int(found) for found in re.findall(r'\] #(\d+)', text))
    controller = re.search(r'\[(pci/[0-9a-f:.]+)\] #\d+  driver xhci', text)
    keyboard_location = listed_location(r':1\.0 0627:0001 USB HID boot keyboard: started, hid')
    keyboard_interface = node_line(text, 'usb/' + keyboard_location) if keyboard_location else None
    keyboard_device = keyboard_location.split(':')[0] if keyboard_location else None
    keyboard = node_line(text, 'usb/' + keyboard_device) if keyboard_device else None
    hub_location = listed_location(r'^\d+-\d+ \S+ USB hub: started, usb$')
    mouse_location = listed_location(r'^\d+-\d+\.1 0627:0001 USB device: started, usb')
    checks.append(('devices tree shows the xHCI controller with its driver', ok and controller is not None))
    checks.append(('and the keyboard and its interface, bound to usb and hid',
                   keyboard is not None and 'driver usb' in keyboard[2] and
                   keyboard_interface is not None and 'driver hid' in keyboard_interface[2]))
    checks.append(('the keyboard below the xHCI function', controller is not None and keyboard_device is not None and
                   is_below('usb/' + keyboard_device, controller.group(1))))
    checks.append(('its interface below the keyboard', keyboard_location is not None and
                   connected_to('usb/' + keyboard_location) == 'usb/' + keyboard_device))
    checks.append(('and the mouse below the hub', hub_location is not None and mouse_location is not None and
                   mouse_location.startswith(hub_location + '.') and
                   connected_to('usb/' + mouse_location) == 'usb/' + hub_location))
    if keyboard_location is not None:
        text, ok = run('devices show usb/' + keyboard_location, 'SHOW')
        checks.append(('the keyboard interface was bound to hid by its fallback rule',
                       ok and 'hid was chosen by its rule usb:ic03 (fallback)' in text))
        checks.append(('the game pad driver is no candidate of a boot keyboard',
                       ok and re.search(r'\bgamepad by usb:', text) is None))
        checks.append(('its identifiers name the interface class', 'usb:ic03isc01ip01' in text))
        checks.append(('and its vendor and product', '0627:0001' in text))
        checks.append(('and its properties the interface', 'usb.interface-class: 3' in text))
    else:
        checks.append(('the keyboard interface is in the [devices] list', False))
    text, ok = run('devices drivers', 'DRIVERS')
    checks.append(('the drivers list has audio disabled',
                   ok and re.search(r'^audio\s+usb\s+\d+ rules\s+\d+ devices\s+disabled', text, re.M) is not None))
    checks.append(('and usb-storage with one device',
                   re.search(r'^usb-storage\s+usb\s+\d+ rules\s+1 devices', text, re.M) is not None))
    text, ok = run('devices driver gamepad-vendor', 'GAMEPAD')
    checks.append(('the vendor game pad driver\'s rules are xpad\'s', ok and 'usb:v045EicFFisc5Dip01 (class)' in text))
    disks_before = count_disks()

    def new_node(text, pattern):
        """The node id and number of a tree line matching pattern (a part
        of its line after the number) of a node that was not there at
        first."""
        for found in re.finditer(r'\[(usb/[^\]]+)\] #(\d+)([^\r\n]*)', text):
            if int(found.group(2)) not in nodes_before and re.search(pattern, found.group(3)):
                return found.group(1), int(found.group(2)), found.group(0)
        return None

    def gone(text, node):
        """The node is shown not connected, or not at all."""
        if node is None:
            return False
        found = re.search(r'^ *(\S+)[^\r\n]*\] #' + str(node[1]) + r'\b', text, re.M)
        return found is None or found.group(1) == '[gone]'

    # The disk plugged in and out, with the event stream followed.
    type_line('devices events -t 60 > /tmp/events.log &')
    collect(2)
    answer = monitor('device_add usb-storage,bus=xhci.0,drive=hot,id=hotdisk')
    checks.append(('QEMU added the USB disk', 'Error' not in answer))
    collect(8)
    text, ok = run('devices tree', 'PLUGGED')
    disk_device = new_node(text, r'driver usb$')
    disk_interface = new_node(text, r'driver usb-storage')
    checks.append(('the plugged disk has a node bound to usb', disk_device is not None))
    checks.append(('and its interface one bound to usb-storage', disk_interface is not None))
    disks_plugged = count_disks()
    checks.append(('and its disk is there', disks_before is not None and disks_plugged == disks_before + 1))
    answer = monitor('device_del hotdisk')
    checks.append(('QEMU took the USB disk away', 'Error' not in answer))
    collect(6)
    text, ok = run('devices tree', 'UNPLUGGED')
    checks.append(('its nodes are removed', gone(text, disk_device) and gone(text, disk_interface)))
    checks.append(('and its disk is gone', count_disks() == disks_before))
    text, ok = run('devices drivers', 'DRIVERS2')
    checks.append(('usb-storage has one device again',
                   re.search(r'^usb-storage\s+usb\s+\d+ rules\s+1 devices', text, re.M) is not None))

    # A keyboard likewise.
    answer = monitor('device_add usb-kbd,bus=xhci.0,id=hotkbd')
    checks.append(('QEMU added a keyboard', 'Error' not in answer))
    collect(6)
    text, ok = run('devices tree', 'KEYBOARD')
    hot_keyboard = new_node(text, r'driver hid')
    checks.append(('the plugged keyboard\'s interface is bound to hid', hot_keyboard is not None))
    monitor('device_del hotkbd')
    collect(6)
    text, ok = run('devices tree', 'KEYBOARD2')
    checks.append(('and removed when unplugged', gone(text, hot_keyboard)))
    collect(40)
    text, ok = run('cat /tmp/events.log', 'EVENTS')
    if disk_interface is not None:
        name = '(?:' + re.escape(disk_interface[0]) + '|node ' + str(disk_interface[1]) + ')'
        checks.append(('the event stream told the disk interface was added',
                       re.search(name + r'\s+added', text) is not None))
        checks.append(('bound to usb-storage', re.search(name + r'\s+bound usb-storage, started', text) is not None))
        checks.append(('and removed', re.search(name + r'\s+removed', text) is not None))
    else:
        checks.append(('the event stream told of the disk', False))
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
