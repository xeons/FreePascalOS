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
Device manager test (docs/architecture/device-nodes.md): boots q35 with
an AHCI system disk, an e1000, an RTL8139 left to driver.disable=rtl8139
and an empty hot plug capable PCI Express root port, and checks through
the serial shell and the devices command:

- the [devices] list in the log names the AHCI and e1000 drivers and
  shows the RTL8139 disabled with its driver named;
- devices tree (the RTL8139 [off] with DEVICE-DISABLED/DRIVER-DISABLED
  and its reason), drivers (rtl8139 disabled), show (the AHCI class rule
  won; its BARs; the RTL8139's status and code), why, problems, info and
  timeline;
- an NVMe drive added to the root port through QEMU's monitor
  (device_add) is found by devices rescan, gets a node and the nvme
  driver, and devices events, following the event stream, prints the
  node added and the driver bound;
- the drive taken away again (device_del presses the slot's attention
  button): devices rescan stops the nvme driver before the slot is
  powered off, the disk's transfers fail from then (it stays, as for an
  unbind: block devices are not taken away), and the ledger finds
  nothing left.

QEMU's ACPI hot plug of bridges is turned off, so the root port's own
PCI Express slot is the one the kernel scans.

    test-device-nodes.py <esp-directory> <system-disk-image>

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

work = os.path.join(build_directory, 'device-nodes-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root driver.disable=rtl8139 ' +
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
    '-global', 'ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-drive', 'if=none,id=hot,format=raw,file=' + os.path.join(work, 'hot.img'),
    '-netdev', 'user,id=net0', '-device', 'e1000,netdev=net0',
    '-netdev', 'user,id=net1', '-device', 'rtl8139,netdev=net1',
    '-device', 'pcie-root-port,id=hotport,chassis=1,slot=1',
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


checks = []
shell = serial_in is not None and wait_for('fpos:/$ ', 150)
checks.append(('the shell runs', shell))
log = received.decode('utf-8', 'replace')
checks.append(('the [devices] list has the AHCI controller started',
               re.search(r'\[devices\] \S+ 8086:2922 [^\n]*: started, ahci', log) is not None))
checks.append(('and the e1000', re.search(r'\[devices\] \S+ 8086:100E [^\n]*: started, e1000', log) is not None))
checks.append(('and the RTL8139 disabled with its driver named',
               re.search(r'\[devices\] \S+ 10EC:8139 [^\n]*: disabled \([^\n]*driver\.disable=rtl8139', log) is not None))
if shell:
    text, ok = run('devices tree', 'TREE')
    checks.append(('devices tree shows the tree from the root, node 1', ok and '[system] #1' in text))
    checks.append(('with the RTL8139 disabled, its status code and reason',
                   re.search(r'\[off\][^\n]*DEVICE-DISABLED/DRIVER-DISABLED: [^\n]*rtl8139', text) is not None))
    checks.append(('and the root port started by the bridge driver', 'driver pci-bridge' in text))
    ahci = re.search(r'\[(pci/[0-9a-f:.]+)\] #\d+  driver ahci', text)
    text, ok = run('devices drivers', 'DRIVERS')
    checks.append(('the drivers list has rtl8139 disabled',
                   ok and re.search(r'rtl8139\s+pci\s+\d+ rules\s+\d+ devices\s+disabled', text) is not None))
    checks.append(('and ahci with one device', re.search(r'ahci\s+pci\s+\d+ rules\s+1 devices', text) is not None))
    if ahci is not None:
        text, ok = run('devices show ' + ahci.group(1), 'SHOW')
        checks.append(('the AHCI node says its class rule won',
                       ok and re.search(r'won\s+ahci by pci:c010601 \(class\)', text) is not None))
        checks.append(('and has its registers BAR', re.search(r'Memory: [^\n]*BAR 5', text) is not None))
    else:
        checks.append(('the AHCI node is in the tree', False))
    text, ok = run('devices show 10ec:8139', 'SHOWRTL')
    checks.append(('devices show: the RTL8139 disabled with its reason',
                   ok and re.search(r'Status:\s+\[off\] Disabled: [^\n]*rtl8139', text) is not None and
                   'Code:        DEVICE-DISABLED/DRIVER-DISABLED' in text))
    text, ok = run('devices why 10ec:8139', 'WHY')
    checks.append(('devices why: its driver is disabled',
                   ok and 'Disabled: its driver is disabled (driver.disable=rtl8139)' in text and
                   re.search(r'disabled\s+rtl8139 by', text) is not None))
    text, ok = run('devices problems', 'PROBLEMS')
    checks.append(('devices problems lists the RTL8139', ok and 'DEVICE-DISABLED/DRIVER-DISABLED' in text))
    text, ok = run('devices info', 'INFO')
    generation = re.search(r'generation (\d+)', text)
    checks.append(('devices info answers', ok and generation is not None))
    text, ok = run('devices timeline', 'TIMELINE')
    checks.append(('devices timeline has the boot\'s bindings', ok and re.search(r'bound ahci', text) is not None))
    text, ok = run('ls /dev | grep -c "^disk[0-9]*$"', 'COUNT')
    disks_before = re.search(r'^(\d+)\s*$', text, re.M)
    # The event stream followed, then the drive plugged in and the
    # ports scanned again.
    type_line('devices events -t 40 > /tmp/events.log &')
    collect(3)
    answer = monitor('device_add nvme,id=hotnvme,bus=hotport,serial=hotplug1,drive=hot')
    checks.append(('QEMU added the NVMe drive', 'Error' not in answer))
    collect(2)
    text, ok = run('devices rescan', 'RESCAN', 60)
    checks.append(('devices rescan found it', ok and re.search(r'rescanned: [1-9]\d* functions arrived', text) is not None))
    text, ok = run('devices tree', 'AFTER')
    checks.append(('the NVMe controller has a node with the nvme driver',
                   re.search(r'\[ok\][^\n]*\] #\d+  driver nvme', text) is not None))
    text, ok = run('ls /dev | grep -c "^disk[0-9]*$"', 'COUNT2')
    disks_after = re.search(r'^(\d+)\s*$', text, re.M)
    checks.append(('and its disk is there', disks_before is not None and disks_after is not None and
                   int(disks_after.group(1)) == int(disks_before.group(1)) + 1))
    collect(40)
    text, ok = run('cat /tmp/events.log', 'EVENTS')
    checks.append(('devices events was told a node was added', re.search(r'#\d+\s+pci/\S+\s+added', text) is not None))
    checks.append(('and that the nvme driver was bound', re.search(r'pci/\S+\s+bound nvme, started', text) is not None))
    text, ok = run('devices info', 'INFO2')
    later = re.search(r'generation (\d+)', text)
    checks.append(('the generation went up', generation is not None and later is not None and
                   int(later.group(1)) > int(generation.group(1))))
    # Taken away: QEMU presses the attention button and waits for the
    # slot's power to go off.
    removal_start = len(received)
    answer = monitor('device_del hotnvme')
    checks.append(('QEMU asked for the NVMe drive back', 'Error' not in answer))
    collect(2)
    text, ok = run('devices rescan', 'RESCAN2', 60)
    collect(3)
    collect(5)
    removal = received[removal_start:].decode('utf-8', 'replace')
    checks.append(('the attention button stopped what is below the slot',
                   'hot plug: the attention button' in removal and
                   'its hardware went away: it and what depends on it stop' in removal))
    checks.append(('and its disk fails its transfers from then',
                   re.search(r'disk\d+: its driver is gone', removal) is not None))
    checks.append(('the ledger finds nothing left of the nvme driver',
                   re.search(r'\(nvme\): left after', removal) is None))
if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = False
for name, passed in checks:
    print('[device-nodes] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[device-nodes] serial log in ' + os.path.join(work, 'serial.log'))
    print('DEVICE NODES TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('DEVICE NODES TEST PASSED')
