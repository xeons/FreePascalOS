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

"""A FreePascalOS machine in QEMU (x86-64, OVMF) driven over its serial
console, for the tests that type shell commands: test-formatting.py,
test-firmware-variables.py.

    machine = SerialMachine(work, 'FORMATTING', drives)
    machine.wait_for_shell()
    output = machine.shell('ls /dev', 'DEVICES')
    machine.check('...', condition, output)
    machine.power_off()
    machine.finish()

The ESP is the caller's (a folder through QEMU's vvfat, or an image
among the drives); root is logged on in text mode by the options.txt
the caller wrote. QEMU runs without -no-reboot, so `reboot` starts the
machine again with the same firmware variables.
"""
import os
import shutil
import subprocess
import sys
import time


def firmware_files():
    """OVMF's code and the variable store template, wherever the host
    keeps them."""
    code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
    variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
    for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
        if not os.path.exists(code):
            code = candidate
    for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
        if not os.path.exists(variables):
            variables = candidate
    return code, variables


def write_options(esp, text):
    with open(os.path.join(esp, 'FreePascalOS', 'options.txt'), 'w') as options:
        options.write(text)


class SerialMachine:
    def __init__(self, work, name, drive_arguments, memory='512M', keep_variables=False, prompt='fpos:/$ ',
                 log_name='serial.log', machine='q35', firmware=None):
        """keep_variables: start with the variable store an earlier
        machine in work left (vars.fd), not a fresh one; prompt: what
        the shell's prompt ends with; machine: QEMU's -machine value;
        firmware: one combined firmware image given as -bios (a copy in
        work: QEMU's microvm takes OVMF's MICROVM.4m.fd) instead of
        OVMF's code and variables as flash."""
        self.work = work
        self.name = name
        self.prompt = prompt
        self.received = bytearray()
        self.checks = []
        self.serial_log = os.path.join(work, log_name)
        code, variables = firmware_files()
        self.variables = os.path.join(work, 'vars.fd')
        if not (keep_variables and os.path.exists(self.variables)):
            shutil.copy(variables, self.variables)
        for suffix in ('.in', '.out'):
            path = os.path.join(work, 'serial' + suffix)
            if os.path.exists(path):
                os.remove(path)
            os.mkfifo(path)
        accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
        if firmware:
            firmware_copy = os.path.join(work, 'firmware.fd')
            if not (keep_variables and os.path.exists(firmware_copy)):
                shutil.copy(firmware, firmware_copy)
            firmware_arguments = ['-bios', firmware_copy, '-nodefaults']
        else:
            firmware_arguments = ['-drive', 'if=pflash,format=raw,readonly=on,file=' + code,
                                  '-drive', 'if=pflash,format=raw,file=' + self.variables]
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', machine,
            *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
            '-m', memory, '-smp', '2',
            *firmware_arguments,
            *drive_arguments,
            '-serial', 'pipe:' + os.path.join(work, 'serial'),
            '-display', 'none'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = self._open_serial_input()

    def _open_serial_input(self):
        deadline = time.time() + 60
        while time.time() < deadline:
            if self.qemu.poll() is not None:
                break
            try:
                descriptor = os.open(os.path.join(self.work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                return os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.give_up('QEMU did not start (errors in ' + os.path.join(self.work, 'qemu-errors.log') + ')')

    def save_log(self):
        with open(self.serial_log, 'wb') as log:
            log.write(self.received)

    def give_up(self, message):
        self.save_log()
        print('%s TEST FAILED: %s (serial log in %s)' % (self.name, message, self.serial_log))
        self.qemu.kill()
        sys.exit(1)

    def collect(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, seconds, start=0):
        deadline = time.time() + seconds
        while time.time() < deadline:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return False

    def type_text(self, data):
        try:
            for byte in data:
                self.serial_in.write(bytes([byte]))
                time.sleep(0.01)
        except BrokenPipeError:
            self.give_up('QEMU ended during the test')

    def wait_for_shell(self, start=0, seconds=180):
        if not self.wait_for(self.prompt, seconds, start):
            self.give_up('the shell did not start')

    def shell(self, command, marker, seconds=60):
        """Runs command on the serial shell; what it printed (up to the
        marker, with the marker line's status: "MARKER DONE <status>")."""
        start = len(self.received)
        # The marker is put together when it is printed, so the echo of
        # what was typed does not match it.
        self.type_text(command.encode() + b'; s=$?; d=DONE; echo ' + marker.encode() + b' $d $s\r')
        self.wait_for(marker + ' DONE', seconds, start)
        self.collect(0.3)
        return bytes(self.received[start:]).decode(errors='replace').replace('\r', '')

    def reboot(self):
        start = len(self.received)
        self.type_text(b'reboot\r')
        if not self.wait_for('kernel starting', 120, start) and not self.wait_for('FreePascalOS', 60, start):
            self.give_up('the machine did not start again')
        self.wait_for_shell(start)

    def check(self, name, condition, detail=''):
        self.checks.append((name, bool(condition)))
        if not condition and detail:
            print('  ' + name + ': ' + detail.strip()[-1500:])

    def power_off(self, expect_off=True):
        """Types poweroff. expect_off False: a machine with nothing to
        power off by (QEMU's microvm without ACPI) is ended after a while
        without a check."""
        self.type_text(b'poweroff\r')
        try:
            self.qemu.wait(timeout=90 if expect_off else 15)
            powered_off = True
        except subprocess.TimeoutExpired:
            powered_off = False
            self.qemu.kill()
            self.qemu.wait()
        if expect_off:
            self.check('poweroff ends the machine', powered_off)
        self.save_log()

    def finish(self):
        """Prints the checks; exits with 1 if any failed."""
        failed = [name for name, passed in self.checks if not passed]
        for name, passed in self.checks:
            print(('PASS ' if passed else 'FAIL ') + name)
        if failed:
            print('%s TEST FAILED: %d of %d checks (serial log in %s)' % (
                self.name, len(failed), len(self.checks), self.serial_log))
            sys.exit(1)
        print('%s TEST PASSED: %d checks' % (self.name, len(self.checks)))
