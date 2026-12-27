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
User-mode driver test: boots the system with the relay test device
(driver.test=on) and runs drivertest as root on the serial console: the
test device's driver (/lib/drivers/relaytest/relaytest.so) in a confined
/bin/driverhost started by the driver service; completion, cancel,
deadlines, a crash and restart with the client's handle kept, crashes
injected under load, the sandbox and the permissions of /dev/relays and
the drivers port, and the echo round trip's latency (printed). Then
the drivers command lists the relay and traces a write, and a second boot with
driver.check=relaytest and driver.inject=relaytest:hang-at=start
checks that a driver that never answers StartDevice is ended and
marked failed after its restarts.

    test-user-mode-drivers.py <esp-directory> <system-disk-image>

ACCEL=kvm runs it under KVM (TCG otherwise). The serial logs stay in
build/<arch>/user-mode-driver-test-*/serial.log.
"""

import os
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
accelerator = os.environ.get('ACCEL', 'tcg')

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate


class Machine:
    def __init__(self, name, kernel_options):
        self.work = os.path.join(build_directory, 'user-mode-driver-test-' + name)
        shutil.rmtree(self.work, ignore_errors=True)
        os.makedirs(self.work)
        shutil.copytree(esp_directory, os.path.join(self.work, 'esp'))
        with open(os.path.join(self.work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write(('mode=text autologin=root ' + kernel_options + ' ' +
                           os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(system_disk, os.path.join(self.work, 'system.img'))
        shutil.copy(firmware_variables, os.path.join(self.work, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.work, 'serial' + suffix))
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35,accel=' + accelerator, '-cpu', 'max', '-m', '1G', '-smp', '4',
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(self.work, 'system.img'),
            '-serial', 'pipe:' + os.path.join(self.work, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.work, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()

    def collect(self, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return text.encode() in self.received[start:]

    def wait_for_any(self, texts, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if any(text.encode() in self.received[start:] for text in texts):
                return True
        return any(text.encode() in self.received[start:] for text in texts)

    def type_line(self, text):
        for byte in text.encode() + b'\r':
            self.serial_in.write(bytes([byte]))
            time.sleep(0.02)

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.work, 'serial.log'), 'wb') as log:
            log.write(self.received)

    def text(self, start=0):
        return self.received[start:].decode('utf-8', 'replace')


def report(prefix, checks, machine):
    failed = False
    for name, passed in checks:
        print('[user-mode-drivers] ' + ('pass: ' if passed else 'FAIL: ') + prefix + ': ' + name)
        failed = failed or not passed
    if failed:
        print('[user-mode-drivers] serial log in ' + os.path.join(machine.work, 'serial.log'))
    return not failed


def run_main():
    machine = Machine('main', 'driver.test=on')
    checks = []
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    checks.append(('the shell runs', shell))
    checks.append(('the relay test device is driven from user mode',
                   b'/dev/relaytest is driven from user mode by relaytest' in machine.received))
    if shell:
        checks.append(('the driver service starts a host', machine.wait_for('relaytest runs in process', 60)))
        start = len(machine.received)
        machine.type_line('drivertest; echo DRIVERTEST-$?')
        # Not the echoed command line: its status.
        finished = machine.wait_for_any(['DRIVERTEST-0', 'DRIVERTEST-1', 'DRIVERTEST-2'], 300, start)
        checks.append(('drivertest finishes', finished))
        output = machine.text(start)
        checks.append(('drivertest passes', 'DRIVERTEST-0' in output))
        for line in output.splitlines():
            if 'FAIL' in line or 'latency' in line or 'checks passed' in line or 'checks failed' in line:
                print('[user-mode-drivers] ' + line.strip())
        start = len(machine.received)
        machine.type_line('drivers; echo DRIVERS-$?')
        checks.append(('drivers lists the relay', machine.wait_for('DRIVERS-0', 30, start) and
                       'driver relaytest  running' in machine.text(start)))
        start = len(machine.received)
        machine.type_line('drivers trace relaytest on; echo traced > /dev/relaytest; drivers trace relaytest show; '
                          'drivers trace 1 off; echo TRACE-$?')
        traced = machine.wait_for('TRACE-0', 30, start)
        output = machine.text(start)
        checks.append(('the trace ring shows the write going through', traced and 'submitted' in output and
                       'completed' in output))
    machine.stop()
    return report('main', checks, machine)


def run_hang():
    machine = Machine('hang', 'driver.test=on driver.check=relaytest driver.inject=relaytest:hang-at=start')
    checks = []
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    checks.append(('the shell runs', shell))
    if shell:
        # Each start waits out the start deadline (30 s, 7.5 s checked):
        # three restarts (1, 2 and 4 s apart), then the fourth failure.
        checks.append(('a driver that never starts is marked failed',
                       machine.wait_for('marked failed until it is enabled again', 120)))
        checks.append(('its starts timed out',
                       b'a control message was not answered in time' in machine.received))
        start = len(machine.received)
        machine.type_line('drivers; echo DRIVERS-$?')
        checks.append(('drivers shows it failed', machine.wait_for('DRIVERS-0', 30, start) and
                       'failed' in machine.text(start)))
    machine.stop()
    return report('hang', checks, machine)


passed = run_main()
passed = run_hang() and passed
if not passed:
    print('USER-MODE DRIVER TEST FAILED')
    sys.exit(1)
print('USER-MODE DRIVER TEST PASSED')
