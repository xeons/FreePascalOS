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
Suspend to idle test: boots a q35 machine (four processors, NVMe, an
xHCI controller with a tablet, HD Audio, the PS/2 keyboard) with root
logged in on the serial console, then suspends it to idle three times,
woken each time another way:
  1. a kernel timer (suspend --idle --wake-after-ms 1500);
  2. a key on the PS/2 keyboard (the monitor's sendkey);
  3. the power button (system_powerdown): it must wake the machine, not
     turn it off.
After each wake the shell must answer, a file must be written and read
back on the system disk, and the log must say what woke it. At the end
nothing may have panicked and the kernel's self tests at start must have
passed.

    test-suspend-idle.py <esp-directory> <system-disk-image>

Environment: ACCEL=kvm to use KVM (the default is TCG), QEMU_CPU for another
processor model. Exits with 0 when every round passed.
"""
import os
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.join(build_directory, 'suspend-idle-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('test-exit mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
with open(os.path.join(work, 'nvme.img'), 'wb') as image:
    image.truncate(16 * 1024 * 1024)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))
serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

kvm = os.environ.get('ACCEL') == 'kvm'
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', os.environ.get('QEMU_CPU', 'host')] if kvm else
        ['-cpu', os.environ.get('QEMU_CPU', 'max')]),
    '-m', '512M', '-smp', '4',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
    '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
    '-drive', 'if=none,id=nvme0,format=raw,file=' + os.path.join(work, 'nvme.img'),
    '-device', 'nvme,serial=fposidle,drive=nvme0',
    '-audiodev', 'none,id=sound0', '-device', 'intel-hda', '-device', 'hda-output,audiodev=sound0',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none', '-no-reboot',
    '-monitor', 'unix:' + monitor_path + ',server,nowait'],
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
if serial_in is None:
    print('SUSPEND TO IDLE TEST FAILED: QEMU did not start')
    sys.exit(1)
received = bytearray()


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
        time.sleep(0.02)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.1)
        if received.find(text.encode(), start) >= 0:
            return True
        if qemu.poll() is not None:
            return False
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.02)


def finish(code, message):
    with open(serial_log, 'wb') as log:
        log.write(received)
    print(message + ' (serial log in ' + serial_log + ')')
    if qemu.poll() is None:
        qemu.kill()
    qemu.wait()
    # The images are large: only the log is kept.
    for name in ('system.img', 'nvme.img', 'vars.fd'):
        try:
            os.remove(os.path.join(work, name))
        except OSError:
            pass
    shutil.rmtree(os.path.join(work, 'esp'), ignore_errors=True)
    sys.exit(code)


if not wait_for('fpos:/$ ', 180):
    finish(1, 'SUSPEND TO IDLE TEST FAILED: the shell did not start')

monitor = socket.socket(socket.AF_UNIX)
monitor.connect(monitor_path)


def ask_monitor(command):
    try:
        monitor.settimeout(0.2)
        while monitor.recv(65536):
            pass
    except OSError:
        pass
    monitor.sendall((command + '\n').encode())
    answer = b''
    monitor.settimeout(1)
    try:
        while True:
            chunk = monitor.recv(65536)
            if not chunk:
                break
            answer += chunk
    except OSError:
        pass
    return answer.decode(errors='replace')


def still_works(round_number):
    """The shell answers and the system disk takes a file and gives it back."""
    start = len(received)
    type_on_serial(('echo round%d > /tmp/idle-check && sync && cat /tmp/idle-check && echo CHECK%d" done"\r'
                    % (round_number, round_number)).encode())
    if not wait_for('CHECK%d done' % round_number, 30, start):
        return False
    return ('round%d' % round_number).encode() in bytes(received[start:])


rounds = [
    ('a kernel timer', 'suspend --idle --wake-after-ms 1500', None, 'a request'),
    ('a key', 'suspend --idle', 'sendkey shift', 'a key'),
    ('the power button', 'suspend --idle', 'system_powerdown', 'the power button'),
]
for number, (name, command, wake, reason) in enumerate(rounds, 1):
    start = len(received)
    type_on_serial(('%s; echo WOKE%d" $?"\r' % (command, number)).encode())
    if not wait_for('asleep (suspend to idle)', 60, start):
        finish(1, 'SUSPEND TO IDLE TEST FAILED: round %d (%s) did not go to sleep' % (number, name))
    if wake is not None:
        time.sleep(1.5)
        if ('WOKE%d 0' % number).encode() in bytes(received[start:]):
            finish(1, 'SUSPEND TO IDLE TEST FAILED: round %d woke before %s' % (number, name))
        ask_monitor(wake)
    if not wait_for('WOKE%d 0' % number, 60, start):
        finish(1, 'SUSPEND TO IDLE TEST FAILED: round %d did not wake by %s' % (number, name))
    shown = bytes(received[start:])
    if ('woke from suspend to idle after').encode() not in shown or reason.encode() not in shown:
        finish(1, 'SUSPEND TO IDLE TEST FAILED: round %d woke, but the log does not say %s' % (number, reason))
    if b'KERNEL PANIC' in received:
        finish(1, 'SUSPEND TO IDLE TEST FAILED: the kernel panicked')
    if not still_works(number):
        finish(1, 'SUSPEND TO IDLE TEST FAILED: after round %d the shell or the disk did not work' % number)
    print('round %d: woke by %s, the shell and the disk work' % (number, name), flush=True)

if b'shutting down' in received.lower() or qemu.poll() is not None:
    finish(1, 'SUSPEND TO IDLE TEST FAILED: the power button shut the machine down')
if b'KERNEL PANIC' in received:
    finish(1, 'SUSPEND TO IDLE TEST FAILED: the kernel panicked')
log = bytes(received)
passed = log.count(b'[selftest]') and sum(1 for line in log.split(b'\n') if b'[selftest]' in line and b'passed' in line)
failed = [line for line in log.split(b'\n') if b'[selftest]' in line and b'FAIL' in line]
if failed:
    finish(1, 'SUSPEND TO IDLE TEST FAILED: a self test failed: ' + failed[0].decode(errors='replace').strip())
if not passed:
    finish(1, 'SUSPEND TO IDLE TEST FAILED: no kernel self test reported passing')
finish(0, 'SUSPEND TO IDLE TEST PASSED: 3 rounds (timer, key, power button), %d self tests passed' % passed)
