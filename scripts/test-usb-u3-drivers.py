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
USB drivers new in U3, in QEMU (docs/architecture/driver-framework-user-mode-u3.md).

USB serial (usb-serial): QEMU's usb-serial (an FTDI FT232BM, 0403:6001)
on a socket this script holds, plugged in once the shell runs:

  - the driver index has usb-serial; the adapter's interface is bound
    to it and its port is /dev/serialN, listed by serial as USB FTDI;
  - serial set and show (115200 8N1, the modem lines);
  - serial send: the text arrives on the socket; serial echo: what the
    script sends comes back, 4 KiB of it;
  - the driver crashing every 2 s (drivers inject): the port stays
    serialN, sends keep arriving;
  - unplugged while open: the port leaves /dev, the ledger finds nothing
    left of usb-serial.

    test-usb-u3-drivers.py <esp-directory> <system-disk-image>

ACCEL=kvm runs it under KVM (TCG otherwise). The serial logs stay in
build/<arch>/usb-u3-driver-test-*/serial.log when a check fails.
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

PREFIX = '[usb-u3-drivers] '


class Machine:
    def __init__(self, name, kernel_options, devices):
        self.work = os.path.join(build_directory, 'usb-u3-driver-test-' + name)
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
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '2G', '-smp', '4'] + accelerator + [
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


class SocketEnd:
    """The host's end of a QEMU chardev socket (the adapter's line)."""

    def __init__(self, path):
        self.path = path
        self.connection = None
        self.received = bytearray()

    def connect(self, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.connection.connect(self.path)
                self.connection.setblocking(False)
                return True
            except OSError:
                self.connection = None
                time.sleep(0.2)
        return False

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                chunk = self.connection.recv(65536)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.02)

    def send(self, data):
        self.connection.setblocking(True)
        self.connection.sendall(data)
        self.connection.setblocking(False)


def serial_port_of(text):
    found = re.search(r'(serial\d+)\s+USB FTDI', text)
    return found.group(1) if found else None


def run_serial():
    machine = None
    work = os.path.join(build_directory, 'usb-u3-driver-test-serial')
    line_path = os.path.join('/tmp', 'fpos-u3-serial-%d.sock' % os.getpid())
    if os.path.exists(line_path):
        os.unlink(line_path)
    machine = Machine('serial', '', ['-chardev', 'socket,id=line,path=' + line_path + ',server=on,wait=off'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('usb-serial')
    line = SocketEnd(line_path)
    machine.check('the adapter\'s line is the script\'s', line.connect())

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists usb-serial, user mode', ok and re.search(r'usb-serial 1\.0\.0  user mode only', text))
    plugged = len(machine.received)
    machine.monitor('device_add usb-serial,chardev=line,bus=xhci.0,id=ftdi')
    machine.collect(6)
    text, ok = machine.run('serial list', 'LIST1')
    port = serial_port_of(text)
    machine.check('the FTDI adapter is a serial port (' + (port or 'none') + ')', ok and port is not None)
    machine.check('its interface driven from user mode by usb-serial',
                  re.search(r'\[relay\] usb:[^\r\n]* is driven from user mode by usb-serial', machine.text(plugged)))
    if port is None:
        machine.stop()
        line.connection.close()
        return machine.report('usb-serial')

    text, ok = machine.run('serial set %s 115200 8N1 noflow' % port, 'SET')
    machine.check('serial set 115200 8N1', ok)
    text, ok = machine.run('serial show ' + port, 'SHOW')
    machine.check('serial show has its settings and lines', ok and '115200 8N1' in text and 'lines:' in text)
    print(PREFIX + 'serial show: ' + ' | '.join(l.strip() for l in text.splitlines()[1:4]))

    text, ok = machine.run('serial send %s hello-from-u3' % port, 'SEND')
    line.pump(2)
    machine.check('serial send: the text arrives on the line', ok and b'hello-from-u3\n' in line.received)

    payload = bytes((index * 7 + 3) % 251 for index in range(4096))
    command = 'serial echo -c %d %s' % (len(payload), port)
    start = machine.start_command(command, 'ECHO')
    machine.collect(2)
    line.received.clear()
    for offset in range(0, len(payload), 512):
        line.send(payload[offset:offset + 512])
        line.pump(0.05)
    end = time.time() + 30
    while time.time() < end and len(line.received) < len(payload):
        line.pump(0.5)
    machine.collect(2)
    machine.check('serial echo: 4 KiB sent come back in order (%d bytes)' % len(line.received),
                  bytes(line.received[:len(payload)]) == payload)
    machine.check('serial echo ends', machine.finished('ECHO', start, command) is True)

    text, ok = machine.run('drivers inject usb-serial crash-every=2', 'INJECT')
    machine.check('crash-every injected into usb-serial', ok)
    line.received.clear()
    sent = 0
    for index in range(6):
        text, ok = machine.run('serial send %s crash-%d' % (port, index), 'CRASH%d' % index, 20)
        sent += 1 if ok else 0
        machine.collect(1)
    line.pump(2)
    arrived = sum(1 for index in range(6) if ('crash-%d\n' % index).encode() in line.received)
    machine.run('drivers inject usb-serial clear', 'CLEAR')
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('usb-serial restarted and runs (' + relay_line(text, 'usb-serial').strip() + ')',
                  restarts_of(text, 'usb-serial') >= 2 and 'running' in relay_line(text, 'usb-serial'))
    machine.check('sends while it crashes (%d of 6 arrived, %d succeeded)' % (arrived, sent), arrived >= 4)
    text, ok = machine.run('serial list', 'LIST2')
    machine.check('the port stayed ' + port, serial_port_of(text) == port)

    command = 'serial echo -c 100000 ' + port
    start = machine.start_command(command, 'OPEN')
    machine.collect(2)
    removal = len(machine.received)
    machine.monitor('device_del ftdi')
    machine.wait_for('OPEN-', 30, start)
    machine.collect(3)
    machine.check('an open port unplugged: the program ends', machine.finished('OPEN', start, command) is not None)
    removed = machine.text(removal)
    machine.check('the relay is told it went', re.search(r'\[relay\] usb-serial: usb:[^\r\n]* was removed', removed))
    machine.check('the ledger finds nothing left of usb-serial after its removal',
                  re.search(r'\[ledger\] [^\r\n]*\(usb-serial\): nothing left after its removal', removed) and
                  'left after its removal:' not in removed)
    text, ok = machine.run('serial list', 'LIST3')
    machine.check('the port left /dev', port not in text)
    machine.stop()
    line.connection.close()
    os.unlink(line_path)
    return machine.report('usb-serial')


sections = {'serial': run_serial}
wanted = os.environ.get('U3_TESTS', ','.join(sections)).split(',')
passed = True
for name in wanted:
    passed = sections[name]() and passed
if not passed:
    print('USB U3 DRIVER TEST FAILED')
    sys.exit(1)
print('USB U3 DRIVER TEST PASSED')
