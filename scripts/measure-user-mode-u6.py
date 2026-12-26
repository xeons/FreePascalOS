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
The U6 measurements (docs/architecture/driver-framework-user-mode-u6.md):
the "later" rows of the user-mode design measured in QEMU under KVM (4
processors, QEMU's xHCI), in both modes where a path exists.

Boot 1, user mode (driver.test=usb): QEMU's USB audio device (46F4:0002)
driven by usbisotest from a host process, its audio period stream
(usbdrivertest audio: 5 ms periods, 2 queued, 10 s) idle and with burn
spinning on every processor: completions, missed packets, late
completions and the host's latency from a period's last packet to the
driver having it; processors busy and the host's processor time. Then
QEMU's USB stick (46F4:0001) unbound from usb-storage and read through
/dev/usb by libusb (libusbtest bulk-read: READ(10) of 4 KiB and of
64 KiB) when the libusb port is on the system disk.

Boot 2, kernel mode (no driver.test): the kernel's usb-audio driver
playing a 10 s tone (tone -d), processors busy, idle and under burn;
the USB stick read by usb-storage (dd, 4 KiB and 64 KiB blocks).

Prints every figure with the prefix "[u6] "; fails only when a
measurement could not be taken.

    measure-user-mode-u6.py <esp-directory> <system-disk-image>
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

PREFIX = '[u6] '
STICK_MEBIBYTES = 64


class Machine:
    def __init__(self, name, kernel_options, devices):
        self.work = os.path.join(build_directory, 'user-mode-u6-' + name)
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
        accelerator = ['-accel', 'kvm'] if os.access('/dev/kvm', os.W_OK) else []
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
        return not failed


def stick_image(machine):
    path = os.path.join(machine, 'stick.img')
    with open(path, 'wb') as stream:
        stream.truncate(STICK_MEBIBYTES * 1024 * 1024)
    return path


def devices_for(work):
    os.makedirs(work, exist_ok=True)
    return ['-audiodev', 'none,id=sound0', '-device', 'usb-audio,bus=xhci.0,audiodev=sound0',
            '-drive', 'if=none,id=stick,format=raw,file=' + stick_image(work),
            '-device', 'usb-storage,bus=xhci.0,drive=stick']


def say(text):
    print(PREFIX + text)
    sys.stdout.flush()


def busy_of(text):
    found = re.search(r'busy (\d+\.\d)% of (\d+)', text)
    return found.group(1) + '% of ' + found.group(2) if found else '?'


def host_log(machine, text, marker):
    output, ok = machine.run('log show -n 300 -g ' + text, marker, 30)
    return output


def host_cpu(machine, driver, marker):
    text, ok = machine.run('drivers', marker)
    line = ''
    for candidate in text.splitlines():
        if (' driver ' + driver + '  ') in candidate and 'removed' not in candidate:
            line = candidate
    found = re.search(r'host (\d+)', line)
    if not found:
        return None, 0
    text, ok = machine.run('ps -p ' + found.group(1) + ' -o cputimems', marker + 'P')
    numbers = re.findall(r'^\s*(\d+)\s*$', text, re.M)
    return found.group(1), int(numbers[-1]) if numbers else 0


def in_background(machine, command, marker):
    """Starts command in the background ("command & echo MARKER-$?")."""
    start = len(machine.received)
    machine.type_line(command + ' & echo ' + marker + '-$?')
    machine.wait_for(marker + '-', 10, start)
    machine.collect(1)


def audio_periods(machine, label, marker, burn):
    if burn:
        in_background(machine, 'burn -t 4 -s 14 > /dev/null', marker + 'B')
    host, before = host_cpu(machine, 'usbisotest', marker + 'H1')
    text, ok = machine.run('usbdrivertest audio 10', marker, 40)
    machine.collect(2)
    host, after = host_cpu(machine, 'usbisotest', marker + 'H2')
    found = None
    deadline = time.time() + 30
    while found is None and time.time() < deadline:
        log = host_log(machine, 'audio periods', marker + 'L')
        found = re.findall(r'usbisotest: audio periods: [^\r\n]*', log)
        found = found[-1] if found else None
        if found is None:
            machine.collect(2)
    say('%s: %s; processors %s; usbisotest\'s host %d processor ms' %
        (label, found.replace('usbisotest: ', '') if found else 'no figures', busy_of(text), after - before))
    if burn:
        machine.collect(6)
    return found is not None


def user_mode():
    work = os.path.join(build_directory, 'user-mode-u6-user')
    shutil.rmtree(work, ignore_errors=True)
    machine = Machine('user', 'driver.test=usb', devices_for(work + '-devices'))
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('user mode')
    machine.check('usbisotest runs', machine.wait_for('usbisotest runs in process', 60))
    output = ''
    deadline = time.time() + 60
    while 'usbisotest: done' not in output and time.time() < deadline:
        output = host_log(machine, 'usbisotest', 'LOG1')
        machine.collect(2)
    machine.check('usbisotest\'s start stream finished', 'usbisotest: done' in output)
    text, ok = machine.run('usbdrivertest busy 10', 'IDLE', 30)
    say('user mode, idle: processors %s' % busy_of(text))
    machine.check('the audio periods, idle', audio_periods(machine, 'USB audio periods in user mode, idle', 'AUD1',
                                                           False))
    machine.check('the audio periods, under burn',
                  audio_periods(machine, 'USB audio periods in user mode, burn on 4 processors', 'AUD2', True))
    text, ok = machine.run('ls /usr/local/bin/libusbtest', 'LIBUSB', 10)
    if not ok:
        say('bulk through /dev/usb: not measured (the libusb port is not on this system disk)')
    else:
        tree, ok = machine.run('devices tree', 'TREE')
        node = re.search(r'\[([^\]]+)\] #\d+  driver usb-storage', tree)
        machine.check('the stick is driven by usb-storage', node is not None)
        if node:
            text, ok = machine.run('devices unbind -y ' + node.group(1), 'UNBIND', 30)
            machine.check('devices unbind takes it from usb-storage', ok)
            # 4 KiB commands read 8 MiB: in QEMU each command costs a
            # stall recovery of the endpoint's read-ahead (about 11 ms,
            # see the U6 note), so 64 MiB would take over three minutes.
            for size, mebibytes in ((4096, 8), (65536, STICK_MEBIBYTES)):
                text, ok = machine.run('libusbtest bulk-read 46f4:0001 %d %d' % (mebibytes, size),
                                       'BULK%d' % size, 120)
                found = re.search(r'libusbtest: bulk-read: [^\r\n]*', text)
                say('USB stick through libusb in user mode, READ(10) of %d bytes: %s' %
                    (size, found.group(0).replace('libusbtest: ', '') if found else 'failed'))
                machine.check('the stick read through libusb (%d)' % size, ok and found is not None)
    machine.stop()
    return machine.report('user mode')


def kernel_mode():
    work = os.path.join(build_directory, 'user-mode-u6-kernel')
    shutil.rmtree(work, ignore_errors=True)
    machine = Machine('kernel', '', devices_for(work + '-devices'))
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('kernel mode')
    machine.collect(5)
    boot = machine.text()
    audio = re.search(r'USB audio on [^\r\n]*', boot)
    machine.check('the kernel\'s usb-audio drives QEMU\'s USB audio device', audio is not None)
    text, ok = machine.run('ls /dev', 'DEV')
    outputs = sorted(set(re.findall(r'\b(audio\d+)\b', text)))
    disks = sorted(set(re.findall(r'\b(disk\d+)\b', text)))
    text, ok = machine.run('usbdrivertest busy 10', 'IDLE', 30)
    say('kernel mode, idle: processors %s' % busy_of(text))
    device = None
    for name in outputs:
        info, ok = machine.run('soundinfo /dev/' + name, 'INFO' + name, 15)
        if 'USB' in info or 'usb' in info:
            device = '/dev/' + name
    if device is None and outputs:
        device = '/dev/' + outputs[-1]
    machine.check('an audio output for the USB device (%s)' % device, device is not None)
    if device:
        for burn in (False, True):
            label = 'burn on 4 processors' if burn else 'idle'
            if burn:
                in_background(machine, 'burn -t 4 -s 14 > /dev/null', 'BURN')
            in_background(machine, 'tone -d %s 440 11' % device, 'TONE' + label[:4])
            text, ok = machine.run('usbdrivertest busy 10', 'TBUSY' + label[:4], 30)
            say('USB audio playing in kernel mode (usb-audio, tone at 48 kHz), %s: processors %s' %
                (label, busy_of(text)))
            machine.collect(6)
    stick = None
    for name in disks:
        info, ok = machine.run('head -c 0 /dev/%s; devices find %s' % (name, name), 'D' + name, 15)
        if 'usb-storage' in info or '46F4:0001' in info:
            stick = '/dev/' + name
    if stick is None and disks:
        stick = '/dev/' + disks[-1]
    for size in (4096, 65536):
        count = STICK_MEBIBYTES * 1024 * 1024 // size
        text, ok = machine.run('dd if=%s of=/dev/null bs=%d count=%d' % (stick, size, count), 'DD%d' % size, 120)
        found = re.search(r'(\d+) bytes copied, (\d+)\.(\d+) s', text)
        if found:
            milliseconds = int(found.group(2)) * 1000 + int(found.group(3))
            say('USB stick through usb-storage in kernel mode (%s), dd of %d-byte blocks: %d MiB in %d ms '
                '(%.1f MB/s)' % (stick, size, STICK_MEBIBYTES, milliseconds,
                                 int(found.group(1)) / max(1, milliseconds) / 1000.0))
        else:
            say('USB stick in kernel mode, dd of %d-byte blocks: failed' % size)
        machine.check('the stick read in kernel mode (%d)' % size, found is not None)
    machine.stop()
    return machine.report('kernel mode')


passed = user_mode()
passed = kernel_mode() and passed
if not passed:
    print('U6 MEASUREMENTS FAILED')
    sys.exit(1)
print('U6 MEASUREMENTS DONE')
