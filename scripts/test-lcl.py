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
dump of each sample is kept in build/<arch>/lcl-test. Every sample runs
with HEAP_CHECKS=all and must end cleanly when asked to, with no heap
check report and no exception.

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
# LCL_TEST_WORK: another folder for the copies and screen dumps (runs
# side by side).
work = os.environ.get('LCL_TEST_WORK') or os.path.join(build_directory, 'lcl-test')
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
KEY_NAMES = {' ': 'spc', '-': 'minus', '.': 'dot', ',': 'comma', '\n': 'ret', '"': 'shift-apostrophe', '/': 'slash'}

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


def wheel(x, y, steps):
    """Steps of the wheel at (x, y): positive away from the user (up)."""
    pointer_to(x, y)
    time.sleep(0.2)
    name = 'wheel-up' if steps > 0 else 'wheel-down'
    for _ in range(abs(steps)):
        button(True, name)
        button(False, name)
        time.sleep(0.15)
    time.sleep(0.4)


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

    def expect_match(self, pattern, what, seconds=8):
        """A line of the log matching pattern (after "NAME: ")."""
        deadline = time.time() + seconds
        found = False
        while time.time() < deadline and not found:
            found = any(re.match(self.name + ': ' + pattern + '$', line) for line in self.log().splitlines())
            if not found:
                time.sleep(0.5)
        check(found, '%s: %s (/%s/)' % (self.name, what, pattern))

    def number(self, pattern, default=0):
        """The first number group of the log's last line matching pattern."""
        value = default
        for line in self.log().splitlines():
            match = re.match(self.name + ': ' + pattern + '$', line)
            if match:
                value = int(match.group(1))
        return value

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
        # Ended as a program is asked to (pkill: its windows asked to
        # close), unless it closed itself; it must end cleanly, with no
        # heap check report and no exception.
        ended = run('pkill -x %s; wait $!; echo ended $?' % self.name, 20)
        log = self.log()
        # A sample that closed itself (its Close button) was reaped
        # already: then only its log tells.
        check('ended 0' in ended or 'not a child' in ended,
              '%s ended cleanly (%s)' % (self.name, ended.strip().replace('\n', '; ')))
        check('heap check' not in log, '%s: no heap check report' % self.name)
        check('xception' not in log, '%s: no exception' % self.name)
        if 'heap check' in log or 'xception' in log:
            print(log)
        run('cd /tmp; rm -rf /tmp/%s' % self.name)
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
    sample.expect('images 3', 'an image list on the list view\'s rows and the tabs')
    sample.expect('sortarrow 0', 'the list view header\'s sort arrow')
    sample.expect('panel drawn 2', 'an owner-drawn status panel drawn through the LCL (LM_DRAWITEM)')
    sample.expect('ticks 4', 'a track bar with ticks of its own')
    sample.click('tab3')
    sample.expect('page 3 Drawn', 'the Drawn tab chosen')
    sample.expect('drawitem 0', 'an owner-drawn list view row drawn through the LCL (CN_DRAWITEM)')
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
    # Files to pick, in the folder the dialogs start in (the shell's, the
    # program's).
    run('echo a > a.txt; echo b > b.txt; mkdir sub')
    folder = '/tmp/lclmenus/'
    key('ctrl-o')
    time.sleep(2)
    type_keys('a.txt\n')
    sample.expect('open %sa.txt filter 1' % folder, 'a file picked in the open dialog with OK')
    key('ctrl-o')
    time.sleep(2)
    type_keys('"a.txt" "b.txt"\n')
    sample.expect('open %sa.txt %sb.txt filter 1' % (folder, folder), 'two files picked at once')
    key('ctrl-s')
    time.sleep(2)
    type_keys('notes\n')
    sample.expect('save %snotes.txt' % folder, 'a name saved with the default extension added')
    key('ctrl-s')
    time.sleep(2)
    type_keys('a\n')
    time.sleep(2)
    key('ret')
    sample.expect('save %sa.txt' % folder, 'an existing file replaced after the overwrite question')
    key('ctrl-d')
    time.sleep(2)
    type_keys('sub\n')
    sample.expect('folder %ssub' % folder, 'a folder chosen')
    # The dialog opens with Define Custom Colors shown (cdFullOpen, the
    # LCL's default): Alt+R goes to its Red box.
    key('ctrl-k')
    time.sleep(2)
    key('alt-r')
    key('ctrl-a')
    type_keys('0')
    key('ret')
    sample.expect('colour 00FFFF', 'a colour mixed in the colour dialog (red taken out of white)')
    key('ctrl-t')
    time.sleep(2)
    # Alt+S to the size box, Down twice moving its list's choice; Alt+Y
    # to the style box, Bold typed.
    key('alt-s')
    key('down')
    key('down')
    key('alt-y')
    key('ctrl-a')
    type_keys('Bold')
    key('ret')
    sample.expect_match(r'font \S+ 11 bold', 'a size two steps up and bold chosen in the font dialog')
    key('ctrl-f')
    time.sleep(2)
    type_keys('lines\n')
    sample.expect('found lines at ', 'the native find dialog\'s Find Next (OnFind)')
    key('esc')
    sample.expect('Find closed', 'the find dialog closed (OnClose)')
    key('ctrl-h')
    time.sleep(2)
    type_keys('line')
    key('tab')
    type_keys('row')
    key('alt-a')
    sample.expect('replaced all 1 line with row', 'the native replace dialog\'s Replace All (OnReplace)')
    key('esc')
    sample.expect('Replace closed', 'the replace dialog closed')
    sample.stop()


def test_mdi():
    sample = Sample('lclmdi')
    if not sample.shown:
        return sample.stop()
    key('ctrl-n')
    sample.expect('new Document 1 children 1', 'an MDI child made')
    # The child's Document menu is merged into the parent's bar.
    key('alt-d')
    time.sleep(1)
    key('c')
    sample.expect('words 4 in Document 1', 'the child\'s menu merged into the parent\'s bar, chosen there')
    key('ctrl-n')
    sample.expect('new Document 2 children 2', 'a second MDI child')
    key('ctrl-u')
    sample.expect('upper Document 2', 'a merged item\'s shortcut acts on the active child')
    key('ctrl-e')
    sample.expect('cascade', 'the children cascaded')
    key('ctrl-t')
    sample.expect('tile', 'the children tiled')
    key('ctrl-w')
    sample.expect('closed Document', 'the active child closed')
    sample.stop()


def test_synedit():
    sample = Sample('lclsynedit')
    if not sample.shown:
        return sample.stop()
    left, top, _, _ = sample.places.get('editor', (0, 0, 0, 0))
    line = sample.number(r'metrics line (\d+) char \d+ gutter \d+', 16)
    char = sample.number(r'metrics line \d+ char (\d+) gutter \d+', 8)
    gutter = sample.number(r'metrics line \d+ char \d+ gutter (\d+)', 50)
    fold_left = sample.number(r'gutter TSynGutterCodeFolding (\d+) \d+', gutter - 10)

    def at(row, column):
        return left + gutter + (column - 1) * char + 2, top + (row - 1) * line + line // 2

    key('f2')
    sample.expect('window at editor editor', 'WindowFromPoint over the editor finds it (the display server asked)')
    sample.expect('window at corner none', 'WindowFromPoint over the bare desktop finds no window of the program')
    # Line 8 starts the procedure: its fold box closes and opens it.
    click(left + fold_left + 5, top + 7 * line + line // 2)
    sample.expect('folds closed', 'a click on the folding gutter closed the procedure')
    click(left + fold_left + 5, top + 7 * line + line // 2)
    sample.expect('folds open', 'a second click opened it again')
    click(*at(12, 10))
    sample.expect('caret 12,10', 'a click put the caret in the text')
    length = sample.number(r'length (\d+) lines \d+', 0)
    type_keys('abc')
    sample.expect('caret 12,13', 'typing moved the caret')
    sample.expect_match(r'length (?!%d )\d+ lines \d+' % length, 'typing changed the text')
    key('shift-end')
    sample.expect_match(r'selection [1-9]\d*', 'Shift+End selected to the line\'s end')
    key('ctrl-c')
    key('ctrl-end')
    sample.expect_match(r'caret \d+,\d+', 'Ctrl+End moved to the end')
    key('ctrl-v')
    sample.expect_match(r'length \d+ lines \d+', 'Ctrl+V pasted the copied text through the clipboard')
    wheel(left + 300, top + 150, 5)
    sample.expect_match(r'top (?!42$)\d+', 'the wheel scrolled the text up')
    sample.stop()


def test_lists():
    sample = Sample('lcllists')
    if not sample.shown:
        return sample.stop()
    sample.expect('memo 4: Inserted|A second line.|Added|Appended',
                  'a memo\'s lines set, added, appended, inserted and deleted')
    # The third item: below items 18 and 26 pixels high (OnMeasureItem).
    sample.click('variable', 60, 2 + 18 + 26 + 10)
    sample.expect('variable 2', 'an item of an owner-drawn list of its own heights picked')
    left, top, width, height = sample.places.get('columns', (0, 0, 0, 0))
    click(left + width // 3 + 20, top + 12)
    sample.expect('column Name ', 'an item of the second column of a list in columns picked')
    sample.click('checks', 10, 12)
    sample.click('checks', 10, 72)
    sample.click('checks', 10, 32)
    sample.expect('check Pear True', 'a check list item ticked')
    sample.click('sort')
    sample.expect('sorted Apple=True,Cherry=False,Damson=False/disabled,Fruit=False/header,Pear=True',
                  'the header and the disabled item not toggled, and checks and flags kept when sorted')
    sample.click('combo')
    key('down')
    key('ret')
    sample.expect('combo Medium', 'an item of an owner-drawn combo box of its own heights chosen')
    sample.stop()


def poll(command, seconds):
    """Whether command printed "yes" within seconds."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if 'yes' in run(command):
            return True
        time.sleep(2)
    return False


def test_ide():
    """The Lazarus IDE (lazarus, built for the system by the port): it
    opens a project, builds it with /bin/fpc (the LCL and the packages it
    needs first, into the configuration folder given), runs it, opens a
    source file, completes an identifier and saves an edit, and ends when
    asked to. Its output is block-buffered, so the files it writes are
    what is waited for."""
    if 'yes' not in run('test -x /usr/local/bin/lazarus && echo yes'):
        check(False, 'the Lazarus IDE installed (/usr/local/bin/lazarus)')
        return
    run('rm -rf /tmp/ideproj /tmp/lazcfg; cp -r %s/lclpaint /tmp/ideproj && rm /tmp/ideproj/lclpaint' % EXAMPLES)
    run('lazarus --pcp=/tmp/lazcfg /tmp/ideproj/lclpaint.lpi > /tmp/ide.log 2>&1 &')
    check(poll('test -f /tmp/lazcfg/fpcdefines.xml && echo yes', 90),
          'lazarus started (it asked the compiler for its defines)')
    # The main bar, the object inspector and the scan of the Free Pascal
    # sources (/usr/share/fpcsrc).
    time.sleep(30)
    screenshot('lazarus')
    click(SCREEN_WIDTH // 2, 14)
    key('ctrl-f9')
    check(poll('test -x /tmp/ideproj/lclpaint && echo yes', 300),
          'lazarus: Build (Ctrl+F9) compiled the LCL and the project with /bin/fpc')
    time.sleep(2)
    key('shift-ctrl-f9')
    deadline = time.time() + 30
    shown = False
    while time.time() < deadline and not shown:
        shown = 'lclpaint: shown' in run('cat /tmp/ide.log')
        time.sleep(1)
    check(shown, 'lazarus: Run without debugging (Shift+Ctrl+F9) started the program built')
    run('pkill -x lclpaint')
    time.sleep(2)
    click(SCREEN_WIDTH // 2, 14)
    key('ctrl-o')
    time.sleep(3)
    key('ctrl-a')
    type_keys('/tmp/ideproj/lclpaint.lpr\n')
    time.sleep(4)
    key('ctrl-end')
    key('up')
    key('end')
    key('ret')
    type_keys('  Application.')
    time.sleep(2)
    key('ctrl-spc')
    time.sleep(4)
    screenshot('lazarus-completion')
    key('esc')
    type_keys('Title')
    key('ctrl-s')
    time.sleep(3)
    check('yes' in run('grep -q "Application.Title$" /tmp/ideproj/lclpaint.lpr && echo yes'),
          'lazarus: a file opened (Ctrl+O), edited and saved (Ctrl+S)')
    ended = run('pkill -x lazarus; wait $!; echo ended $?', 60)
    check('ended 0' in ended, 'lazarus ended cleanly when asked to (%s)' % ended.strip().replace('\n', '; '))
    log = run('cat /tmp/ide.log')
    check('heap check' not in log, 'lazarus: no heap check report')
    if 'heap check' in log:
        print(log)
    run('cd /tmp; rm -rf /tmp/ideproj /tmp/lazcfg')


def ide_log(name):
    return run('cat /tmp/%s' % name)


def wait_in_log(name, text, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if text in ide_log(name):
            return True
        time.sleep(1)
    return False


def test_debugger():
    """Debugging in the Lazarus IDE (FpDebug over the system's debug
    ports): a breakpoint set in lclpaint's sources, Run (F9) builds the
    project and starts it under the debugger, which stops on that line;
    the locals, a watch, Evaluate/Modify and the call stack show its
    variables; Step over (F8) runs the line; Continue (F9) lets it run;
    Pause breaks it, Stop (Ctrl+F2) ends it, and the IDE ends cleanly.
    The debugger's events are followed in the IDE's debug log
    (FPDBG_FREEPASCALOS: "Event KIND of thread ..."), the windows in
    screen dumps (debugger-*.ppm)."""
    if 'yes' not in run('test -x /usr/local/bin/lazarus && echo yes'):
        check(False, 'the Lazarus IDE installed (/usr/local/bin/lazarus)')
        return
    debug_log = 'dbg-events.log'
    run('rm -rf /tmp/dbgproj /tmp/dbgcfg /tmp/%s; cp -r %s/lclpaint /tmp/dbgproj && rm /tmp/dbgproj/lclpaint'
        % (debug_log, EXAMPLES))
    # An exception raised and caught as the form is shown (on line 238,
    # so the lines after keep their numbers): the debugger stops on it.
    run("sed -i '238s/TellMapping;/TellMapping; try raise Exception.Create(ClassName); except end;/' "
        "/tmp/dbgproj/paintform.pas")
    run('lazarus --pcp=/tmp/dbgcfg --debug-log=/tmp/%s --debug-close-log --debug-enable=FPDBG_FREEPASCALOS '
        '/tmp/dbgproj/lclpaint.lpi > /tmp/dbg-ide.log 2>&1 &' % debug_log)
    check(poll('test -f /tmp/dbgcfg/fpcdefines.xml && echo yes', 90),
          'lazarus started (it asked the compiler for its defines)')
    time.sleep(30)
    click(SCREEN_WIDTH // 2, 14)
    # The debugger chosen for the system (/usr/local/etc/lazarus), with
    # no setup dialog asking for one.
    check('yes' in run('grep -q TFpDebugDebugger /tmp/dbgcfg/environmentoptions.xml && echo yes'),
          'lazarus: FpDebug is the debugger')
    # paintform.pas, line 265: TellPlace's Say, its parameters and
    # TopLeft (a local record) set.
    key('ctrl-o')
    time.sleep(3)
    key('ctrl-a')
    type_keys('/tmp/dbgproj/paintform.pas\n')
    time.sleep(4)
    key('ctrl-g')
    time.sleep(2)
    type_keys('265\n')
    time.sleep(1)
    key('f5')
    time.sleep(1)
    screenshot('debugger-breakpoint')
    key('f9')
    check(poll('test -x /tmp/dbgproj/lclpaint && echo yes', 300), 'lazarus: Run (F9) built the project')
    check(wait_in_log(debug_log, 'Event 1 ', 60), 'lazarus: the program started under the debugger')
    check(wait_in_log(debug_log, 'Event 5 ', 30), 'lazarus: its libraries were told')
    check(wait_in_log(debug_log, 'Event 6 ', 60), 'lazarus: it stopped at the breakpoint')
    time.sleep(8)
    screenshot('debugger-stopped')
    key('ctrl-shift-l')
    time.sleep(4)
    screenshot('debugger-locals')
    key('ctrl-f5')
    time.sleep(2)
    type_keys('TopLeft\n')
    time.sleep(4)
    # A field of an object of an LCL class (its type described in the
    # LCL's units' DWARF, another compile unit), read by the watch and
    # copied from the watches window (its raw value, Ctrl+C).
    key('ctrl-f5')
    time.sleep(2)
    type_keys('Control.Parent.Name\n')
    time.sleep(4)
    screenshot('debugger-watches')
    key('ctrl-c')
    time.sleep(2)
    copied = run('clipboard -p')
    check('PaintForm' in copied, 'lazarus: a watch read a field of an LCL object (Control.Parent.Name: %s)'
          % copied.strip())
    key('ctrl-alt-s')
    time.sleep(4)
    screenshot('debugger-callstack')
    key('ctrl-f7')
    time.sleep(4)
    # The expression box of Evaluate/Modify.
    click(640, 364)
    type_keys('ControlName\n')
    time.sleep(4)
    screenshot('debugger-evaluate')
    key('esc')
    time.sleep(2)
    click(700, 480)
    steps = ide_log(debug_log).count('Event 7 ')
    key('f8')
    time.sleep(8)
    check(ide_log(debug_log).count('Event 7 ') > steps, 'lazarus: Step over (F8) single stepped the program')
    screenshot('debugger-stepped')
    # The breakpoint off (TellPlace runs again for the Clear button), then
    # Continue: the program runs on and shows its window.
    key('ctrl-g')
    time.sleep(2)
    type_keys('265\n')
    time.sleep(1)
    key('f5')
    time.sleep(1)
    breaks = ide_log(debug_log).count('Event 6 ')
    key('f9')
    time.sleep(8)
    # The exception: FpDebug's breakpoint on the runtime's
    # FPC_RAISEEXCEPTION (in libsystem.so) stops the program and the IDE
    # tells of it; Break, then Continue.
    check(ide_log(debug_log).count('Event 6 ') > breaks, 'lazarus: the debugger stopped on an exception')
    screenshot('debugger-exception')
    key('ret')
    time.sleep(4)
    screenshot('debugger-exception-break')
    key('f9')
    time.sleep(8)
    screenshot('debugger-continued')
    # Pause (the tool bar's button) and Stop, the IDE's main bar raised
    # over the program's window first.
    click(1000, 14)
    time.sleep(2)
    click(145, 99)
    check(wait_in_log(debug_log, 'Event 9 ', 20), 'lazarus: Pause broke the running program')
    time.sleep(3)
    screenshot('debugger-paused')
    click(1000, 14)
    time.sleep(1)
    key('ctrl-f2')
    check(wait_in_log(debug_log, 'Event 4 ', 30), 'lazarus: Stop (Ctrl+F2) ended the program')
    time.sleep(3)
    screenshot('debugger-stopped-program')
    # Asked to end, the IDE asks to save the project (its session holds
    # the breakpoint and the watch): Yes.
    click(1000, 14)
    key('esc')
    run('pkill -x lazarus')
    time.sleep(4)
    screenshot('debugger-ending')
    key('ret')
    ended = run('wait $!; echo ended $?', 60)
    check('ended 0' in ended, 'lazarus ended cleanly when asked to (%s)' % ended.strip().replace('\n', '; '))
    output = ide_log('dbg-ide.log')
    check('heap check' not in output, 'lazarus: no heap check report')
    if 'heap check' in output or 'ended 0' not in ended:
        print(output)
    run('pkill -x lclpaint; cd /tmp; rm -rf /tmp/dbgproj /tmp/dbgcfg')


TESTS = [test_controls, test_paint, test_pages, test_menus, test_mdi, test_synedit, test_lists, test_ide,
         test_debugger]

try:
    if not wait_for('fpos login: ', 180):
        check(False, 'a login prompt on the serial console')
        raise SystemExit(1)
    type_on_serial(b'user\r')
    wait_for('Password: ', 10)
    type_on_serial(b'user\r')
    time.sleep(8)
    # The heap checks on for every sample (quarantine, fill patterns,
    # guards): a use after free or an overrun ends it with a report.
    run('export HEAP_CHECKS=all')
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
