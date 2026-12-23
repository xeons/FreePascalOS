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
The resource ledger on USB unplug (docs/architecture/resource-ledger.md):
boots q35 with QEMU's xHCI and a hub, every driver in checking mode
(driver.check=all), and plugs and unplugs through QEMU's monitor, each
CYCLES times: a keyboard, a mouse, a tablet, a USB disk, a USB audio
device, a mouse behind the hub, and a second hub with a keyboard behind
it (the hub taken away with the keyboard on it). After each unplug the
ledger's check of every removed node must say nothing was left, and no
checking mode check may fail. Also checks that devices show prints a
live node's ledger (its driver's resources by kind, the entries for
root) and devices drivers marks drivers in checking mode.

    test-usb-ledger.py <esp-directory> <system-disk-image>

CYCLES (default 2) in the environment sets the cycles. Exits with 0
when every check passed.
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
cycles = int(os.environ.get('CYCLES', '2'))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'usb-ledger-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root driver.check=all ' +
                   os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
with open(os.path.join(work, 'hot.img'), 'wb') as image:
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
    '-device', 'usb-hub,bus=xhci.0,port=8',
    '-audiodev', 'none,id=sound0',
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
    """Runs command in the shell; the text it printed."""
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


def log_since(start):
    return received[start:].decode('utf-8', 'replace')


# What each plug in brings: (name, the devices to add, what to delete,
# how many nodes its removal removes at least).
plugs = [
    ('keyboard', ['usb-kbd,bus=xhci.0,id=hot1'], ['hot1'], 2),
    ('mouse', ['usb-mouse,bus=xhci.0,id=hot1'], ['hot1'], 2),
    ('tablet', ['usb-tablet,bus=xhci.0,id=hot1'], ['hot1'], 2),
    ('USB disk', ['usb-storage,bus=xhci.0,drive=DRIVE,id=hot1'], ['hot1'], 2),
    ('USB audio device', ['usb-audio,bus=xhci.0,audiodev=sound0,id=hot1'], ['hot1'], 3),
    ('mouse behind the hub', ['usb-mouse,bus=xhci.0,port=8.1,id=hot1'], ['hot1'], 2),
    ('hub with a keyboard', ['usb-hub,bus=xhci.0,port=7,id=hot1', 'usb-kbd,bus=xhci.0,port=7.1,id=hot2'],
     ['hot1'], 4),
]

checks = []
shell = serial_in is not None and wait_for('fpos:/$ ', 150)
checks.append(('the shell runs', shell))
checks.append(('the ledger runs in checking mode', 'CHECK FAILED' not in log_since(0)))
if shell:
    text, ok = run('devices drivers', 'DRIVERS')
    checks.append(('devices drivers marks drivers in checking mode',
                   ok and re.search(r'^hid\s+usb\s+.*checked \(driver\.check=\)', text, re.M) is not None))
    text, ok = run('devices tree', 'TREE')
    controller = re.search(r'\[(pci/[0-9a-f:.]+)\] #\d+  driver xhci', text)
    if controller is not None:
        text, ok = run('devices show ' + controller.group(1), 'SHOW')
        checks.append(('devices show prints the xHCI controller\'s ledger', ok and 'Resources held' in text))
        checks.append(('its memory, DMA buffers and interrupt by kind',
                       re.search(r'^\s+memory\s+\d+', text, re.M) is not None and
                       re.search(r'^\s+dma-buffer\s+\d+', text, re.M) is not None and
                       re.search(r'^\s+interrupt\s+\d+', text, re.M) is not None))
        checks.append(('and for root each one with where it was taken',
                       re.search(r'dma-buffer\s+[0-9A-F]+ \d+ KiB\s+at Drivers\.Xhci', text) is not None))
    else:
        checks.append(('the xHCI controller is in the tree', False))
    for cycle in range(cycles):
        for name, adds, deletes, removed in plugs:
            start = len(received)
            # A USB disk's drive goes with it when it is unplugged: each
            # plug has a drive of its own.
            drive = 'hot' + str(cycle)
            if any('DRIVE' in device for device in adds):
                monitor('drive_add 0 if=none,id=' + drive + ',format=raw,file=' + os.path.join(work, 'hot.img'))
            added = all('Error' not in monitor('device_add ' + device.replace('DRIVE', drive)) for device in adds)
            collect(5)
            for device in deletes:
                monitor('device_del ' + device)
            collect(5)
            log = log_since(start)
            clean = len(re.findall(r'\[ledger\] [^\r\n]*: nothing left after its removal', log))
            leaks = re.findall(r'\[ledger\] [^\r\n]*left after its removal: [^\r\n]*', log)
            failures = re.findall(r'\[ledger\] [^\r\n]*CHECK FAILED[^\r\n]*', log)
            label = name + ' (cycle ' + str(cycle + 1) + ')'
            checks.append(('QEMU added and removed the ' + label, added))
            checks.append(('the ledger checked its ' + str(removed) + ' nodes: nothing left',
                           clean >= removed and not leaks))
            for leak in leaks[:4]:
                print('[usb-ledger] ' + leak)
            checks.append(('no check failed', not failures))
            for failure in failures[:4]:
                print('[usb-ledger] ' + failure)
if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = False
for name, passed in checks:
    print('[usb-ledger] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[usb-ledger] serial log in ' + os.path.join(work, 'serial.log'))
    print('USB LEDGER TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('USB LEDGER TEST PASSED')
