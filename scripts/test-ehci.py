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
EHCI test (docs/architecture/driver-framework-status.md, "The USB core
and EHCI"): boots q35 with QEMU's usb-ehci holding a keyboard, a tablet
(both high speed) and a USB disk, and ICH9's EHCI with three UHCI
companions holding a mouse (QEMU's HID devices are high speed) and a
hub (full speed only), and checks through the serial
shell:

- both controllers started by the ehci driver, its start line each
  (the ICH9 one with its companions);
- the keyboard's and tablet's interfaces bound to hid, the disk's to
  usb-storage, every device high speed, and the disk's /dev entry;
- the mouse bound to hid; the full speed hub handed to the companion
  controller (PORT_OWNER),
  not driven here (no UHCI driver: the class survey's decision);
- a USB disk plugged in through QEMU's monitor gets nodes and a disk,
  which go when it is unplugged; a keyboard likewise (its interrupt
  endpoint scheduled in the periodic tree);
- suspend to idle with the EHCI devices (ehci_bus_suspend, ehci_suspend,
  then ehci_resume and ehci_bus_resume with the power kept): it wakes,
  remote wakeup was armed on the devices that have it, nothing was taken
  away, the USB disk is still there and a keyboard plugged in after is
  set up;
- runtime power (devices power ... idle on): the tablet autosuspends
  (its root port suspended), moving it (QMP) is its remote wakeup
  (PORT_RESUME seen by the port watcher), and with the keyboard and disk
  allowed too the controller suspends (bus suspend with every port
  suspended), comes back when idle power-down is forbidden again, and
  sets up a plugged keyboard after. QEMU's EHCI has no PME, so a remote
  wakeup or a plug while the controller itself is suspended is not
  tested.

    test-ehci.py <esp-directory> <system-disk-image>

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

work = os.path.join(build_directory, 'ehci-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root ' +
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
    # An EHCI controller without companions: high speed devices only.
    '-device', 'usb-ehci,id=ehci',
    '-device', 'usb-kbd,bus=ehci.0',
    '-device', 'usb-tablet,bus=ehci.0',
    '-drive', 'if=none,id=bootdisk,format=raw,file=' + os.path.join(work, 'boot.img'),
    '-device', 'usb-storage,bus=ehci.0,drive=bootdisk',
    # ICH9's EHCI with its three UHCI companions: a mouse (high speed)
    # stays, the hub (QEMU's is full speed only) goes to a companion.
    '-device', 'ich9-usb-ehci1,id=ich,addr=1d.7,multifunction=on',
    '-device', 'ich9-usb-uhci1,masterbus=ich.0,firstport=0,addr=1d.0,multifunction=on',
    '-device', 'ich9-usb-uhci2,masterbus=ich.0,firstport=2,addr=1d.1',
    '-device', 'ich9-usb-uhci3,masterbus=ich.0,firstport=4,addr=1d.2',
    '-device', 'usb-hub,bus=ich.0,port=1',
    '-device', 'usb-mouse,bus=ich.0,port=2',
    '-drive', 'if=none,id=hot,format=raw,file=' + os.path.join(work, 'hot.img'),
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-qmp', 'unix:' + os.path.join(work, 'qmp.socket') + ',server=on,wait=off',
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


def move_tablet():
    """Moves QEMU's usb-tablet (QMP input-send-event): its remote wakeup."""
    import json
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.settimeout(5)
    try:
        connection.connect(os.path.join(work, 'qmp.socket'))
        reader = connection.makefile('r')
        reader.readline()
        connection.sendall(b'{"execute": "qmp_capabilities"}\n')
        reader.readline()
        for value in (8000, 16000, 24000):
            # The tablet is the only absolute pointer: it takes the events.
            event = {'execute': 'input-send-event',
                     'arguments': {'events': [{'type': 'abs', 'data': {'axis': 'x', 'value': value}},
                                              {'type': 'abs', 'data': {'axis': 'y', 'value': value}}]}}
            connection.sendall((json.dumps(event) + '\n').encode())
            reader.readline()
            time.sleep(0.3)
        return True
    except OSError:
        return False
    finally:
        connection.close()


def listed_location(pattern):
    for line in listed:
        if re.search(pattern, line):
            return line.split(' ')[0]
    return None


def connected_to(node_id):
    text, ok = run('devices show ' + node_id, 'PARENT' + str(len(received)))
    found = re.search(r'Connected to: [^\r\n]*\[([^\]\r\n]+)\]', text)
    return found.group(1) if found else None


def power_line(node_id):
    text, ok = run('devices show ' + node_id, 'POWER' + str(len(received)))
    for line in text.splitlines():
        if 'power.runtime:' in line:
            return line.strip()
    return ''


def wait_power(node_id, word, seconds):
    end = time.time() + seconds
    line = ''
    while time.time() < end:
        line = power_line(node_id)
        if word in line:
            return True, line
        collect(1)
    return False, line


def count_disks():
    text, ok = run('ls /dev | grep -c "^disk[0-9]*$"', 'COUNT' + str(len(received)))
    found = re.search(r'^(\d+)\s*$', text, re.M)
    return int(found.group(1)) if found else None


checks = []
shell = serial_in is not None and wait_for('fpos:/$ ', 150)
checks.append(('the shell runs', shell))
log = received.decode('utf-8', 'replace')
starts = re.findall(r'\[ehci\] Controller (\d+) \(8086:([0-9A-F]{4})\): USB 2\.0 started, EHCI 1\.00, (\d+) ports([^\r\n]*)', log)
checks.append(('two EHCI controllers started', len(starts) == 2))
checks.append(('the ICH9 one with its three companion controllers',
               any(found[1] == '293A' and ' 3 companion controllers' in found[3] for found in starts)))
usb_lines = re.findall(r'\[devices\] (\d+-[\d.]+(?::\d+\.\d+)?) ([0-9A-F]{4}:[0-9A-F]{4}) ([^\r\n]*)', log)
listed = [' '.join(line) for line in usb_lines]


def listed_has(pattern):
    return any(re.search(pattern, line) for line in listed)


checks.append(('the keyboard interface bound to hid', listed_has(r':1\.0 0627:0001 USB HID boot keyboard: started, hid')))
checks.append(('and the tablet\'s', listed_has(r':1\.0 0627:0001 USB HID: started, hid')))
checks.append(('and the disk\'s to usb-storage', listed_has(r':1\.0 \S+ USB mass storage: started, usb-storage')))
setups = re.findall(r'\[usb\] Port \d+-\d+: device ([0-9A-F]{4}:[0-9A-F]{4}), (\w+) speed', log)
checks.append(('the mouse behind ICH9\'s EHCI bound to hid',
               listed_has(r'^2-2:1\.0 0627:0001 USB HID boot mouse: started, hid')))
checks.append(('four devices set up, all high speed',
               len(setups) >= 4 and all(speed == 'high' for device, speed in setups)))
checks.append(('the full speed hub handed to the companion controller',
               re.search(r'a low or full speed device, handed to the companion controller', log) is not None))
checks.append(('no device failed to set up', 'could not be set up' not in log and 'setting up the device failed' not in log))
if shell:
    disks_before = count_disks()
    checks.append(('the USB disk is a disk', disks_before is not None and disks_before >= 1))
    answer = monitor('device_add usb-storage,bus=ehci.0,drive=hot,id=hotdisk')
    checks.append(('QEMU added a USB disk', 'Error' not in answer))
    collect(8)
    disks_plugged = count_disks()
    checks.append(('the plugged disk is there', disks_before is not None and disks_plugged == disks_before + 1))
    answer = monitor('device_del hotdisk')
    checks.append(('QEMU took the USB disk away', 'Error' not in answer))
    collect(6)
    checks.append(('and it is gone', count_disks() == disks_before))
    start = len(received)
    answer = monitor('device_add usb-kbd,bus=ehci.0,id=hotkbd')
    checks.append(('QEMU added a keyboard', 'Error' not in answer))
    collect(6)
    text = received[start:].decode('utf-8', 'replace')
    checks.append(('the plugged keyboard set up at high speed', re.search(r'device 0627:0001, high speed', text) is not None))
    monitor('device_del hotkbd')
    collect(6)
    text = received[start:].decode('utf-8', 'replace')
    checks.append(('and taken away when unplugged', 'device unplugged' in text))

    # Suspend to idle with the EHCI devices.
    start = len(received)
    type_line('suspend --idle --wake-after-ms 1500; echo IDLE"-$?"')
    woke = wait_for('IDLE-0', 120, start)
    collect(2)
    after = received[start:].decode('utf-8', 'replace')
    checks.append(('suspend to idle woke with the EHCI devices', woke and 'woke from suspend to idle after' in after))
    checks.append(('remote wakeup armed on the devices that have it before',
                   'devices may wake the machine (remote wakeup)' in after))
    checks.append(('no device taken away by the sleep', 'taken away' not in after and 'lost its state' not in after))
    checks.append(('the USB disk still a disk after waking', count_disks() == disks_before))
    start = len(received)
    monitor('device_add usb-kbd,bus=ehci.0,id=hotkbd2')
    collect(6)
    text = received[start:].decode('utf-8', 'replace')
    checks.append(('a keyboard plugged in after waking set up at high speed',
                   re.search(r'device 0627:0001, high speed', text) is not None))
    monitor('device_del hotkbd2')
    collect(5)

    # Runtime power.
    tablet_interface = listed_location(r':1\.0 0627:0001 USB HID: started, hid')
    keyboard_interface = listed_location(r':1\.0 0627:0001 USB HID boot keyboard: started, hid')
    disk_interface = listed_location(r':1\.0 \S+ USB mass storage: started, usb-storage')
    if tablet_interface and keyboard_interface and disk_interface:
        tablet = 'usb/' + tablet_interface.split(':')[0]
        keyboard = 'usb/' + keyboard_interface.split(':')[0]
        disk = 'usb/' + disk_interface.split(':')[0]
        controller = connected_to(tablet)
        steps = 0
        while controller is not None and not controller.startswith('pci/') and steps < 3:
            controller = connected_to(controller)
            steps += 1
        run('devices power %s idle on' % tablet, 'TABLETAUTO')
        suspended, line = wait_power(tablet, 'suspended', 20)
        print('[ehci] tablet: ' + line)
        checks.append(('the idle tablet autosuspends (its root port suspended)', suspended))
        start = len(received)
        moved = move_tablet()
        woke = wait_for(': remote wakeup', 15, start)
        checks.append(('moving it is its remote wakeup (PORT_RESUME)', moved and woke))
        resumed = 'did not come back' not in received[start:].decode('utf-8', 'replace')
        suspended, line = wait_power(tablet, 'suspended', 20)
        checks.append(('it resumed and suspends again after', woke and resumed and suspended))
        if controller is not None:
            run('devices power %s idle on' % keyboard, 'KEYBOARDAUTO')
            run('devices power %s idle on' % disk, 'DISKAUTO')
            run('devices power %s idle on' % controller, 'CONTROLLERAUTO')
            # Linux keeps a controller whose function cannot wake at
            # runtime (no PME: QEMU's) up; one that can suspends.
            held = 'kept up at runtime: its function cannot wake' in log
            suspended, line = wait_power(controller, 'suspended', 8 if held else 30)
            print('[ehci] controller: ' + line)
            checks.append(('with every device down the controller suspends, or is kept up without PME',
                           suspended != held and (suspended or 'active' in line)))
            start = len(received)
            run('devices power %s idle off' % controller, 'CONTROLLERON')
            active, line = wait_power(controller, 'active', 15)
            checks.append(('and resumes when idle power-down is forbidden', active))
            text = received[start:].decode('utf-8', 'replace')
            checks.append(('its state kept (no set up afresh)', 'lost its state' not in text))
            start = len(received)
            monitor('device_add usb-kbd,bus=ehci.0,id=hotkbd3')
            collect(8)
            text = received[start:].decode('utf-8', 'replace')
            checks.append(('a keyboard plugged in after its resume set up',
                           re.search(r'device 0627:0001, high speed', text) is not None))
        else:
            checks.append(('the tablet\'s controller found', False))
    else:
        checks.append(('the tablet, keyboard and disk listed', False))
    checks.append(('no kernel panic', b'KERNEL PANIC' not in received))
if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = False
for name, passed in checks:
    print('[ehci] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[ehci] serial log in ' + os.path.join(work, 'serial.log'))
    print('EHCI TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('EHCI TEST PASSED')
