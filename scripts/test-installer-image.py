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
Installer image test (make installer-image-test): boots the installer
image (make installer-image) as a USB disk on QEMU's xHCI controller,
with an internal disk (virtio, an ext4 volume labelled INTERNAL) beside
it, twice:

  * graphical (the image's own options, live autologin=live): the live
    volume gets its memory overlay, the internal disk is not mounted, the
    live user is logged in by itself, the desktop starts
    /bin/liveinstaller (Desktop/StartupPrograms), which starts the
    installer, or says it is not on the image (until the installer
    program is: either line passes, and the test says which); a file
    written on the live system reads back; the package cache and the
    boot files are there;
  * text mode, from a copy of the image whose options.txt adds
    mode=text and firstboot (and without the boot menu): the console's
    liveinstaller --console offers setup (or says it is not on the
    image), then login asks the first-boot questions (Sys.FirstBoot,
    firstboot --text: the kernel option stands for the marker of a
    preinstalled image) and sets the system up (a user, the time zone,
    keyboard layouts, the computer's name), then the live user's
    shell.

After each, the image and the internal disk must be byte for byte what
they were: the live system writes to memory only.

    test-installer-image.py <installer-image>

Exits with 0 when every check passed.
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time

installer_image = sys.argv[1]
build_directory = os.path.dirname(installer_image)
work = os.path.join(build_directory, 'installer-image-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
stick = os.path.join(work, 'stick.img')
internal = os.path.join(work, 'internal.img')
subprocess.run(['cp', '--sparse=always', installer_image, stick], check=True)
with open(internal, 'wb') as disk:
    disk.truncate(64 * 1024 * 1024)
subprocess.run(['mke2fs', '-q', '-t', 'ext4', '-L', 'INTERNAL', internal], check=True)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate


def digest(path):
    hasher = hashlib.sha256()
    with open(path, 'rb') as image:
        for block in iter(lambda: image.read(1 << 20), b''):
            hasher.update(block)
    return hasher.hexdigest()


# The text boot's stick: the same image, mode=text added, no menu.
text_stick = os.path.join(work, 'text-stick.img')
subprocess.run(['cp', '--sparse=always', installer_image, text_stick], check=True)
text_options = os.path.join(work, 'options.txt')
with open(text_options, 'w') as options:
    options.write('live autologin=live mode=text firstboot\n')
esp_in_image = text_stick + '@@1M'
subprocess.run(['mcopy', '-o', '-i', esp_in_image, text_options, '::/FreePascalOS/options.txt'], check=True)
subprocess.run(['mdel', '-i', esp_in_image, '::/FreePascalOS/menu.txt'], check=True)

stick_before = digest(stick)
text_stick_before = digest(text_stick)
internal_before = digest(internal)
checks = []
# Under QEMU's emulator (no ACCEL=kvm) everything takes longer.
slowness = 1 if os.environ.get('ACCEL') == 'kvm' else 4


class Machine:
    """One boot of the stick, its serial line through a FIFO pair."""

    def __init__(self, name, image):
        self.name = name
        self.folder = os.path.join(work, name)
        os.makedirs(self.folder)
        self.received = bytearray()
        shutil.copy(firmware_variables, os.path.join(self.folder, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.folder, 'serial' + suffix))
        kvm = os.environ.get('ACCEL') == 'kvm'
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35',
            *(['-accel', 'kvm', '-cpu', 'host'] if kvm else ['-cpu', 'max']),
            '-m', '1G', '-smp', '2',
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.folder, 'vars.fd'),
            '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
            '-drive', 'if=none,id=stick,format=raw,file=' + image,
            '-device', 'usb-storage,bus=xhci.0,drive=stick,bootindex=0',
            '-drive', 'if=none,id=internal,format=raw,file=' + internal,
            '-device', 'virtio-blk-pci,drive=internal',
            '-serial', 'pipe:' + os.path.join(self.folder, 'serial'),
            '-monitor', 'unix:' + os.path.relpath(os.path.join(self.folder, 'monitor.sock')) + ',server,nowait',
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.folder, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.folder, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = self.open_input()

    def open_input(self):
        deadline = time.time() + 60
        while time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.folder, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                return os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        print('INSTALLER IMAGE TEST FAILED: QEMU did not start (' + os.path.join(self.folder, 'qemu-errors.log') + ')')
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
        deadline = time.time() + seconds * slowness
        while time.time() < deadline:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return False

    def settle(self, quiet_seconds, most_seconds):
        """Waits until the serial line has been quiet for quiet_seconds
        (the services' start messages are over), at most most_seconds."""
        deadline = time.time() + most_seconds
        while time.time() < deadline:
            before = len(self.received)
            self.collect(quiet_seconds)
            if len(self.received) == before:
                return

    def type(self, text):
        try:
            for byte in text.encode():
                self.serial_in.write(bytes([byte]))
                time.sleep(0.02)
        except BrokenPipeError:
            self.finish()
            print('INSTALLER IMAGE TEST FAILED: QEMU ended during the ' + self.name + ' boot')
            sys.exit(1)

    def run(self, command, expected, seconds=20):
        start = len(self.received)
        self.type(command + '\r')
        return self.wait_for(expected, seconds, start)

    def output_of(self, command, marker, seconds=20):
        start = len(self.received)
        self.type(command + '; echo ' + marker + ' DONE\r')
        self.wait_for(marker + ' DONE', seconds, start + len(command) + 20)
        return bytes(self.received[start:])

    def finish(self):
        with open(os.path.join(self.folder, 'serial.log'), 'wb') as log:
            log.write(self.received)
        try:
            self.type('poweroff\r')
        except SystemExit:
            pass
        try:
            self.qemu.wait(timeout=60)
        except subprocess.TimeoutExpired:
            self.qemu.kill()
            self.qemu.wait()


def check(name, passed):
    checks.append((name, passed))


# --- The graphical boot ---------------------------------------------------------

machine = Machine('graphical', stick)
booted = machine.wait_for('fpos login: ', 150)
check('graphical: the live system boots from the USB disk', booted)
log = bytes(machine.received)
check('the live medium writes to memory', b'the live medium; its writes go to memory' in log)
check('the internal disk is not mounted', b'not mounted (a live system leaves the machine' in log and
      b'"INTERNAL"' not in log)
if booted:
    machine.type('live\r')
    logged_in = machine.wait_for('live$ ', 20)
    check('the serial console logs the live user in (no password)', logged_in)
    session = b''
    deadline = time.time() + 60
    while time.time() < deadline:
        session = machine.output_of('cat /var/log/session.log', 'SESSION')
        if b'liveinstaller: ' in session:
            break
        time.sleep(3)
    check('the live user is logged in by itself', b'logging live in automatically' in session and
          b'login window shown' not in session)
    check('the desktop starts the installer (Desktop/StartupPrograms)', b'startup /bin/liveinstaller' in session)
    started = b'liveinstaller: starting /app/installer/installer --live' in session
    placeholder = b'liveinstaller: the installer program is not on this image' in session
    check('liveinstaller starts the installer (or says it is not on the image yet)', started or placeholder)
    print('note: ' + ('the installer program started' if started else
                      'the installer program is not on the image yet (placeholder check)'))
    volumes = machine.output_of('volumes', 'VOLUMES')
    check('the system volume is the live one (FPOSLIVE), the internal disk not among the volumes',
          re.search(rb'FPOSLIVE +ext4 .* system', volumes) is not None and b'INTERNAL' not in volumes)
    check('a file written on the live system reads back',
          b'written in memory' in machine.output_of('echo written in memory > /home/live/note.txt; '
                                                    'sync; cat /home/live/note.txt', 'NOTE'))
    check('the package cache and its index are there',
          b'INDEX' in machine.output_of('ls /var/cache/installer/packages', 'PACKAGES') or
          b'.pkg.tar.zst' in machine.output_of('ls /var/cache/installer/packages', 'PACKAGES2'))
    check('the boot files for the installed system are there',
          b'kernel.elf' in machine.output_of('ls /var/cache/installer/esp/FreePascalOS', 'ESP'))
    check('the image says its version', machine.run('cat /etc/live-image', '.'))
machine.finish()

# --- The text boot ---------------------------------------------------------------

machine = Machine('text', text_stick)
text_booted = machine.wait_for('This is FreePascalOS running from the installer image', 150)
check('text mode: the console says it is the live system', text_booted)
log = bytes(machine.received)
check('text mode: setup is offered (or said not to be on the image)',
      b'Starting setup, the text installer' in log or b'the text installer is not on this image' in log)
answers = [('Language [en-US]: ', ''), ('Time zone', 'Europe/Berlin'), ('Keyboard layouts', 'de,us'),
           ('Your user name: ', 'anna'), ('Your full name: ', 'Anna Example'), ('Password: ', 'secret'),
           ('The password again: ', 'secret'), ('Computer name [fpos]: ', 'livebox'),
           ('Network: dhcp or none [dhcp]: ', '')]
asked = True
# Each question is looked for in what came after the answer before it
# (the first anywhere after the banner).
asked_from = machine.received.find(b'This is FreePascalOS running from the installer image')
for question, answer in answers:
    if not machine.wait_for(question, 60, asked_from):
        asked = False
        break
    machine.settle(0.5, 10)
    asked_from = len(machine.received)
    machine.type(answer + '\r')
check('first boot: the questions are asked on the console', asked)
check('first boot: the system is set up', machine.wait_for('firstboot: done: the system is set up', 30))
check('text mode: then the live user\'s shell', machine.wait_for('live$ ', 60) and
      machine.run('id -un', '\nlive'))
check('first boot: the user is there, an administrator', b'wheel' in machine.output_of('id anna', 'USER'))
check('first boot: the computer name', b'\nlivebox' in machine.output_of('hostname', 'HOST'))
check('first boot: the time zone', b'Europe/Berlin' in machine.output_of('timezone', 'ZONE'))
check('first boot: the keyboard layouts', b'layout de, layouts de,us' in machine.output_of('keyboard', 'KEYS'))
machine.finish()

check('the installer image is unchanged (the live system wrote to memory only)',
      digest(stick) == stick_before and digest(text_stick) == text_stick_before)
check('the internal disk is unchanged', digest(internal) == internal_before)

failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('ok   ' if passed else 'FAIL ') + name)
if failed:
    print('INSTALLER IMAGE TEST FAILED (serial logs in ' + work + ')')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('INSTALLER IMAGE TEST PASSED')
