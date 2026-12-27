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
virtio-console in QEMU (docs/architecture/driver-framework-status.md,
"virtio devices"). Two machines:

  - q35 with virtio-serial-pci (multiport): a virtserialport named
    org.fpos.test.port1 and a virtconsole, each on a Unix socket the
    test connects to. Checks the ports' devices (/dev/vport0p1, the
    console /dev/hvc0), the port's name from PORT_NAME, data both ways
    on the port and out of the console, a read ending (cat returns)
    when the host side closes, and a restart of the device's node with
    the ports back;
  - microvm with virtio-serial-device,max_ports=1 behind virtio-mmio:
    no multiport, so port 0 is the console (/dev/hvc0), and what the
    guest writes there reaches the host.

    test-virtio-console.py <esp-directory> <system-disk-image>

Prints "VIRTIO CONSOLE TEST PASSED" and exits with 0 when every check
passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work_root = os.path.abspath(os.path.join(build_directory, 'virtio-console-test'))
shutil.rmtree(work_root, ignore_errors=True)
os.makedirs(work_root)
all_checks = []
failed_logs = []


def prepare(name):
    work = os.path.join(work_root, name)
    os.makedirs(work)
    esp = os.path.join(work, 'esp')
    shutil.copytree(esp_directory, esp)
    write_options(esp, 'mode=text autologin=root\n')
    esp_image = os.path.join(work, 'esp.img')
    subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
                   stdout=subprocess.DEVNULL)
    system_image = os.path.join(work, 'system.img')
    shutil.copy(system_disk, system_image)
    return work, esp_image, system_image


def connect(path):
    for _ in range(100):
        try:
            connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            connection.connect(path)
            connection.settimeout(0.2)
            return connection
        except OSError:
            time.sleep(0.1)
    return None


def receive(connection, machine, wanted, seconds=15):
    got = b''
    deadline = time.time() + seconds
    while time.time() < deadline and wanted not in got:
        machine.collect(0.2)
        try:
            data = connection.recv(4096)
            if data:
                got += data
        except socket.timeout:
            pass
    return got


def finish(machine, images):
    machine.power_off()
    machine.save_log()
    all_checks.extend(machine.checks)
    if not all(passed for _, passed in machine.checks):
        failed_logs.append(machine.serial_log)
    for image in images:
        os.remove(image)


# --- q35, virtio-serial-pci with a port and a console ------------------------------------
work, esp_image, system_image = prepare('pci')
port_path = os.path.relpath(os.path.join(work, 'port1.sock'))
console_path = os.path.relpath(os.path.join(work, 'console.sock'))
machine = SerialMachine(work, 'VIRTIO CONSOLE', [
    '-drive', 'format=raw,file=' + esp_image, '-drive', 'format=raw,file=' + system_image,
    '-device', 'virtio-serial-pci,id=serial0',
    '-chardev', 'socket,id=console0,path=' + console_path + ',server=on,wait=off',
    '-device', 'virtconsole,chardev=console0,bus=serial0.0,nr=0',
    '-chardev', 'socket,id=port1,path=' + port_path + ',server=on,wait=off',
    '-device', 'virtserialport,chardev=port1,bus=serial0.0,nr=1,name=org.fpos.test.port1'], memory='1G')


def check(what, condition, detail=''):
    machine.check('pci: ' + what, condition, detail)


machine.wait_for_shell()
port = connect(port_path)
console = connect(console_path)
log = bytes(machine.received).decode(errors='replace').replace('\r', '')
check('the device is multiport', re.search(r'\[virtio-console\] [^\n]*: multiport, up to \d+ ports', log), log[-3000:])
check('port 1 is named org.fpos.test.port1', 'port 1 is named org.fpos.test.port1' in log, log[-3000:])
check('port 0 is the console /dev/hvc0', 'port 0 is the console /dev/hvc0' in log, log[-3000:])
listing = machine.shell('ls /dev', 'LISTED')
check('/dev/vport0p1 and /dev/hvc0', 'vport0p1' in listing and 'hvc0' in listing, listing)
check('the host connected to both sockets', port is not None and console is not None)
if port is not None:
    machine.shell('echo guest-to-host > /dev/vport0p1', 'SENT')
    got = receive(port, machine, b'guest-to-host')
    check('the guest\'s write reached the host', b'guest-to-host\n' in got, repr(got))
    start = len(machine.received)
    machine.type_text(b'head -c 13 /dev/vport0p1; d=DONE; echo READ $d\r')
    machine.collect(2)
    port.sendall(b'host-to-guest')
    machine.wait_for('READ DONE', 20, start)
    text = bytes(machine.received[start:]).decode(errors='replace')
    check('the host\'s bytes were read on the port', 'host-to-guest' in text.split('head -c')[-1], text)
    start = len(machine.received)
    machine.type_text(b'cat /dev/vport0p1; d=DONE; echo ENDED $d\r')
    machine.collect(2)
    port.sendall(b'last-words\n')
    machine.collect(1)
    port.close()
    ended = machine.wait_for('ENDED DONE', 20, start)
    text = bytes(machine.received[start:]).decode(errors='replace')
    check('a read ends when the host side closes', ended and 'last-words' in text, text)
if console is not None:
    machine.shell('echo on-the-console > /dev/hvc0', 'CONSOLE')
    got = receive(console, machine, b'on-the-console')
    check('the console\'s output reached the host', b'on-the-console' in got, repr(got))
devices = machine.shell('devices', 'DEVICES')
node = re.search(r'\[(pci/[0-9a-f:.]+)\][^\n]*driver virtio-console', devices)
check('the device node is virtio-console\'s', node, devices)
if node:
    restarted = machine.shell('devices restart ' + node.group(1) + ' --yes', 'RESTARTED', seconds=60)
    machine.collect(2)
    listing = machine.shell('ls /dev', 'RELISTED')
    check('after a restart the ports are back', 'RESTARTED DONE 0' in restarted and 'vport1p1' in listing and
          'hvc1' in listing, restarted + listing)
check('nothing panicked', 'KERNEL PANIC' not in bytes(machine.received).decode(errors='replace'))
finish(machine, (esp_image, system_image))

# --- microvm, virtio-serial-device without multiport -------------------------------------
work, esp_image, system_image = prepare('mmio')
console_path = os.path.relpath(os.path.join(work, 'console.sock'))
machine = SerialMachine(work, 'VIRTIO CONSOLE', [
    '-drive', 'id=esp,if=none,format=raw,file=' + esp_image, '-device', 'virtio-blk-device,drive=esp',
    '-drive', 'id=system,if=none,format=raw,file=' + system_image, '-device', 'virtio-blk-device,drive=system',
    '-device', 'virtio-serial-device,max_ports=1,id=serial0',
    '-chardev', 'socket,id=console0,path=' + console_path + ',server=on,wait=off',
    '-device', 'virtconsole,chardev=console0,bus=serial0.0'],
    memory='1G', machine='microvm,acpi=on,rtc=on', firmware='/usr/share/edk2/x64/MICROVM.4m.fd')


def check(what, condition, detail=''):
    machine.check('mmio: ' + what, condition, detail)


machine.wait_for_shell()
console = connect(console_path)
log = bytes(machine.received).decode(errors='replace').replace('\r', '')
check('one console port, no multiport', ': one console port' in log, log[-3000:])
check('port 0 is the console /dev/hvc0', 'port 0 is the console /dev/hvc0' in log, log[-3000:])
if console is not None:
    machine.shell('echo over-mmio > /dev/hvc0', 'CONSOLE')
    got = receive(console, machine, b'over-mmio')
    check('the console\'s output reached the host', b'over-mmio' in got, repr(got))
else:
    check('the host connected to the console', False)
check('nothing panicked', 'KERNEL PANIC' not in bytes(machine.received).decode(errors='replace'))
finish(machine, (esp_image, system_image))

failed = [what for what, passed in all_checks if not passed]
for what, passed in all_checks:
    print(('PASS ' if passed else 'FAIL ') + what)
if failed:
    print('VIRTIO CONSOLE TEST FAILED: %d of %d checks (serial logs: %s)' % (len(failed), len(all_checks),
                                                                            ', '.join(failed_logs)))
    sys.exit(1)
print('VIRTIO CONSOLE TEST PASSED: %d checks' % len(all_checks))
