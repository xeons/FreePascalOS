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
LCL test: boots the system in its graphical mode (KVM, the session of
user logged in automatically), starts the LCL sample programs the
Lazarus port installs (/usr/local/share/lazarus/examples: built for
the freepascalos widget set, lcl/interfaces/freepascalos) from the
serial console, and drives them with the keyboard (QEMU's sendkey) and
the pointer (a USB tablet through QMP), checking what each says on its
standard output: that its window was shown, and what the clicks, drags
and keys did to the LCL's controls. Each sample tells where its
controls are on the screen ("NAME: place CONTROL LEFT TOP WIDTH
HEIGHT"), so the test does not depend on where windows open. A screen
dump of each sample is kept in build/<arch>/lcl-test.

    test-lcl.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed, or when the system disk has no
Lazarus port (it is built for x86-64 only).
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.join(build_directory, 'lcl-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('autologin=user\n')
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

SCREEN_WIDTH, SCREEN_HEIGHT = 1280, 800
EXAMPLES = '/usr/local/share/lazarus/examples'
KEY_NAMES = {' ': 'spc', '-': 'minus', '.': 'dot', ',': 'comma', '\n': 'ret'}

failures = []


def check(condition, what):
    print(('ok   ' if condition else 'FAIL ') + what)
    sys.stdout.flush()
    if not condition:
        failures.append(what)


for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
qemu = subprocess.Popen(
    ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'kvm', '-cpu', 'host', '-m', '2G', '-smp', '2',
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img',
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
     '-serial', 'pipe:serial', '-display', 'none', '-no-reboot',
     '-monitor', 'unix:monitor.sock,server,nowait', '-qmp', 'unix:control.sock,server,nowait'],
    cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu.log'), 'wb'))
serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
time.sleep(1)
serial_in = os.fdopen(os.open(os.path.join(work, 'serial.in'), os.O_WRONLY), 'wb', buffering=0)
received = bytearray()
connections = {}


def read_serial():
    while True:
        try:
            chunk = os.read(serial_out, 4096)
        except BlockingIOError:
            return
        if not chunk:
            return
        received.extend(chunk)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        read_serial()
        if text.encode() in received[start:]:
            return True
        time.sleep(0.05)
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.01)


def run(command, seconds=60):
    """Runs command on the serial shell; its output."""
    start = len(received)
    joiner = b' ' if command.rstrip().endswith('&') else b'; '
    type_on_serial(command.encode() + joiner + b'm=42; echo STEP-$m\r')
    wait_for('STEP-42', seconds, start)
    text = received[start:].decode('utf-8', 'replace').replace('\r', '')
    lines = text.split('\n')
    # The echoed command line first, the shell's prompt last.
    return '\n'.join(line for line in lines[1:] if 'STEP-' not in line and not line.endswith('$ '))


def connect(name):
    if name not in connections:
        connection = socket.socket(socket.AF_UNIX)
        previous = os.getcwd()
        os.chdir(work)
        try:
            connection.connect(name)
        finally:
            os.chdir(previous)
        if name == 'control.sock':
            connection.recv(4096)
            connection.sendall(b'{"execute": "qmp_capabilities"}')
            time.sleep(0.2)
            connection.recv(4096)
        else:
            time.sleep(0.3)
        connections[name] = connection
    return connections[name]


def monitor(command):
    connect('monitor.sock').sendall((command + '\n').encode())
    time.sleep(0.05)


def qmp(command, arguments):
    connection = connect('control.sock')
    connection.sendall(json.dumps({'execute': command, 'arguments': arguments}).encode())
    time.sleep(0.05)
    connection.recv(65536)


def key(name):
    monitor('sendkey ' + name)
    time.sleep(0.12)


def type_keys(text):
    for character in text:
        if character in KEY_NAMES:
            key(KEY_NAMES[character])
        elif character.isupper():
            key('shift-' + character.lower())
        else:
            key(character)


def pointer_to(x, y):
    qmp('input-send-event', {'events': [
        {'type': 'abs', 'data': {'axis': 'x', 'value': int(x * 32767 / (SCREEN_WIDTH - 1))}},
        {'type': 'abs', 'data': {'axis': 'y', 'value': int(y * 32767 / (SCREEN_HEIGHT - 1))}}]})


def button(down, which='left'):
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': down, 'button': which}}]})


def click(x, y, which='left'):
    pointer_to(x, y)
    time.sleep(0.2)
    button(True, which)
    time.sleep(0.15)
    button(False, which)
    time.sleep(0.5)


def drag(x1, y1, x2, y2):
    pointer_to(x1, y1)
    time.sleep(0.2)
    button(True)
    time.sleep(0.2)
    for step in range(1, 13):
        pointer_to(x1 + (x2 - x1) * step / 12, y1 + (y2 - y1) * step / 12)
        time.sleep(0.05)
    time.sleep(0.2)
    button(False)
    time.sleep(0.5)


def screenshot(name):
    monitor('screendump ' + name + '.ppm')
    time.sleep(1.5)


class Sample:
    """A sample program running, its log in /tmp/NAME.log."""

    def __init__(self, name):
        self.name = name
        self.places = {}
        run('cp -r %s/%s /tmp/%s && cd /tmp/%s' % (EXAMPLES, name, name, name))
        run('./%s > /tmp/%s.log 2>&1 &' % (name, name))
        self.shown = self.wait_line('shown', 20)
        check(self.shown, name + ' opened its window')
        if not self.shown:
            print(self.log())
        self.read_places()
        time.sleep(1)

    def read_places(self):
        """The places the sample told: "place NAME ..." and its tabs'
        "tab I ..." (as tabI)."""
        for line in self.log().splitlines():
            match = re.match(r'%s: (place (\S+)|tab (\d+)) (-?\d+) (-?\d+) (\d+) (\d+)$' % self.name, line)
            if match:
                key = match.group(2) or 'tab' + match.group(3)
                self.places[key] = tuple(int(value) for value in match.groups()[3:])

    def log(self):
        return run('cat /tmp/%s.log' % self.name)

    def wait_line(self, text, seconds=8):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if (self.name + ': ' + text) in self.log():
                return True
            time.sleep(0.5)
        return False

    def expect(self, text, what, seconds=8):
        check(self.wait_line(text, seconds), '%s: %s ("%s")' % (self.name, what, text))

    def centre(self, control, dx=None, dy=None):
        left, top, width, height = self.places.get(control, (0, 0, 0, 0))
        return (left + (width // 2 if dx is None else dx), top + (height // 2 if dy is None else dy))

    def click(self, control, dx=None, dy=None, which='left'):
        x, y = self.centre(control, dx, dy)
        click(x, y, which)

    def stop(self):
        screenshot(self.name)
        run('pkill -x %s; cd /tmp; rm -rf /tmp/%s' % (self.name, self.name))
        time.sleep(1)


def test_controls():
    sample = Sample('lclcontrols')
    if not sample.shown:
        return sample.stop()
    sample.click('name')
    type_keys('Ada')
    key('ret')
    sample.expect('greet Ada', 'Enter in the edit greets through the default button')
    sample.click('bold')
    sample.expect('bold True', 'the check box checked')
    sample.click('large')
    sample.expect('size Large', 'the radio button chosen')
    sample.click('fruits', dy=8)
    sample.expect('fruit Apple', 'the list box\'s first item picked')
    key('down')
    sample.expect('fruit Banana', 'Down moves the list box\'s selection')
    sample.click('toggle')
    sample.expect('toggle True', 'the toggle box pressed')
    sample.click('swatch', 20, 20)
    sample.expect('swatch ', 'the paint box clicked')
    sample.click('checks', 10, 10)
    sample.expect('check One True', 'the check list box\'s first item ticked')
    sample.click('count', sample.places.get('count', (0, 0, 12, 0))[2] - 6, 6)
    sample.expect('count 6', 'the spin edit stepped up')
    sample.click('all')
    sample.expect('all 1.50', 'the bit button clicked (the float spin edit read)')
    sample.click('close')
    sample.expect('close', 'the Close button')
    sample.stop()


def test_paint():
    sample = Sample('lclpaint')
    if not sample.shown:
        return sample.stop()
    left, top, width, height = sample.places.get('sketch', (0, 0, 0, 0))
    drag(left + 30, top + 30, left + width - 40, top + height - 40)
    sample.expect('stroke ', 'a stroke drawn with the pointer on the TCustomControl')
    sample.expect('focus sketch', 'the TCustomControl took the focus when clicked')
    key('right')
    key('right')
    key('down')
    sample.expect('marker 60,50', 'the arrow keys reached the TCustomControl')
    key('c')
    sample.expect('clear', 'a typed key cleared it')
    sample.stop()


def test_pages():
    sample = Sample('lclpages')
    if not sample.shown:
        return sample.stop()
    sample.click('tool-new')
    sample.expect('tool New', 'a tool button of the LCL-drawn tool bar')
    left, top, width, height = sample.places.get('list', (0, 0, 0, 0))
    click(left + 40, top + 34)
    sample.expect('select ', 'a list view row picked (native list view)')
    sample.click('tab1')
    sample.expect('page 1 Tree', 'the Tree tab chosen (native tab control)')
    sample.read_places()
    sample.click('tree', 30, 10)
    sample.expect('node Plants', 'the first node of the LCL-drawn tree view picked')
    sample.click('tab2')
    sample.expect('page 2 Values', 'the Values tab chosen')
    sample.read_places()
    sample.click('updown', dy=4)
    sample.expect('updown 6', 'the up-down\'s upper button (LCL-drawn, the native button look)')
    sample.stop()


def test_menus():
    sample = Sample('lclmenus')
    if not sample.shown:
        return sample.stop()
    key('ctrl-b')
    sample.expect('bold True', 'a menu item\'s shortcut')
    key('f1')
    sample.expect('about', 'F1 opens a message dialog')
    key('ret')
    sample.expect('about closed', 'Enter closes it')
    sample.click('memo', which='right')
    sample.expect('popup', 'a right click opens the popup menu')
    key('esc')
    sample.expect('popup closed', 'Escape closes it')
    key('ctrl-o')
    time.sleep(2)
    key('esc')
    sample.expect('open cancelled', 'the native open dialog shown and cancelled')
    sample.stop()


def test_mdi():
    sample = Sample('lclmdi')
    if not sample.shown:
        return sample.stop()
    key('ctrl-n')
    sample.expect('new Document 1 children 1', 'an MDI child made')
    key('ctrl-n')
    sample.expect('new Document 2 children 2', 'a second MDI child')
    key('ctrl-e')
    sample.expect('cascade', 'the children cascaded')
    key('ctrl-t')
    sample.expect('tile', 'the children tiled')
    key('ctrl-w')
    sample.expect('closed Document', 'the active child closed')
    sample.stop()


TESTS = [test_controls, test_paint, test_pages, test_menus, test_mdi]

try:
    if not wait_for('fpos login: ', 180):
        check(False, 'a login prompt on the serial console')
        raise SystemExit(1)
    type_on_serial(b'user\r')
    wait_for('Password: ', 10)
    type_on_serial(b'user\r')
    time.sleep(8)
    if 'yes' not in run('test -d %s/lclcontrols && echo yes' % EXAMPLES):
        print('test-lcl: no LCL samples on the system disk (the lazarus port is built for x86-64), skipped')
        raise SystemExit(0)
    for test in TESTS:
        if os.environ.get('LCL_TESTS', test.__name__[5:]) in (test.__name__[5:], 'all') or \
                test.__name__[5:] in os.environ.get('LCL_TESTS', '').split(','):
            test()
finally:
    qemu.kill()
    qemu.wait()

if failures:
    print('%d check(s) failed' % len(failures))
    sys.exit(1)
print('test-lcl: every check passed')
