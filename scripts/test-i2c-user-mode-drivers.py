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
User-mode I2C, GPIO, ACPI and HID sensor drivers in QEMU
(docs/architecture/driver-framework-user-mode-u4.md).

QEMU's q35 has an ICH9 SMBus (00:1f.3, the i801 driver) with SMBus
EEPROMs at 50-57; the test adds QEMU's i2c-ddc (an EDID) at 58 and an
SSDT (tools/I2cUserModeTest/i2c-test-devices.asl, compiled with iasl):
the GPIO simulator, the i2ctest device at 50 and an atmel,24c02 at 58.
The boot (driver.test=i2c,gpio,hid-virtual) checks:

  - drivers index: at24 and i2ctest (user mode only), hid-sensor-hub
    (dual mode, in user mode);
  - i2ctest through every grant: SMBus byte data written and read back,
    a plain I2C transfer refused (the i801 has none), the GpioIo line
    driven, the GpioInt line read refused and connected, its interrupts
    when the simulator pulls the line, TSTM granted, SECR and _STA
    refused, _DSM function 1 granted and 2 refused, power D3 and D0, a
    Notify (TST0, 0x80) delivered;
  - at24 on the i2c-ddc: /dev/nvmemN's size, the EDID header, a read
    across the end, a write refused; reads alike while at24 crashes
    every 2 s; devices restart and unbind/bind of its node;
  - the virtual sensor hub's ambient light sensor through hid-sensor-hub
    in user mode: on, readings in powerstat, still after crash-every;
  - its accelerometer (report 4): on with the hub's 100 ms, an IIO
    device accel_3d with in_accel_scale 0.009806650 (thousandths of g),
    the identity mount matrix (no firmware or hwdb entry in QEMU) and
    raw axes that move, the display upright (y about -1000);
  - drivers shows the I2C and HID counters and grant kinds; the ledger
    finds nothing left after an unbind.

The second boot (driver.mode=hid-sensor-hub:kernel) has the kernel's
build drive the virtual hub: the light sensor and the accelerometer.

The third boot has another SSDT (tools/I2cUserModeTest/
i2c-address-devices.asl) for chips of several addresses (protocol
1.7): a 24c04 at 56 claims 57 too and reads 512 bytes, the second bank
at 57; a 24c04 at 53 is refused 54, which a 24c02 has (ErrorBusy).

    test-i2c-user-mode-drivers.py <esp-directory> <system-disk-image>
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
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

PREFIX = '[i2c-user-mode-drivers] '
ERROR_BUSY = 16  # Abi.SystemCalls.inc's ErrorBusy


def compile_table(name='i2c-test-devices'):
    """The SSDT, compiled with iasl into the build directory."""
    source = os.path.join(ROOT, 'tools', 'I2cUserModeTest', name + '.asl')
    output = os.path.join(build_directory, name)
    if shutil.which('iasl') is None:
        print(PREFIX + 'FAIL: iasl (acpica) is needed to compile ' + source)
        sys.exit(1)
    subprocess.run(['iasl', '-p', output, source], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return output + '.aml'


class Machine:
    def __init__(self, name, kernel_options, devices, table):
        self.work = os.path.join(build_directory, 'i2c-user-mode-driver-test-' + name)
        shutil.rmtree(self.work, ignore_errors=True)
        os.makedirs(self.work)
        shutil.copytree(esp_directory, os.path.join(self.work, 'esp'))
        with open(os.path.join(self.work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write(('mode=text autologin=root ' + kernel_options + ' ' +
                           os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(system_disk, os.path.join(self.work, 'system.img'))
        shutil.copy(firmware_variables, os.path.join(self.work, 'vars.fd'))
        shutil.copy(table, os.path.join(self.work, 'devices.aml'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.work, 'serial' + suffix))
        self.monitor_path = os.path.join(self.work, 'monitor.sock')
        accelerator = (['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK)
                       else [])
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '4'] + accelerator + [
            '-acpitable', 'file=' + os.path.join(self.work, 'devices.aml'),
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(self.work, 'system.img'),
            '-device', 'i2c-ddc,bus=i2c,address=0x58'] + devices + [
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
    for line in text.splitlines():
        if (' driver ' + driver + '  ') in line and 'removed' not in line:
            return line
    return ''


def restarts_of(text, driver):
    found = re.search(r'restarts (\d+)', relay_line(text, driver))
    return int(found.group(1)) if found else -1


def node_of(machine, driver, tag):
    text, ok = machine.run('devices tree', tag)
    found = re.search(r'\[([^\]]+)\] #\d+  driver ' + re.escape(driver), text)
    return found.group(1) if found else None


def driver_log(machine, prefix, tag):
    """The driver hosts' messages starting with prefix (the log service
    keeps a host's standard error)."""
    text, ok = machine.run("log show -g '" + prefix + "'", tag, 30)
    return text


def sensor_attribute(text, name):
    match = re.search(r'^\s*' + re.escape(name) + r':[ \t]*([^\r\n]*)', text, re.M)
    return match.group(1).strip() if match else None


def check_accelerometer(machine, tag):
    """The accelerometer's IIO device in the sensors class: its scale,
    mount matrix and readings, which move."""
    text, ok = machine.run('devices find "Sensor"', 'SENSORS' + tag)
    found = re.search(r'[^\n]*accel_3d[^\n]*\[(class/\d+)\]', text)
    machine.check('the accelerometer is a sensor class device (accel_3d)', found is not None)
    if found is None:
        return
    first, ok = machine.run('devices show ' + found.group(1), 'ACCEL1' + tag)
    machine.check('it has in_accel_scale 0.009806650 (thousandths of g)',
                  sensor_attribute(first, 'in_accel_scale') == '0.009806650')
    machine.check('the identity mount matrix, there being no firmware or hwdb entry',
                  sensor_attribute(first, 'in_accel_mount_matrix') == '1, 0, 0; 0, 1, 0; 0, 0, 1' and
                  sensor_attribute(first, 'mount_matrix_source') == 'default')
    y = sensor_attribute(first, 'in_accel_y_raw')
    machine.check('the display upright (in_accel_y_raw %s)' % y, y is not None and re.match(r'-99\d$', y))
    machine.collect(1)
    second, ok = machine.run('devices show ' + found.group(1), 'ACCEL2' + tag)
    values = [(sensor_attribute(text, 'in_accel_x_raw'), sensor_attribute(text, 'in_accel_z_raw'))
              for text in (first, second)]
    machine.check('its readings move (%s)' % values, values[0] != values[1])


def run_user_mode(table):
    machine = Machine('main', 'driver.test=i2c,gpio,hid-virtual', [], table)
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('user mode')
    log = machine.text()
    machine.check('the i801 SMBus host is driven', 'Intel SMBus host 00:1F.3 (8086:2930)' in log)
    machine.check('the GPIO simulator is there', 'GPIO simulator' in log)

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists at24, user mode only', ok and re.search(r'at24 1\.0\.0  user mode only', text))
    machine.check('and the i2ctest test driver', re.search(r'i2ctest 1\.0\.0  user mode only, test', text))
    machine.check('and hid-sensor-hub, dual mode in user mode',
                  re.search(r'hid-sensor-hub 1\.1\.0  dual mode, runs in user mode', text))

    machine.check('i2ctest runs', machine.wait_for('i2ctest runs in process', 60))
    machine.collect(3)
    log = driver_log(machine, 'i2ctest:', 'LOG1')
    for expected, name in (
            ('i2ctest: smbus byte data 5A', 'SMBus: a byte written at command 10 reads back'),
            ('i2ctest: plain I2C transfer: error 95', 'a plain I2C transfer is refused: the i801 has none'),
            ('i2ctest: gpio 0 output 1 reads 1', 'the GpioIo line driven high reads high'),
            ('i2ctest: gpio 1 is an interrupt line: read refused (error 13)', 'the GpioInt line is no I/O line'),
            ('i2ctest: gpio interrupt connected', 'the GpioInt line connected as an interrupt object'),
            ('i2ctest: TSTM 1005', 'a granted method (TSTM) is evaluated'),
            ('i2ctest: SECR refused (error 13)', 'a method not granted is refused'),
            ('i2ctest: _STA refused (error 13)', 'the kernel\'s methods are refused'),
            ('i2ctest: _DSM 1 11', 'a granted _DSM function is called'),
            ('i2ctest: _DSM 2 refused (error 13)', 'a _DSM function not granted is refused'),
            ('i2ctest: power D3 0, D0 0', 'its power state is set'),
            ('i2ctest: notification 80', 'its Notify is delivered')):
        machine.check(name, expected in log)

    for value in (1, 0, 1):
        machine.run('i2cdrivertest gpio 1 %d' % value, 'PULL%d' % value)
    machine.collect(1)
    machine.check('the simulator\'s pulls come to i2ctest as interrupts',
                  'i2ctest: gpio interrupt (2 so far)' in driver_log(machine, 'i2ctest: gpio interrupt', 'LOG2'))
    text, ok = machine.run('i2cdrivertest counters', 'COUNTERS')
    machine.check('its class device counts them', ok and re.search(r'interrupts [2-9]', text))
    machine.check('and the notification', re.search(r'notifications [1-9]', text))

    machine.check('at24 runs', machine.wait_for('at24 runs in process', 60))
    machine.check('at24 reads the 24c02 through SMBus I2C block reads',
                  re.search(r'at24: 256 byte 24c02 EEPROM, read-only \(smbus-i2c-block',
                            driver_log(machine, 'at24:', 'LOG3')))
    text, ok = machine.run('i2cdrivertest nvmem', 'NVMEM')
    machine.check('/dev/nvmemN is 256 bytes', ok and re.search(r'size 256', text))
    machine.check('it holds the EDID header', 'first 16 bytes: 00 FF FF FF FF FF FF 00' in text)
    machine.check('a read across its end stops at it', 'across the end: 10 bytes' in text)
    machine.check('a read at its end reads nothing', 'at the end: 0 bytes' in text)
    machine.check('a write is refused (read only)', 'write: error 30' in text)

    text, ok = machine.run('drivers', 'DRIVERS0')
    machine.check('drivers shows the I2C device\'s counters', re.search(r'I2C device \(node \d+\): \d+ transfers', text))
    machine.check('and the grant kinds', 'grants: I2C, GPIO, ACPI' in text or 'grants: interrupts, I2C, GPIO, ACPI' in text)

    text, ok = machine.run('drivers inject at24 crash-every=2', 'INJECT1')
    machine.check('crash-every injected into at24', ok)
    text, ok = machine.run('i2cdrivertest nvmem-loop 60', 'LOOP', 120)
    machine.run('drivers inject at24 clear', 'CLEAR1')
    machine.check('reads stay alike while at24 crashes every 2 s', ok and 'nvmem-loop: 60 of 60 reads alike' in text)
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS1')
    machine.check('at24 restarted and runs (' + relay_line(text, 'at24').strip() + ')',
                  restarts_of(text, 'at24') >= 2 and 'running' in relay_line(text, 'at24'))

    node = node_of(machine, 'at24', 'TREE1')
    machine.check('the EEPROM\'s node is bound to at24', node is not None)
    if node:
        node = "'" + node + "'"
        text, ok = machine.run('devices show ' + node, 'SHOW')
        machine.check('devices show tells the grant', 'Its grant reaches: I2C' in text)
        text, ok = machine.run('devices restart --yes ' + node, 'RESTART')
        machine.check('devices restart restarts at24', ok)
        machine.wait_for('at24 runs in process', 30, len(machine.received) - 2000)
        text, ok = machine.run('i2cdrivertest nvmem', 'NVMEM2')
        machine.check('and it reads again', ok and '00 FF FF FF FF FF FF 00' in text)
        start = len(machine.received)
        text, ok = machine.run('devices unbind --yes ' + node, 'UNBIND', 40)
        machine.check('devices unbind stops at24', ok)
        machine.collect(3)
        machine.check('the ledger finds nothing left of at24',
                      re.search(r'\[ledger\] [^\r\n]*\(at24\): nothing left', machine.text(start)) and
                      'left after its removal:' not in machine.text(start))
        text, ok = machine.run('devices bind ' + node, 'BIND', 40)
        machine.check('devices bind starts it again', ok and machine.wait_for('at24 runs in process', 30, start))
        text, ok = machine.run('i2cdrivertest nvmem', 'NVMEM3')
        machine.check('and it reads', ok and '00 FF FF FF FF FF FF 00' in text)

    hub = node_of(machine, 'hid-sensor-hub', 'TREE2')
    machine.check('the virtual sensor hub\'s node is bound to hid-sensor-hub', hub is not None)
    # Built in, it is bound at boot in kernel mode (the sub-node is there
    # before the index) and restarted in user mode once the index is
    # complete; as a module (the default) it loads in the boot pass, after
    # the index, and binds in user mode at once.
    running = machine.wait_for('hid-sensor-hub runs in process', 60)
    restarted = 'hid-sensor-hub runs in the other mode now: restarted' in machine.text()
    linked = re.search(r'\[modules\] linked hid-sensor-hub ', machine.text()) is not None
    machine.check('the hub is driven in user mode: bound there by its module, or restarted there',
                  running and (linked or restarted))
    machine.check('hid-sensor-hub runs', running)
    machine.collect(2)
    log = driver_log(machine, 'hid-sensor-hub:', 'LOG4')
    machine.check('it finds and turns on the hub\'s light sensor',
                  'hid-sensor-hub: ambient light sensor (report 3), 479-byte descriptor: on (0)' in log)
    machine.check('its readings come', re.search(r'hid-sensor-hub: \d+ lux', log))
    machine.check('and its accelerometer, the hub\'s interval kept',
                  'hid-sensor-hub: accel_3d (report 4), 479-byte descriptor: on (0), every 100 ms, '
                  'scale 0.009806650' in log)
    machine.check('the accelerometer\'s readings come', re.search(r'hid-sensor-hub: accel_3d x -?\d+ y -99\d z \d+', log))
    check_accelerometer(machine, 'U')
    text, ok = machine.run('powerstat', 'POWER1')
    machine.check('the ambient light has readings (' + ' '.join(re.findall(r'Ambient light: [^\r\n]*', text)) + ')',
                  re.search(r'Ambient light: 3\d\d', text))
    machine.run('drivers inject hid-sensor-hub crash-every=2', 'INJECT2')
    machine.collect(7)
    machine.run('drivers inject hid-sensor-hub clear', 'CLEAR2')
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS2')
    restarts_before = restarts_of(text, 'hid-sensor-hub')
    machine.check('drivers shows the HID collection\'s counters', re.search(r'HID collection \(node \d+\)', text))
    machine.check('hid-sensor-hub restarted and runs (' + relay_line(text, 'hid-sensor-hub').strip() + ')',
                  restarts_of(text, 'hid-sensor-hub') >= 2 and 'running' in relay_line(text, 'hid-sensor-hub'))
    first, ok1 = machine.run('powerstat', 'POWER2')
    machine.collect(1)
    second, ok2 = machine.run('powerstat', 'POWER3')
    readings = re.findall(r'Ambient light: ([^\r\n]*)', first + second)
    machine.check('the light sensor kept its place and its readings move (' + ' / '.join(readings) + ')',
                  len(readings) >= 2 and readings[0] != readings[-1])
    # Suspend to idle: the user-mode hub is told before programs freeze
    # (its sensors powered off, as the kernel build's PowerEvent and
    # Linux's hid_sensor_suspend) and after they thaw (on again).
    start = len(machine.received)
    text, ok = machine.run('suspend --idle --wake-after-ms 1500', 'SUSPEND1', 60)
    machine.check('suspend to idle and back with the hub in user mode',
                  machine.wait_for('woke from suspend to idle after', 30, start))
    machine.check('the relay suspended its host before the freeze',
                  re.search(r'\[relay\] system suspend: (\d+) of \1 driver hosts suspended their devices',
                            machine.text(start)) is not None)
    machine.collect(3)
    log = driver_log(machine, 'hid-sensor-hub: ', 'LOG5')
    machine.check('hid-sensor-hub powered its sensors off for the suspend',
                  'hid-sensor-hub: system suspend: 2 sensors powered off (D4, no events)' in log)
    machine.check('and on again after the resume',
                  'hid-sensor-hub: resume: 2 sensors powered on again (full power, all events)' in log)
    text, ok = machine.run('drivers', 'DRIVERS3')
    machine.check('hid-sensor-hub was not restarted by the suspend (' + relay_line(text, 'hid-sensor-hub').strip() + ')',
                  restarts_of(text, 'hid-sensor-hub') == restarts_before and
                  'running' in relay_line(text, 'hid-sensor-hub'))
    first, ok1 = machine.run('powerstat', 'POWER4')
    machine.collect(1)
    second, ok2 = machine.run('powerstat', 'POWER5')
    readings = re.findall(r'Ambient light: ([^\r\n]*)', first + second)
    machine.check('the light sensor reads again after the resume (' + ' / '.join(readings) + ')',
                  len(readings) >= 2 and readings[0] != readings[-1])
    machine.check('no checking mode check failed', 'CHECK FAILED' not in machine.text())
    machine.stop()
    return machine.report('user mode')


def run_kernel_mode(table):
    machine = Machine('kernel', 'driver.test=hid-virtual driver.mode=hid-sensor-hub:kernel', [], table)
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('kernel mode')
    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('driver.mode= puts hid-sensor-hub in kernel mode',
                  ok and 'hid-sensor-hub 1.1.0  dual mode, runs in kernel mode' in text)
    machine.check('the kernel build turns the light sensor on',
                  re.search(r'\[light\] virtual-sensor-hub: ambient light sensor \(report 3\): on', machine.text()))
    machine.collect(2)
    text, ok = machine.run('powerstat', 'POWER')
    machine.check('the ambient light has readings', re.search(r'Ambient light: 3\d\d', text))
    machine.check('the kernel build turns the accelerometer on, the hub\'s interval kept',
                  re.search(r'\[accel\] virtual-sensor-hub: accel_3d \(report 4\): on, every 100 ms', machine.text()))
    check_accelerometer(machine, 'K')
    listed = '\n'.join(line for line in machine.run('drivers index', 'INDEX2')[0].splitlines()
                       if not line.lstrip().startswith('['))
    machine.check('i2ctest is left out without driver.test=i2c', 'i2ctest' not in listed)
    machine.stop()
    return machine.report('kernel mode')


def run_addresses(table):
    """at24 on chips of several addresses (protocol 1.7)."""
    machine = Machine('addresses', '', [], table)
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('several addresses')
    machine.check('at24 runs', machine.wait_for('at24 runs in process', 60))
    machine.collect(3)
    boot = machine.text()
    machine.check('the 24c04 at 56 claims its second address, 57',
                  re.search(r"\[relay\] [^\r\n]*: the chip's 2 addresses claimed, 0x56 to 0x57", boot))
    machine.check('the 24c04 at 53 is refused 54, the 24c02\'s',
                  re.search(r"\[relay\] [^\r\n]*: address 0x54 of the chip is another device's on its bus: refused", boot))
    log = driver_log(machine, 'at24:', 'ALOG')
    machine.check('at24 drives the 24c04 over both addresses',
                  re.search(r'at24: 512 byte 24c04 EEPROM, read-only \(smbus-i2c-block, first byte [0-9A-F]{2}, '
                            r'addresses 56h to 57h\)', log))
    machine.check('and the 24c02 at 54', re.search(r'at24: 256 byte 24c02 EEPROM', log))
    machine.check('the 24c04 at 53 does not start: its second address is taken',
                  re.search(r'at24: 24c04 takes 2 addresses; claiming them failed \(error %d\)' % ERROR_BUSY, log))
    text, ok = machine.run('i2cdrivertest nvmems', 'NVMEMS')
    machine.check('a 512-byte /dev/nvmemN, read in its second bank',
                  ok and re.search(r'size 512, at 256: 4 bytes( [0-9A-F]{2}){4}', text))
    machine.check('and the 256-byte one', re.search(r'size 256\s*$', text, re.M))
    machine.check('two that read (the refused chip\'s class device has no driver: ErrorNoDevice)',
                  len(re.findall(r'/dev/nvmem\d+ size \d+', text)) == 2 and
                  re.search(r'/dev/nvmem\d+ size -19', text))
    machine.check('the refused chip\'s start goes up the recovery ladder and is marked failed, as a probe failing '
                  'with EBUSY stays unbound', machine.wait_for('(driver at24) failed too often and is marked failed', 40))
    machine.stop()
    return machine.report('several addresses')


table = compile_table()
passed = run_user_mode(table)
passed = run_kernel_mode(table) and passed
passed = run_addresses(compile_table('i2c-address-devices')) and passed
if not passed:
    print('I2C USER-MODE DRIVER TEST FAILED')
    sys.exit(1)
print('I2C USER-MODE DRIVER TEST PASSED')
