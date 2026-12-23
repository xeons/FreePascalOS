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
User-mode USB drivers in QEMU (docs/architecture/driver-framework-user-mode-u1.md).

The first boot (driver.test=usb,usb-virtual) has the driver index the
driver service built from the packages' manifests, the virtual QMK
keyboard and Xbox 360 pad (Relay.VirtualUsb) driven by the real
qmk-backlight and gamepad-vendor packages, and QEMU's USB keyboard
plugged in and taken by the usbtest test driver:

  - drivers index lists the packages, their modes;
  - the keyboard light set through the platform control reads back from
    the keyboard; the pad is a game controller whose state moves and
    that takes rumble;
  - the USB keyboard: its node bound to usbtest, devices show tells its
    host process and restarts, reads complete with its key reports, keep
    completing while the driver crashes every 2 s (driver.inject), and a
    read waiting when it is unplugged fails ErrorNoDevice; the ledger
    finds nothing left after its removal;
  - both packages crashing every 2 s: restarted, the light and the pad
    still work, the pad keeps its slot;
  - drivers mode switches a dual-mode driver and keeps it in
    /etc/drivers/modes;
  - drivers latency: the user-mode paths (printed).

The second boot (driver.test=usb,usb-virtual with QEMU's USB keyboard
plugged in at boot): the HID driver takes the keyboard while the index
is not there; once the driver service says it is complete, the device
manager matches again, usbtest outranks the HID driver (vendor and
product over a class), so the keyboard's interface is rebound (phase
3: the HID driver stops, the device is not set up again) and taken by
usbtest, whose reads then complete with its keys;
the virtual devices there at boot are driven by their packages.

The third boot (driver.mode=gamepad-vendor:kernel, a USB keyboard at
boot) has the kernel's HID driver take the keyboard: its interrupt to
event latency in kernel mode (printed), and gamepad-vendor in kernel
mode in the index.

    test-usb-user-mode-drivers.py <esp-directory> <system-disk-image>

ACCEL=kvm runs it under KVM (TCG otherwise). The serial logs stay in
build/<arch>/usb-user-mode-driver-test-*/serial.log when a check fails.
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

PREFIX = '[usb-user-mode-drivers] '


class Machine:
    def __init__(self, name, kernel_options, devices):
        self.work = os.path.join(build_directory, 'usb-user-mode-driver-test-' + name)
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
        self.monitor_path = os.path.join(self.work, 'monitor.sock')
        accelerator = (['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK)
                       else [])
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '4'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(self.work, 'system.img'),
            '-device', 'qemu-xhci,id=xhci,p2=8,p3=8'] + devices + [
            '-serial', 'pipe:' + os.path.join(self.work, 'serial'),
            '-monitor', 'unix:' + self.monitor_path + ',server,nowait',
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
        self.checks = []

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

    def type_line(self, text):
        for byte in text.encode() + b'\r':
            self.serial_in.write(bytes([byte]))
            time.sleep(0.01)

    def start_command(self, command, marker):
        start = len(self.received)
        self.type_line(command + '; echo ' + marker + '-$?')
        return start

    def finished(self, marker, start, command):
        """The command's status once it printed it, else None."""
        text = self.text(start)[len(command):]
        found = re.search(re.escape(marker) + r'-(\d+)', text)
        return None if found is None else found.group(1) == '0'

    def run(self, command, marker, seconds=30):
        """Runs command in the shell: what it printed and whether it exited 0."""
        start = self.start_command(command, marker)
        end = time.time() + seconds
        while time.time() < end and self.finished(marker, start, command) is None and self.qemu.poll() is None:
            self.collect(0.2)
        self.collect(0.2)
        return self.text(start), self.finished(marker, start, command) is True

    def monitor(self, command):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(self.monitor_path)
            connection.settimeout(5)
            time.sleep(0.2)
            try:
                connection.recv(65536)
            except socket.timeout:
                pass
            connection.sendall(command.encode() + b'\n')
            time.sleep(0.3)
            try:
                return connection.recv(65536).decode('utf-8', 'replace')
            except socket.timeout:
                return ''

    def keys_until(self, marker, start, command, seconds, key_pause=0.4):
        """Presses keys on the USB keyboard until the command ends."""
        keys = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']
        end = time.time() + seconds
        index = 0
        while time.time() < end and self.qemu.poll() is None:
            if self.finished(marker, start, command) is not None:
                break
            self.monitor('sendkey ' + keys[index % len(keys)])
            index += 1
            self.collect(key_pause)
        self.collect(0.3)
        return self.finished(marker, start, command) is True

    def check(self, name, passed):
        self.checks.append((name, bool(passed)))

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.work, 'serial.log'), 'wb') as log:
            log.write(self.received)

    def text(self, start=0):
        return self.received[start:].decode('utf-8', 'replace')

    def report(self, prefix):
        failed = False
        for name, passed in self.checks:
            print(PREFIX + ('pass: ' if passed else 'FAIL: ') + prefix + ': ' + name)
            failed = failed or not passed
        if failed:
            print(PREFIX + 'serial log in ' + os.path.join(self.work, 'serial.log'))
        else:
            shutil.rmtree(self.work, ignore_errors=True)
        return not failed


def relay_line(text, driver):
    """drivers' line for driver's relay that is not removed."""
    for line in text.splitlines():
        if (' driver ' + driver + '  ') in line and 'removed' not in line:
            return line
    return ''


def restarts_of(text, driver):
    found = re.search(r'restarts (\d+)', relay_line(text, driver))
    return int(found.group(1)) if found else -1


def print_latency(machine, label):
    text, ok = machine.run('drivers latency', 'LATENCY')
    for line in text.splitlines():
        if line.startswith('latency '):
            print(PREFIX + label + ': ' + line.strip())
    return text, ok


def run_user_mode():
    machine = Machine('main', 'driver.test=usb,usb-virtual', [])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('user mode')

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists qmk-backlight, dual mode in user mode',
                  ok and re.search(r'qmk-backlight 1\.0\.0  dual mode, runs in user mode  1 matches', text))
    machine.check('and gamepad-vendor', re.search(r'gamepad-vendor 1\.0\.0  dual mode, runs in user mode', text))
    machine.check('and the usbtest test driver', re.search(r'usbtest 1\.0\.0  user mode only, test  1 matches', text))
    machine.check('the index is complete', 'has not finished' not in text)

    machine.check('the virtual QMK keyboard is driven by qmk-backlight',
                  machine.wait_for('qmk-backlight runs in process', 60))
    machine.check('the virtual Xbox 360 pad by gamepad-vendor', machine.wait_for('gamepad-vendor runs in process', 60))

    text, ok = machine.run('usbdrivertest light 30', 'LIGHT1', 40)
    machine.check('the keyboard light set to 30 % reads back from the keyboard', ok and 'keyboard backlight 30%' in text)
    text, ok = machine.run('gamepads list', 'PADS1')
    machine.check('the pad is a game controller', ok and 'Xbox 360' in text)
    slot = re.search(r'^\s*(\d+)\D[^\n]*Xbox 360', text, re.M)
    slot = slot.group(1) if slot else '0'
    first, ok1 = machine.run('gamepads state ' + slot, 'STATE1')
    machine.collect(0.5)
    second, ok2 = machine.run('gamepads state ' + slot, 'STATE2')
    machine.check('its state moves', ok1 and ok2 and first.split('STATE1')[1:] != second.split('STATE2')[1:])
    text, ok = machine.run('gamepads rumble ' + slot + ' 65535 32768 100', 'RUMBLE')
    machine.check('it takes rumble', ok)

    # QEMU's USB keyboard, plugged in now: the index has usbtest.
    added = 'Error' not in machine.monitor('device_add usb-kbd,bus=xhci.0,id=hot1')
    machine.check('QEMU plugs in a USB keyboard', added)
    machine.check('usbtest takes it', machine.wait_for('usbtest runs in process', 60))
    text, ok = machine.run('devices tree', 'TREE')
    node = re.search(r'\[(usb/[^\]]+)\] #\d+  driver usbtest', text)
    machine.check('its node is bound to usbtest', node is not None)
    if node:
        text, ok = machine.run('devices show ' + node.group(1), 'SHOW')
        machine.check('devices show tells its host process and restarts',
                      ok and re.search(r'usbtest runs in user mode: running, host process \d+, restarted 0 times', text))
    # Its start reads the device descriptor and tries SET_CONFIGURATION,
    # which the grant refuses: two transfers, one failed.
    text, ok = machine.run('drivers', 'DRIVERS0')
    counters = re.search(r'driver usbtest  running[^\n]*\n\s*USB interface \(node \d+\): (\d+) transfers, '
                         r'(\d+) failed', text)
    machine.check('its start: the descriptor read, SET_CONFIGURATION refused by the grant' +
                  (' (%s transfers, %s failed)' % counters.groups() if counters else ''),
                  counters is not None and int(counters.group(1)) >= 2 and int(counters.group(2)) >= 1)

    command = 'usbdrivertest read 3'
    start = machine.start_command(command, 'READ1')
    machine.collect(1)
    done = machine.keys_until('READ1', start, command, 40)
    output = machine.text(start)
    machine.check('reads complete with the keyboard\'s reports', done and 'report 3:' in output)
    machine.check('a key\'s report (a: usage 04)', re.search(r'report \d: 00 00 0[4-9]', output) is not None)

    text, ok = machine.run('drivers inject usbtest crash-every=2', 'INJECT1')
    machine.check('crash-every injected into usbtest', ok)
    command = 'usbdrivertest read 12'
    start = machine.start_command(command, 'READ2')
    machine.collect(1)
    done = machine.keys_until('READ2', start, command, 120, 0.5)
    machine.run('drivers inject usbtest clear', 'CLEAR1')
    machine.check('reads keep completing while it crashes every 2 s', done and 'report 12:' in machine.text(start))
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS1')
    machine.check('usbtest restarted and runs (' + relay_line(text, 'usbtest').strip() + ')',
                  restarts_of(text, 'usbtest') >= 2 and 'running' in relay_line(text, 'usbtest'))
    machine.check('drivers shows the USB interface\'s counters', 'USB interface (node' in text)

    # Reports of keys pressed after the last read ended are kept for the
    # next reads (a release, a key typed as the read ended): wait-read
    # takes them at once. Read until a read waits.
    for attempt in range(18):
        marker = 'WAIT%d' % attempt
        command = 'usbdrivertest wait-read'
        start = machine.start_command(command, marker)
        machine.wait_for('usbdrivertest: waiting on', 20, start)
        machine.collect(1.5)
        if machine.finished(marker, start, command) is None:
            break
    removal = len(machine.received)
    machine.monitor('device_del hot1')
    machine.wait_for(marker + '-', 30, start)
    machine.collect(3)
    output = machine.text(start)
    machine.check('a read waiting when it is unplugged fails ErrorNoDevice', 'read failed: error 19' in output)
    removed = machine.text(removal)
    machine.check('the relay is told it went', re.search(r'\[relay\] usbtest: usb:[^\r\n]* was removed', removed))
    machine.check('the ledger finds nothing left of usbtest after its removal',
                  re.search(r'\[ledger\] [^\r\n]*\(usbtest\): nothing left after its removal', removed) and
                  'left after its removal:' not in removed)

    for driver in ('qmk-backlight', 'gamepad-vendor'):
        text, ok = machine.run('drivers inject ' + driver + ' crash-every=2', 'INJECT-' + driver)
        machine.check('crash-every injected into ' + driver, ok)
    machine.collect(9)
    for driver in ('qmk-backlight', 'gamepad-vendor'):
        machine.run('drivers inject ' + driver + ' clear', 'CLEAR-' + driver)
    machine.collect(4)
    text, ok = machine.run('drivers', 'DRIVERS2')
    for driver in ('qmk-backlight', 'gamepad-vendor'):
        machine.check(driver + ' restarted and runs (' + relay_line(text, driver).strip() + ')',
                      restarts_of(text, driver) >= 2 and 'running' in relay_line(text, driver))
    text, ok = machine.run('usbdrivertest light 70', 'LIGHT2', 40)
    machine.check('after the crashes the light still takes a level', ok and 'keyboard backlight 70%' in text)
    text, ok = machine.run('gamepads list', 'PADS2')
    again = re.search(r'^\s*(\d+)\D[^\n]*Xbox 360', text, re.M)
    machine.check('the pad kept its slot', ok and again is not None and again.group(1) == slot)
    first, ok1 = machine.run('gamepads state ' + slot, 'STATE3')
    machine.collect(0.5)
    second, ok2 = machine.run('gamepads state ' + slot, 'STATE4')
    machine.check('and still moves', ok1 and ok2 and first.split('STATE3')[1:] != second.split('STATE4')[1:])
    machine.check('no checking mode check failed', 'CHECK FAILED' not in machine.text())

    text, ok = machine.run('drivers mode qmk-backlight kernel', 'MODE1')
    machine.check('drivers mode switches qmk-backlight to kernel mode', ok)
    text, ok = machine.run('cat /etc/drivers/modes', 'MODES')
    machine.check('kept in /etc/drivers/modes', ok and 'qmk-backlight kernel' in text)
    text, ok = machine.run('drivers index', 'INDEX2')
    machine.check('the index has it in kernel mode', 'qmk-backlight 1.0.0  dual mode, runs in kernel mode' in text)
    text, ok = machine.run('drivers mode qmk-backlight user', 'MODE2')
    machine.check('and back to user mode', ok)

    text, ok = print_latency(machine, 'user mode')
    machine.check('drivers latency has the user-mode keyboard path', re.search(r'latency usbtest user: \d+ events', text))
    machine.check('and the user-mode pad path', re.search(r'latency gamepad-vendor user: \d+ events', text))
    machine.stop()
    return machine.report('user mode')


def run_cold_plugged():
    machine = Machine('cold', 'driver.test=usb,usb-virtual', ['-device', 'usb-kbd,bus=xhci.0,id=kbd'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('cold plugged')
    text = machine.text()
    machine.check('at boot the HID driver takes the keyboard',
                  re.search(r'\[usb\] Port 1-\d+: interface 0 class 03/01/01[^\r\n]*driver hid', text))
    machine.check('once the index is complete usbtest outranks it and the keyboard\'s interface is rebound',
                  machine.wait_for('usbtest outranks its driver: rebound', 60))
    machine.check('usbtest takes it', machine.wait_for('usbtest runs in process', 60))
    machine.check('the keyboard is not set up again', 'device taken away to be set up again' not in machine.text())
    text, ok = machine.run('devices tree', 'TREE')
    machine.check('its node is bound to usbtest', re.search(r'\[(usb/[^\]]+)\] #\d+  driver usbtest', text))
    command = 'usbdrivertest read 3'
    start = machine.start_command(command, 'READ1')
    machine.collect(1)
    done = machine.keys_until('READ1', start, command, 40)
    machine.check('reads complete with the keyboard\'s reports', done and 'report 3:' in machine.text(start))
    machine.check('the virtual QMK keyboard there at boot is driven by qmk-backlight',
                  machine.wait_for('qmk-backlight runs in process', 30))
    machine.check('the virtual pad by gamepad-vendor', machine.wait_for('gamepad-vendor runs in process', 30))
    text, ok = machine.run('usbdrivertest light 40', 'LIGHT', 40)
    machine.check('the keyboard light set to 40 % reads back', ok and 'keyboard backlight 40%' in text)
    text = machine.text()
    machine.check('nothing else was rebound, restarted or set up again',
                  len(re.findall(r'outranks its driver', text)) == 1 and 'its USB device is set up again' not in text
                  and 'runs in the other mode now' not in text)
    print_latency(machine, 'cold plugged')
    machine.stop()
    return machine.report('cold plugged')


def run_kernel_mode():
    machine = Machine('kernel', 'driver.mode=gamepad-vendor:kernel', ['-device', 'usb-kbd,bus=xhci.0,id=kbd'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('kernel mode')
    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('driver.mode= puts gamepad-vendor in kernel mode',
                  ok and 'gamepad-vendor 1.0.0  dual mode, runs in kernel mode' in text)
    # The log's "[relay] the driver index refused usbtest" may come in
    # the middle of the list: only the list's lines count.
    listed = '\n'.join(line for line in text.splitlines() if '[relay]' not in line)
    machine.check('usbtest is left out without driver.test=usb', 'usbtest' not in listed)
    # Shift alone: reports that type nothing into the shell.
    for _ in range(40):
        machine.monitor('sendkey shift_r')
        machine.collect(0.1)
    text, ok = print_latency(machine, 'kernel mode')
    machine.check('drivers latency has the kernel-mode keyboard path',
                  re.search(r'latency usb-keyboard kernel: \d+ events', text))
    machine.stop()
    return machine.report('kernel mode')


passed = run_user_mode()
passed = run_cold_plugged() and passed
passed = run_kernel_mode() and passed
if not passed:
    print('USB USER-MODE DRIVER TEST FAILED')
    sys.exit(1)
print('USB USER-MODE DRIVER TEST PASSED')
