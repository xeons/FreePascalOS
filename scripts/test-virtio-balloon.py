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
virtio-balloon in QEMU (docs/architecture/driver-framework-status.md,
"virtio devices"): q35 with 1 GiB and a virtio-balloon-pci with deflate-on-oom.
Checks that

  - the virtio-balloon module took the device, with statistics and
    deflate on out of memory;
  - the monitor's balloon 600 makes the guest give up 424 MiB (info
    balloon: actual=600), balloon 1024 gives it all back (actual=1024);
  - with a statistics interval set, the guest's statistics reach the
    host (qom-get guest-stats: free and total memory, total about 1 GiB);
  - the shell still works with the balloon inflated, and nothing
    panicked.

    test-virtio-balloon.py <esp-directory> <system-disk-image>

Prints "VIRTIO BALLOON TEST PASSED" and exits with 0 when every check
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
work = os.path.abspath(os.path.join(build_directory, 'virtio-balloon-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))
monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))

machine = SerialMachine(work, 'VIRTIO BALLOON', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'virtio-balloon-pci,id=balloon0,deflate-on-oom=on',
    '-monitor', 'unix:' + monitor_path + ',server,nowait'], memory='1G')
check = machine.check


def monitor(command):
    """What the monitor answered to command."""
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.connect(monitor_path)
    connection.settimeout(1)
    answer = b''
    try:
        while connection.recv(65536):
            pass
    except socket.timeout:
        pass
    connection.sendall(command.encode() + b'\n')
    try:
        while True:
            data = connection.recv(65536)
            if not data:
                break
            answer += data
    except socket.timeout:
        pass
    connection.close()
    return answer.decode(errors='replace')


def actual_after(target, seconds=60):
    """info balloon's actual (MiB) once it reached target, or the last."""
    deadline = time.time() + seconds
    actual = None
    while time.time() < deadline:
        machine.collect(1)
        found = re.search(r'actual=(\d+)', monitor('info balloon'))
        if found:
            actual = int(found.group(1))
            if actual == target:
                break
    return actual


def log_text():
    return bytes(machine.received).decode(errors='replace').replace('\r', '')


machine.wait_for_shell()
log = log_text()
lines = '\n'.join(line for line in log.splitlines() if 'balloon' in line)
check('virtio-balloon took the device, with statistics and deflate on out of memory',
      '[virtio-balloon] statistics yes, deflate on out of memory yes' in log, lines)
check('the balloon starts empty', actual_after(1024, 10) == 1024)
monitor('balloon 600')
actual = actual_after(600)
check('balloon 600: the guest gave up 424 MiB', actual == 600, 'actual=%s' % actual)
output = machine.shell('echo inflated', 'INFLATED')
check('the shell works with the balloon inflated', 'INFLATED DONE 0' in output, output)
monitor('qom-set /machine/peripheral/balloon0 guest-stats-polling-interval 1')
stats = ''
deadline = time.time() + 20
while time.time() < deadline and 'stat-total-memory' not in stats:
    machine.collect(1)
    stats = monitor('qom-get /machine/peripheral/balloon0 guest-stats')
total = re.search(r'"stat-total-memory":\s*(\d+)', stats)
free = re.search(r'"stat-free-memory":\s*(\d+)', stats)
check('the guest\'s statistics reached the host', total is not None and free is not None, stats[-600:])
if total and free:
    check('total memory is about 1 GiB', 700 << 20 < int(total.group(1)) <= 1 << 30, total.group(0))
    check('and free memory is below 600 MiB with 424 MiB in the balloon', int(free.group(1)) < 600 << 20,
          free.group(0))
monitor('balloon 1024')
actual = actual_after(1024)
check('balloon 1024: every page given back', actual == 1024, 'actual=%s' % actual)
check('nothing panicked', 'KERNEL PANIC' not in log_text())
machine.power_off()
machine.save_log()
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
