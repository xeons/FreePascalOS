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
The ACPI time and alarm device in QEMU (docs/architecture/
clock-power-processors.md, "The time and alarm device"): q35 with an
SSDT's ACPI000E (tools/TimeAlarmTest/time-alarm-device.asl: AC and DC
wake, the real time, a clock reading 2031-05-17 12:34:56), booted with
wake_alarm=tad. Checks that

  - acpi-tad read capabilities 7 and became the clock with the wake
    alarm, and the wall clock was set from its _GRT (date says 2031);
  - date -s writes the time back through _SRT;
  - suspend -t 6 sets both timers by _STV (6 s or so) and no CMOS alarm;
    woken (the monitor's system_wakeup: QEMU's TAD cannot raise its
    GPE), _GWS says the timer woke it ("woken by the alarm"), both
    timers' status is cleared (_CWS) and they are turned off
    (_STV FFFFFFFFh);
  - nothing panicked.

    test-time-alarm.py <esp-directory> <system-disk-image>

Prints "TIME ALARM TEST PASSED" and exits with 0 when every check passed.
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
root = os.path.dirname(scripts)
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'time-alarm-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
if shutil.which('iasl') is None:
    print('TIME ALARM TEST FAILED: iasl (acpica) is needed')
    sys.exit(1)
table = os.path.join(work, 'time-alarm-device')
subprocess.run(['iasl', '-p', table, os.path.join(root, 'tools', 'TimeAlarmTest', 'time-alarm-device.asl')],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root wake_alarm=tad\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))
monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))

machine = SerialMachine(work, 'TIME ALARM', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-acpitable', 'file=' + table + '.aml',
    '-monitor', 'unix:' + monitor_path + ',server,nowait'], memory='1G')
check = machine.check


def monitor(command):
    """What the monitor answered to command."""
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.connect(monitor_path)
    connection.settimeout(1)
    answer = b''
    try:
        while True:
            data = connection.recv(65536)
            if not data:
                break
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


def log_text():
    return bytes(machine.received).decode(errors='replace').replace('\r', '')


machine.wait_for_shell()
log = log_text()
lines = '\n'.join(line for line in log.splitlines() if 'tad' in line or 'clock' in line)
check('acpi-tad read capabilities 7', '[acpi-tad] time and alarm device, capabilities 0x007' in log, lines)
check('it is the clock with the wake alarm',
      'the ACPI time and alarm device is the clock with the wake alarm' in log, lines)
text = machine.shell('date +%Y-%m-%d', 'DATE')
check('the wall clock was set from _GRT (2031-05-17)', '2031-05-17' in text, text[-400:])
text = machine.shell('date -s "2032-01-02 03:04:05"', 'SET')
machine.collect(2)
check('date -s writes the time through _SRT', 'tad _SRT year 2032' in log_text(), log_text()[-1500:])

start = len(machine.received)
machine.type_text(b'suspend -t 6; echo ALARM-WOKE $?\r')
deadline = time.time() + 60
while time.time() < deadline and b'suspending to RAM' not in machine.received[start:]:
    machine.collect(1)
asleep = b'suspending to RAM' in machine.received[start:]
check('the machine went to sleep', asleep, log_text()[-1500:])
status = ''
deadline = time.time() + 30
while time.time() < deadline and 'suspended' not in status:
    machine.collect(1)
    status = monitor('info status')
check('QEMU says the machine is suspended', 'suspended' in status, status)
machine.collect(2)
monitor('system_wakeup')
machine.collect(3)
status = monitor('info status')
check('QEMU says it runs after system_wakeup', 'running' in status, status)
deadline = time.time() + 90
while time.time() < deadline and b'ALARM-WOKE' not in machine.received[start:]:
    machine.collect(1)
after = bytes(machine.received[start:]).decode(errors='replace').replace('\r', '')
tad_lines = '\n'.join(line for line in after.splitlines() if 'tad' in line or 'woken' in line)
check('suspend -t 6 set the AC timer by _STV', re.search(r'tad _STV 0 0*[4-6]\b', after), tad_lines)
check('and the DC timer', re.search(r'tad _STV 1 0*[4-6]\b', after), tad_lines)
check('_GWS asked after waking', 'tad _GWS 0' in after and 'tad _GWS 1' in after, tad_lines)
check('both timers\' status cleared', 'tad _CWS 0' in after and 'tad _CWS 1' in after, tad_lines)
check('both timers turned off', re.search(r'tad _STV 0 0*FFFFFFFF', after) and
      re.search(r'tad _STV 1 0*FFFFFFFF', after), tad_lines)
check('woken by the alarm', 'woken by the alarm' in after, tad_lines)
check('the shell is back', 'ALARM-WOKE 0' in after, after[-800:])
check('nothing panicked', 'KERNEL PANIC' not in log_text())
machine.power_off()
machine.save_log()
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
