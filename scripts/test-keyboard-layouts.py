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
Keyboard layout test (make keyboard-layout-qemu-test): boots the system
in text mode with root logged in on the console and the German layout
chosen on the kernel's command line (keymap=de: the system settings
service loads /lib/keyboard/layouts/de.layout at start), then types on
the emulated PS/2 keyboard (QEMU monitor "sendkey") and reads what the
shell printed on the serial port:

  * German keys: z and y swapped, the umlauts and sharp s, AltGr+Q's @,
    the dead acute before e (é) and before Space (´ itself);
  * a switch list (keyboard set de,ru) and Alt+Shift going on to
    Russian, which types Cyrillic, and whose Ctrl+C still interrupts
    (Ctrl takes the US letters on a non-Latin layout);
  * keyboard list, keyboard key, keyboard check.

    test-keyboard-layouts.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import os
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.join(build_directory, 'keyboard-layout-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('test-exit mode=text autologin=root keymap=de\n')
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

monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))
serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

kvm = os.environ.get('ACCEL') == 'kvm'
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if kvm else ['-cpu', 'max']),
    '-m', '512M', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none', '-no-reboot',
    '-monitor', 'unix:' + monitor_path + ',server,nowait'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)


def open_serial_input():
    deadline = time.time() + 60
    while time.time() < deadline and qemu.poll() is None:
        try:
            descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(descriptor, True)
            return os.fdopen(descriptor, 'wb', buffering=0)
        except OSError:
            time.sleep(0.1)
    print('KEYBOARD LAYOUT QEMU TEST FAILED: QEMU did not start (errors in ' +
          os.path.join(work, 'qemu-errors.log') + ')')
    qemu.kill()
    sys.exit(1)


serial_in = open_serial_input()
received = bytearray()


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


def wait_for_after(text, start, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return False


def type_on_serial(text):
    try:
        for byte in text.encode():
            serial_in.write(bytes([byte]))
            time.sleep(0.02)
    except BrokenPipeError:
        collect(1)
        with open(serial_log, 'wb') as log:
            log.write(received)
        print('KEYBOARD LAYOUT QEMU TEST FAILED: QEMU ended (serial log in ' + serial_log + ')')
        sys.stdout.write(received[-3000:].decode(errors='replace'))
        sys.exit(1)


def run(command, expected, seconds=15):
    """Types command on the serial line; True once expected came after."""
    start = len(received)
    type_on_serial(command + '\r')
    return wait_for_after(expected, start, seconds)


def finish(checks):
    with open(serial_log, 'wb') as log:
        log.write(received)
    failed = [name for name, passed in checks if not passed]
    for name, passed in checks:
        print(('ok   ' if passed else 'FAIL ') + name)
    try:
        type_on_serial('poweroff\r')
        qemu.wait(timeout=30)
    except (subprocess.TimeoutExpired, BrokenPipeError):
        qemu.kill()
    if failed:
        print('KEYBOARD LAYOUT QEMU TEST FAILED (serial log in ' + serial_log + ')')
        sys.exit(1)
    print('KEYBOARD LAYOUT QEMU TEST PASSED')
    sys.exit(0)


checks = []
if not wait_for_after('fpos:/$ ', 0, 120):
    checks.append(('the shell started', False))
    finish(checks)

monitor = socket.socket(socket.AF_UNIX)
for attempt in range(50):
    try:
        monitor.connect(monitor_path)
        break
    except OSError:
        time.sleep(0.1)


def press(name):
    monitor.sendall(('sendkey ' + name + '\n').encode())
    time.sleep(0.08)


def press_keys(names):
    for name in names:
        press(name)


# The system settings service gave the kernel keymap=de's layout.
layout_from_boot = False
for attempt in range(20):
    if run('keyboard', 'layout de, layouts de, switch alt-shift', 3):
        layout_from_boot = True
        break
checks.append(('keymap=de: the system settings service loads the German layout', layout_from_boot))

# echo with German keys: e c h o, Space, then z y ' ; [ - (y z ä ö ü ß),
# AltGr+Q (@), dead acute (the key left of Backspace) then e (é), the
# dead acute then Space (´).
start = len(received)
press_keys(['e', 'c', 'h', 'o', 'spc', 'z', 'y', 'apostrophe', 'semicolon', 'bracket_left', 'minus', 'alt_r-q',
            'equal', 'e', 'equal', 'spc', 'ret'])
checks.append(('German keys type German characters (yzäöüß@é´)',
               wait_for_after('\nyz\u00e4\u00f6\u00fc\u00df@\u00e9\u00b4', start, 15)))

checks.append(('keyboard key 21 shows the German Z key',
               run('keyboard key 21', 'key 21 (AD06) plain z shifted Z altgr \u2190 shifted-altgr \u00a5')))
checks.append(('keyboard list lists the layout files', run('keyboard list', 'ru Russian')))
checks.append(('keyboard check reads a layout file',
               run('keyboard check /lib/keyboard/layouts/fr.layout', '/lib/keyboard/layouts/fr.layout: fr French')))
checks.append(('keyboard check refuses a broken file',
               run('echo "layout broken" > /tmp/b.layout; echo "key ZZ01 a" >> /tmp/b.layout; '
                   'keyboard check /tmp/b.layout; echo status $?',
                   'line 2: there is no key named ZZ01')))

# A switch list: Alt+Shift goes on to Russian.
checks.append(('keyboard set de,ru', run('keyboard set de,ru', 'layout de, layouts de,ru, switch alt-shift')))
press('shift-alt')
time.sleep(0.5)
checks.append(('Alt+Shift switches to the next layout', run('keyboard', 'layout ru, layouts de,ru')))
start = len(received)
type_on_serial('echo ')
press_keys(['q', 'w', 'e', 'shift-r'])
type_on_serial('\r')
checks.append(('Russian keys type Cyrillic (йцуК)', wait_for_after('\n\u0439\u0446\u0443\u041a', start, 15)))
start = len(received)
type_on_serial('echo discarded')
press('ctrl-c')
type_on_serial('echo kept\r')
collect(1)
checks.append(('Ctrl+C interrupts on a non-Latin layout',
               wait_for_after('\nkept', start, 10) and b'\ndiscarded' not in received[start:]))
press('shift-alt')
time.sleep(0.5)
checks.append(('Alt+Shift comes back to German', run('keyboard', 'layout de, layouts de,ru')))
finish(checks)
