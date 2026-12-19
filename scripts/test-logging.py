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
Logging test: boots the system the way it normally boots, in text mode
with root logged in on the serial console (the service manager starts
the log service with the other services), and checks with the log
command that

  - the log service runs and keeps the boot's kernel lines (System),
    the service manager's messages and the services' output;
  - root's log-on is in the Security channel;
  - a record written with log write is kept with its fields, and an
    ordinary user (su user) cannot read Security but reads it;
  - after `reboot` (the machine starts again: QEMU runs without
    -no-reboot) the record is still there, from boot 1, and this boot's
    records are of boot 2; the services' log files still grow as
    before;
  - poweroff ends the machine.

    test-logging.py <esp-directory> <system-disk-image>

Prints "LOGGING TEST PASSED" and exits with 0 when every check passed.
"""
import os
import re
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'logging-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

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
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '512M', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
received = bytearray()


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def give_up(message):
    save_log()
    print('LOGGING TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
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


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.01)
    except BrokenPipeError:
        give_up('QEMU ended during the test')


def shell(command, marker, seconds=30):
    """Runs command on the serial shell; what it printed."""
    start = len(received)
    type_on_serial(command.encode() + b'; m=DONE; echo ' + marker.encode() + b' $m\r')
    wait_for(marker + ' DONE', seconds, start)
    return bytes(received[start:]).decode(errors='replace')


checks = []


def check(name, condition, detail=''):
    checks.append((name, bool(condition)))
    if not condition and detail:
        print('  ' + name + ': ' + detail.strip()[-1200:])


def wait_for_service():
    """The log service is ready once `log channels` answers."""
    deadline = time.time() + 60
    output = ''
    while time.time() < deadline:
        output = shell('log channels', 'CHANNELS')
        if 'Security' in output and 'records' in output:
            return output
        time.sleep(1)
    return output


if not wait_for('fpos:/$ ', 180):
    give_up('the shell did not start')
channels = wait_for_service()
check('the log service runs and lists its channels', 'System' in channels and 'Application' in channels, channels)

kernel = shell('log -k -b -n 400 | grep -c "kernel"', 'KERNEL')
kernel_count = 0
for line in kernel.splitlines():
    if line.strip().isdigit():
        kernel_count = int(line.strip())
check('the boot\'s kernel lines are in System (%d)' % kernel_count, kernel_count > 20, kernel)
manager = shell('log -s servicemanager -g "started logservice"', 'MANAGER')
# The record itself (the command's echo names the text too, and kernel
# lines can land inside that echo).
check('the service manager\'s messages are records',
      re.search(r'servicemanager\[\d+\] \S+: started logservice \(process \d+\)', manager.split('MANAGER DONE')[0]),
      manager)
output = shell('log -s network -n 5; log -s network -n 1 -x | grep -c "Origin: forwarded"', 'NETWORK')
check('a service\'s output is a record of its name, forwarded', 'network[' in output and '\n1' in output.replace('\r', ''),
      output)
security = shell('log -c Security', 'SECURITY')
check('root\'s log-on is in Security', 'root logged on' in security, security)

written = shell('log write -s reboottest -p notice -e 42 -a Disk=sda "before the reboot"; '
                'log -s reboottest -x', 'WRITTEN')
check('a record written is kept with its fields', 'Message: before the reboot' in written and
      'Disk = sda' in written and 'Event: 42' in written and '(boot 1)' in written, written)
refused = shell('su user -c "log -c Security"; echo status $?', 'REFUSED')
check('an ordinary user cannot read Security', 'not permitted' in refused and 'status 1' in refused, refused)
own = shell('su user -c "log write -s usertool note; log -s usertool -n 1"', 'OWN')
check('an ordinary user writes and reads its records', 'usertool[' in own and ' user: note' in own, own)
size_before = shell('wc -c < /var/log/network.log', 'SIZE1')

# The machine starts again: QEMU resets it and the firmware boots it.
start = len(received)
type_on_serial(b'reboot\r')
if not wait_for('kernel starting', 120, start) and not wait_for('FreePascalOS', 60, start):
    give_up('the machine did not start again')
if not wait_for('fpos:/$ ', 180, start):
    give_up('the shell did not start after the reboot')
wait_for_service()
kept = shell('log -s reboottest -x', 'KEPT')
check('the record is there after the reboot, from boot 1', 'Message: before the reboot' in kept and
      '(boot 1)' in kept, kept)
this_boot = shell('log -s servicemanager -n 1 -x', 'BOOT2')
check('this boot\'s records are of boot 2', '(boot 2)' in this_boot, this_boot)
again = shell('log -k -b | head -n 3', 'KERNEL2')
check('this boot\'s kernel lines are there', 'kernel' in again, again)
size_after = shell('wc -c < /var/log/network.log', 'SIZE2')


def number_in(text):
    for line in text.replace('\r', '').splitlines():
        if line.strip().isdigit():
            return int(line.strip())
    return -1


check('the services\' log files still grow', number_in(size_after) > number_in(size_before) > 0,
      size_before + size_after)

start = len(received)
type_on_serial(b'poweroff\r')
try:
    qemu.wait(timeout=90)
    powered_off = True
except subprocess.TimeoutExpired:
    powered_off = False
check('poweroff ends the machine', powered_off)
save_log()
if not powered_off:
    qemu.kill()

failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('PASS ' if passed else 'FAIL ') + name)
if failed:
    print('LOGGING TEST FAILED: %d of %d checks (serial log in %s)' % (len(failed), len(checks), serial_log))
    sys.exit(1)
os.remove(os.path.join(work, 'system.img'))
print('LOGGING TEST PASSED: %d checks' % len(checks))
