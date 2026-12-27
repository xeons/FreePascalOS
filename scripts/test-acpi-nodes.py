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
ACPI devices as device nodes in QEMU (docs/architecture/device-nodes.md,
"ACPI"): boots q35 with tools/AcpiPowerTest's batteries, thermal zones,
AC adapter and Framework EC id as an SSDT, twice:

- as it is: the [devices] list's ACPI part has the namespace's node, the
  batteries bound to battery, the AC adapter to ac, the thermal zones to
  thermal, the fixed power button to button, the keyboard controller to
  i8042, the RTC to rtc-cmos, the HPET to hpet, the Framework EC id to
  cros-ec-lpc, the processors to processor; devices shows a battery's
  binding (the PNP0C0A rule), its properties (acpi.path) and the tree
  with the ISA bridge started by isa-bridge; devices drivers counts the
  batteries; powerstat lists them;
- with driver.disable=battery: the batteries' nodes are disabled, naming
  the option, and powerstat has none.

    test-acpi-nodes.py <esp-directory> <system-disk-image>

ACCEL=kvm uses KVM. Exits with 0 when every check passed.
"""
import os
import re
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'acpi-nodes-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
shutil.copy(system_disk, os.path.join(work, 'system.img'))
subprocess.run(['python3', '-I', os.path.join(root, 'tools/AcpiPowerTest/make-table.py'),
                os.path.join(work, 'power.aml'), '--ssdt'], check=True)
accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
checks = []
logs = []


class Machine:
    def __init__(self, options):
        with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as file:
            file.write(('mode=text autologin=root ' + options + ' ' +
                        os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
        for suffix in ('.in', '.out'):
            path = os.path.join(work, 'serial' + suffix)
            if os.path.exists(path):
                os.remove(path)
            os.mkfifo(path)
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
            '-acpitable', 'file=' + os.path.join(work, 'power.aml'),
            '-serial', 'pipe:' + os.path.join(work, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(work, 'qemu-errors.log'), 'ab'))
        self.serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        self.received = bytearray()
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)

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

    def run(self, command, marker, seconds=30):
        start = len(self.received)
        for byte in (command + '; echo ' + marker + '-$?').encode() + b'\r':
            self.serial_in.write(bytes([byte]))
            time.sleep(0.01)
        # The marker followed by the status, not the echoed command line.
        pattern = re.compile(re.escape(marker).encode() + rb'-\d')
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None and not pattern.search(self.received, start):
            self.collect(0.2)
        self.collect(0.3)
        text = self.received[start:].decode('utf-8', 'replace')
        found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
        return text, found is not None and found.group(1) == '0'

    def log(self):
        return self.received.decode('utf-8', 'replace')

    def stop(self, name):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        os.close(self.serial_out)
        logs.append((name, self.received))


def listed(log, location, rest):
    return re.search(r'\[devices\] ' + re.escape(location) + r' [^\n]*: ' + rest, log) is not None


machine = Machine('')
shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
# The services start after the prompt; what is typed meanwhile may be lost.
machine.collect(10)
checks.append(('the shell runs', shell))
log = machine.log()
checks.append(('the namespace has its node', listed(log, 'LNXSYSTM:00', 'started')))
checks.append(('three batteries bound to battery', all(listed(log, 'PNP0C0A:%02x' % index, 'started, battery')
                                                      for index in range(3))))
checks.append(('the AC adapter bound to ac', listed(log, 'ACPI0003:00', 'started, ac')))
checks.append(('a thermal zone bound to thermal', listed(log, 'LNXTHERM:00', 'started, thermal')))
checks.append(('the fixed power button bound to button', listed(log, 'LNXPWRBN:00', 'started, button')))
checks.append(('the keyboard controller bound to i8042', listed(log, 'PNP0303:00', 'started, i8042')))
checks.append(('and its mouse port', listed(log, 'PNP0F13:00', 'started, i8042')))
checks.append(('the console\'s COM port bound to serial8250', listed(log, 'PNP0501:00', 'started, serial8250')))
checks.append(('the RTC bound to rtc-cmos', listed(log, 'PNP0B00:00', 'started, rtc-cmos')))
checks.append(('the HPET bound to hpet', listed(log, 'PNP0103:00', 'started, hpet')))
checks.append(('the Framework EC id bound to cros-ec-lpc', listed(log, 'FRMWC004:00', 'started, cros-ec-lpc')))
checks.append(('the processors bound to processor',
               re.search(r'\[devices\] (ACPI0007|LNXCPU):00 [^\n]*: started, processor', log) is not None))
if shell:
    text, ok = machine.run('devices tree', 'TREE')
    checks.append(('devices tree shows the ISA bridge started by isa-bridge', ok and 'driver isa-bridge' in text))
    # By its node number: the hardware data's name of it is its namespace
    # path (acpi/\_SB_.BAT0), which a shell would take the backslash of.
    battery = re.search(r'\[[^\]\s]+\] #(\d+)\s+driver battery', text)
    if battery is not None:
        text, ok = machine.run('devices show ' + battery.group(1), 'SHOW')
        checks.append(('a battery won by its PNP0C0A rule',
                       ok and re.search(r'won\s+battery by acpi:PNP0C0A \(vendor\+device\)', text) is not None))
        checks.append(('with its namespace path', re.search(r'acpi\.path: \\_SB_\.BAT', text) is not None))
        checks.append(('and its identifier', 'acpi:PNP0C0A' in text))
        checks.append(('and the device manager\'s name of it', 'acpi/PNP0C0A:' in text))
    else:
        checks.append(('a battery is in the tree', False))
    text, ok = machine.run('devices drivers', 'DRIVERS')
    checks.append(('the drivers list has battery with three devices',
                   ok and re.search(r'battery\s+acpi\s+\d+ rules\s+3 devices', text) is not None))
    text, ok = machine.run('powerstat', 'POWER', 60)
    checks.append(('powerstat lists the batteries', ok and 'Batteries:' in text and 'Batteries: none' not in text))
machine.stop('first boot')

machine = Machine('driver.disable=battery')
shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
machine.collect(10)
checks.append(('the shell runs with driver.disable=battery', shell))
log = machine.log()
checks.append(('the batteries are disabled, naming the option',
               listed(log, 'PNP0C0A:00', r'disabled \([^\n]*driver\.disable=battery')))
checks.append(('and the AC adapter still bound', listed(log, 'ACPI0003:00', 'started, ac')))
if shell:
    text, ok = machine.run('powerstat', 'POWER', 60)
    checks.append(('powerstat has no batteries', ok and 'Batteries: none' in text))
machine.stop('driver.disable=battery')

with open(os.path.join(work, 'serial.log'), 'wb') as output:
    for name, received in logs:
        output.write(b'===== ' + name.encode() + b'\n' + received)
failed = False
for name, passed in checks:
    print('[acpi-nodes] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[acpi-nodes] serial log in ' + os.path.join(work, 'serial.log'))
    print('ACPI NODES TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('ACPI NODES TEST PASSED')
