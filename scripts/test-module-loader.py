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
Module loader test (docs/architecture/module-loader.md): boots q35 twice
with the system disk's /lib/modules and checks through the serial shell
and the kernel log.

First boot, q35 with its standard display, an e1000 and the ICH9
SMBus:

- the loader is up (the export table and its interface version), the
  index is read and the boot pass loads bochs, e1000 and i801 for the
  devices there (coldplug) and the system class modules (framework-
  platform, amd-pmc), the network card configured, nothing else besides
  the boot set the UEFI loader brought (storage, USB, PS/2);
- drivers modules lists the index's modules as available;
- drivers load module-test: linked in the module area, its signature
  verified, its entry ran and read its relocated data (42), its back
  trace names its routines with the module ("[module-test]");
- module-test-unsigned loads with a warning (signatures are not
  required), module-test-bad-signature is refused (its signature does
  not verify), module-test-unknown-symbol is refused naming the symbol,
  module-test-outside-kpi is refused naming the unit outside the KPI;
  none of the refused is listed as loaded;
- drivers load usb-video: the camera driver's module links and
  registers its driver;
- a USB audio device plugged in through QEMU's monitor: the index's rule
  brings the usb-audio module, which binds the audio control interface.

Second boot, driver.require-signature and the USB audio device present
from the start: the boot pass loads usb-audio for it (coldplug) and its
node's [devices] line says it started with audio; the unsigned module
is refused.

    test-module-loader.py <esp-directory> <system-disk-image>
    test-module-loader.py --collect-rules <esp-directory> <system-disk-image> <module-list>

Exits with 0 when every check passed.

With --collect-rules it boots once, loads every module of the index
that is not a test module by name, and writes the rules their drivers
registered into the module list (kernel/modules.list), as the loader
names them ("a rule its index entry does not have"): the drivers' own
tables are the truth, as modpost takes Linux's aliases from them.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time

collect_rules = len(sys.argv) > 1 and sys.argv[1] == '--collect-rules'
if collect_rules:
    sys.argv.pop(1)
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

work = os.path.join(build_directory, 'module-loader-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copy(system_disk, os.path.join(work, 'system.img'))
checks = []


class Machine:
    def __init__(self, name, options, devices):
        self.name = name
        self.directory = os.path.join(work, name)
        os.makedirs(self.directory)
        shutil.copytree(esp_directory, os.path.join(self.directory, 'esp'))
        with open(os.path.join(self.directory, 'esp', 'FreePascalOS', 'options.txt'), 'w') as file:
            file.write(('mode=text autologin=root ' + options + ' ' +
                        os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.directory, 'serial' + suffix))
        self.monitor_path = os.path.join(self.directory, 'monitor.sock')
        accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.directory, 'esp'),
            '-drive', 'format=raw,snapshot=on,file=' + os.path.join(work, 'system.img'),
            '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
            '-device', 'usb-kbd,bus=xhci.0',
            '-audiodev', 'none,id=sound0'] + devices + [
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-monitor', 'unix:' + self.monitor_path + ',server,nowait',
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.directory, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()
        self.markers = 0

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

    def run(self, command, seconds=30):
        """Runs command in the shell: the text after it (the command's
        output and the log lines meanwhile) and whether it exited 0."""
        self.markers += 1
        marker = 'DONE' + str(self.markers)
        start = len(self.received)
        self.type_line(command + '; echo ' + marker + '-$?')
        self.wait_for(marker + '-', seconds, start)
        self.collect(0.5)
        text = self.received[start:].decode('utf-8', 'replace')
        found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
        return text, found is not None and found.group(1) == '0'

    def monitor(self, command):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(self.monitor_path)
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

    def log(self):
        return self.received.decode('utf-8', 'replace')

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.directory, 'serial.log'), 'wb') as output:
            output.write(self.received)


def check(name, passed):
    checks.append((name, bool(passed)))


def has(text, pattern):
    return re.search(pattern, text, re.M) is not None


def collect(module_list):
    machine = Machine('collect', '', [])
    if not (machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)):
        machine.stop()
        sys.exit('collect-rules: the shell did not start')
    text, ok = machine.run('drivers modules')
    names = re.findall(r'^(?:available|failed) (\S+) (?:demand|boot|system) ', text, re.M)
    rules = {}
    for name in names:
        text, ok = machine.run('drivers load ' + name, 60)
        if not ok:
            print('collect-rules: %s did not load' % name)
    # The whole log: the modules the boot set and the boot pass loaded (class boot and system, and
    # those a device asked for) said theirs there.
    for found in re.finditer(r'\[modules\] (\S+): driver .+? has rule (\S+) (\S+)( device)?, which its '
                             r'index entry does not have', machine.log()):
        line = 'rule %s %s%s' % (found.group(2), found.group(3), found.group(4) or '')
        if line not in rules.setdefault(found.group(1), []):
            rules[found.group(1)].append(line)
    machine.stop()
    with open(module_list) as stream:
        lines = stream.read().split('\n')
    # Each module's new rules go after its last entry or rule line.
    result = []
    current = None
    for index, line in enumerate(lines):
        words = line.split()
        if words[:1] == ['module']:
            current = words[1]
        if current in rules and line in rules[current]:
            rules[current].remove(line)
        result.append(line)
        following = lines[index + 1].split()[:1] if index + 1 < len(lines) else []
        if current in rules and words[:1] in (['entry'], ['rule']) and following not in (['entry'], ['rule']):
            result.extend(rules.pop(current))
    with open(module_list, 'w') as stream:
        stream.write('\n'.join(result))
    print('collect-rules: %d modules loaded, rules written to %s' % (len(names), module_list))
    shutil.rmtree(work, ignore_errors=True)
    sys.exit(0)


if collect_rules:
    collect(sys.argv[3])

# --- first boot ---------------------------------------------------------------

machine = Machine('first', '', [])
shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
check('the shell runs', shell)
log = machine.log()
check('the loader is up with the export table',
      has(log, r'\[modules\] the kernel exports \d+ symbols, interface [0-9A-F]{16}'))
check('the index is read', has(log, r'\[modules\] index: \d+ modules, \d+ rules'))
check('the boot pass ran', has(log, r'\[modules\] boot pass done'))
check('and loaded the modules of the machine\'s display, network card, SMBus host and TCO watchdog (coldplug)',
      has(log, r'\[modules\] bochs for 0000:00:01\.0, VGA compatible controller \(rule pci:v1234d1111\)') and
      has(log, r'\[modules\] linked bochs at ') and has(log, r'\[modules\] e1000 for 0000:\S+, Ethernet controller') and
      has(log, r'\[modules\] linked e1000 at ') and has(log, r'\[modules\] linked i801 at ') and
      has(log, r'\[modules\] linked lpc-ich at ') and has(log, r'\[modules\] linked itco-wdt at '))
check('and the network card works (its address configured)', machine.wait_for('eth0: configured', 60))
check('and the system class modules (the platform thread\'s providers, which no node names)',
      has(log, r'\[modules\] linked framework-platform at ') and has(log, r'\[modules\] linked msi-ec at ') and
      has(log, r'\[modules\] linked amd-pmc at ') and has(log, r'\[modules\] linked intel-pmc-core at ') and
      has(log, r'\[modules\] linked wdat-wdt at '))
check('the boot set linked from the loader\'s copies (storage, USB, PS/2)',
      has(log, r'\[modules\] linked ahci at .*, from the boot set') and
      has(log, r'\[modules\] linked usb-core at .*, a library of \d+ symbols, from the boot set') and
      has(log, r'\[bootset\] linked 8 of the 8 modules the loader passed'))
check('but no module that no device needs',
      not has(log, r'\[modules\] linked (?!bochs|e1000|i801|lpc-ich|itco-wdt|framework-platform|msi-ec|amd-pmc|intel-pmc-core|wdat-wdt|'
                   r'.*from the boot set)'))
if shell:
    text, ok = machine.run('drivers modules')
    check('drivers modules lists the index', ok and has(text, r'^available module-test disabled 0 rules') and
          has(text, r'^available usb-audio demand 1 rules'))

    text, ok = machine.run('drivers load module-test')
    check('module-test loads', ok and has(text, r'^loaded module-test'))
    check('linked in the module area with its signature verified',
          has(text, r'\[modules\] linked module-test at FFFFFFFF[C-F][0-9A-F]{7}, \d+ KiB, signature verified'))
    check('its entry ran and read its relocated data',
          has(text, r'\[modules\] module-test: the entry ran, its data reads 42'))
    check('its back trace names its routines with the module',
          has(text, r'#\d+ [0-9A-Fa-fx]+ Drivers\.ModuleTest\.WriteTraceFromModule\+0x[0-9A-F]+ \[module-test\]') and
          has(text, r'#\d+ [0-9A-Fa-fx]+ Drivers\.ModuleTest\.StartModuleTest\+0x[0-9A-F]+ \[module-test\]'))
    text, ok = machine.run('drivers load module-test')
    check('a second load is no new load', ok and not has(text, r'\[modules\] linked module-test'))

    text, ok = machine.run('drivers load module-test-unsigned')
    check('the unsigned module loads with a warning',
          ok and has(text, r'module-test-unsigned: not signed: loaded all the same') and
          has(text, r'linked module-test-unsigned at [0-9A-F]+, \d+ KiB, unsigned') and
          has(text, r'module-test: the entry ran, its data reads 42'))

    text, ok = machine.run('drivers load module-test-bad-signature')
    check('the module with a bad signature is refused',
          not ok and has(text, r'module-test-bad-signature refused: its signature does not verify') and
          not has(text, r'linked module-test-bad-signature'))

    text, ok = machine.run('drivers load module-test-unknown-symbol')
    check('the module using an unknown symbol is refused, naming it',
          not ok and has(text, r'module-test-unknown-symbol refused: it uses a symbol the kernel does not '
                               r'export \(MODULE_TEST_A_ROUTINE_NO_KERNEL_HAS\)'))

    text, ok = machine.run('drivers load module-test-outside-kpi')
    check('the module using a unit outside the KPI is refused, naming the unit',
          not ok and has(text, r'module-test-outside-kpi refused: it uses a unit outside the kernel programming '
                               r'interface \(PROCESSES\.INIT_\$\$_RUNINITIALPROGRAM\$\$LONGINT: unit PROCESSES\.INIT '
                               r'is not in the KPI\)'))

    text, ok = machine.run('drivers load usb-video')
    check('the camera driver\'s module loads', ok and has(text, r'linked usb-video at [0-9A-F]+, \d+ KiB, signature '
                                                                r'verified'))
    check('without a rule its index entry does not have', not has(text, r'usb-video: driver .* which its index'))

    text, ok = machine.run('drivers modules')
    check('drivers modules lists the loaded ones',
          ok and has(text, r'^loaded module-test FFFFFFFF[0-9A-F]{8} \d+ signed 0 drivers') and
          has(text, r'^loaded module-test-unsigned [0-9A-F]+ \d+ unsigned') and
          has(text, r'^loaded usb-video [0-9A-F]+ \d+ signed 1 drivers'))
    check('and the refused as failed',
          has(text, r'^failed module-test-bad-signature') and has(text, r'^failed module-test-unknown-symbol') and
          has(text, r'^failed module-test-outside-kpi'))
    text, ok = machine.run('drivers list')
    check('a driver from a module is a driver like the others', ok)

    start = len(machine.received)
    answer = machine.monitor('device_add usb-audio,bus=xhci.0,audiodev=sound0,id=hotaudio')
    check('QEMU plugged a USB audio device', 'Error' not in answer)
    machine.wait_for('[modules] linked usb-audio', 30, start)
    machine.collect(5)
    text = machine.received[start:].decode('utf-8', 'replace')
    check('the device brings its module by the index\'s rule',
          has(text, r'\[modules\] usb-audio for \S+, USB audio control \(rule usb:ic01isc01\)'))
    check('which links, signed', has(text, r'\[modules\] linked usb-audio at [0-9A-F]+, \d+ KiB, signature verified'))
    text, ok = machine.run('devices tree')
    check('and its driver binds the audio control interface', ok and has(text, r'driver audio'))
machine.stop()
first_log = os.path.join(machine.directory, 'serial.log')
check('no module registered a rule its index entry does not have',
      not has(machine.log(), r'which its index entry does not have'))

# --- second boot: signatures required, the audio device there from the start -----

machine = Machine('second', 'driver.require-signature',
                  ['-device', 'usb-audio,bus=xhci.0,audiodev=sound0'])
shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
check('the second boot\'s shell runs', shell)
log = machine.log()
check('signatures are required', has(log, r'\[modules\] the kernel exports .*; signatures required'))
check('the boot pass loads usb-audio for the device there (coldplug)',
      has(log, r'\[modules\] usb-audio for \S+, USB audio control \(rule usb:ic01isc01\)') and
      has(log, r'\[modules\] linked usb-audio at [0-9A-F]+, \d+ KiB, signature verified'))
check('and the interface\'s [devices] line says it started with audio',
      has(log, r'\[devices\] \d+-\d+:1\.0 \S+ USB audio control: started, audio'))
if shell:
    text, ok = machine.run('drivers load module-test-unsigned')
    check('the unsigned module is refused',
          not ok and has(text, r'module-test-unsigned refused: unsigned, and driver\.require-signature is set'))
    text, ok = machine.run('drivers load module-test')
    check('the signed one still loads', ok and has(text, r'its data reads 42'))
check('nor in the second boot', not has(machine.log(), r'which its index entry does not have'))
machine.stop()

failed = False
for name, passed in checks:
    print('[module-loader] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[module-loader] serial logs in ' + first_log + ' and ' + os.path.join(machine.directory, 'serial.log'))
    print('MODULE LOADER TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('MODULE LOADER TEST PASSED: %d checks' % len(checks))
