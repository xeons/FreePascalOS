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
Processors test: boots the graphical session (KVM, the user logged in,
as scripts/take-screenshots.py does) on two packages of two cores with
two threads each, in two memory nodes (-smp 8,sockets=2,cores=2,threads=2),
and drives the Control Panel's Power and Processors pages and the task
manager, reading where their controls are from what they print
("place NAME X Y") and checking the result with the command-line tools:

  - the Power page: Performance chosen and applied is the kernel's power
    profile (powerstat --profile) and the system's settings keep it;
    Balanced again;
  - the Processors page reads 8 processors in 2 packages and 4 cores;
  - the task manager's affinity dialog, opened from a busy program's
    menu, keeps it to processors 2 and 3: taskset -p reports 2-3;
  - booted with realtimelimit=1, its real-time dialog's deadline policy
    (2 ms of every 10 ms) is refused by admission control, said in a
    message box;
  - a group made with cpulimit (as root) shows on the Groups tab, and
    its cap made there with the group dialog is what cpulimit lists.

    scripts/test-processors.py

Run after `make && make userland && make esp system-disk`. Exits with 0
when every check passed. Screen dumps of each step are left in
build/amd64/processors-test (PROCESSORS_TEST_KEEP=1 keeps the machine's
work folder too).
"""

import importlib.util
import os
import re
import shutil
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPECIFICATION = importlib.util.spec_from_file_location('take_screenshots',
                                                       os.path.join(ROOT, 'scripts', 'take-screenshots.py'))
screenshots = importlib.util.module_from_spec(SPECIFICATION)
SPECIFICATION.loader.exec_module(screenshots)

OUTPUT = os.path.join(ROOT, 'build', 'amd64', 'processors-test')
failures = []


def check(name, passed, detail=''):
    print(('PASS ' if passed else 'FAIL ') + name + ('' if passed or not detail else ': ' + detail))
    if not passed:
        failures.append(name)


class Session:
    """The machine and what its shell and programs print."""

    def __init__(self, machine):
        self.machine = machine
        self.serial = 0

    def output(self, command, seconds=30):
        """Runs command on the serial shell; what it printed."""
        self.serial += 1
        marker = 'MARK%d' % self.serial
        start = len(self.machine.received)
        joiner = b' ' if command.rstrip().endswith('&') else b'; '
        self.machine.type_on_serial(command.encode() + joiner + b'echo ' + marker.encode() + b'-$((1+1))\r')
        self.machine.wait_for(marker + '-2', seconds, start)
        text = self.machine.received[start:].decode('utf-8', 'replace')
        end = text.rfind(marker + '-2')
        begin = text.find('\n')
        return text[begin + 1:end] if end >= 0 else text

    def program_lines(self, path):
        return self.output('cat ' + path).replace('\r', '').split('\n')

    def wait_for_line(self, path, pattern, seconds=30):
        """The first match of pattern in a program's output file, waiting
        for it."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            for line in self.program_lines(path):
                match = re.search(pattern, line)
                if match:
                    return match
            time.sleep(1)
        return None

    def place(self, path, name, seconds=20):
        """The newest place NAME of a program."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            found = None
            for line in self.program_lines(path):
                match = re.match(r'place %s (-?\d+) (-?\d+)' % re.escape(name), line.strip())
                if match:
                    found = (int(match.group(1)), int(match.group(2)))
            if found:
                return found
            time.sleep(1)
        return None

    def shot(self, name):
        os.makedirs(OUTPUT, exist_ok=True)
        self.machine.screenshot(os.path.join(OUTPUT, name + '.png'))


def test_power_page(session):
    session.output('controlpanel power > /tmp/power.out 2>&1 &')
    performance = session.place('/tmp/power.out', 'power-performance')
    check('the Power page shows the profiles', performance is not None)
    if performance is None:
        return
    session.machine.click(*performance)
    apply = session.place('/tmp/power.out', 'apply')
    session.machine.click(*apply)
    applied = session.wait_for_line('/tmp/power.out', r'applied power-profile (\S+)')
    check('the Power page applies Performance', applied is not None and applied.group(1) == 'performance')
    session.shot('power-performance')
    profile = session.output('powerstat --profile')
    check('powerstat reports the Performance profile', 'power profile: performance' in profile, profile)
    kept = session.output('settings get -s Power/Profile')
    check('the system settings keep it', 'performance' in kept, kept)
    balanced = session.place('/tmp/power.out', 'power-balanced')
    session.machine.click(*balanced)
    session.machine.click(*apply)
    session.wait_for_line('/tmp/power.out', r'applied power-profile balanced')
    check('Balanced again', 'power profile: balanced' in session.output('powerstat --profile'))
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)


def test_processors_page(session):
    session.output('controlpanel processors > /tmp/processors.out 2>&1 &')
    layout = session.wait_for_line('/tmp/processors.out',
                                   r'processors (\d+) packages (\d+) cores (\d+) online (\d+) isolated (\d+)')
    check('the Processors page reads the layout', layout is not None)
    if layout:
        check('8 processors, 2 packages, 4 cores',
              (layout.group(1), layout.group(2), layout.group(3)) == ('8', '2', '4'), layout.group(0))
        check('all of them online', layout.group(4) == '8', layout.group(0))
    time.sleep(2)
    session.shot('processors-page')
    for tab in ('details', 'groups', 'startup'):
        place = session.place('/tmp/processors.out', 'processors-tab-' + tab)
        if place:
            session.machine.click(*place)
            time.sleep(2)
            session.shot('processors-' + tab)
    boot_file = session.wait_for_line('/tmp/processors.out', r'boot-file (\S*)', 5)
    check('the Startup tab finds the boot volume\'s options file',
          boot_file is not None and boot_file.group(1).endswith('FreePascalOS/options.txt'),
          boot_file.group(0) if boot_file else '')
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)


def test_affinity(session):
    session.output('settings set TaskManager/Tab 1; settings set TaskManager/SortColumn 3; '
                   'settings set TaskManager/SortAscending false')
    session.output('burn > /tmp/burn.out 2>&1 &')
    ready = session.wait_for_line('/tmp/burn.out', r'burn: ready (\d+)')
    check('a busy program runs', ready is not None)
    if ready is None:
        return
    pid = ready.group(1)
    session.output('taskmanager > /tmp/tm.out 2>&1 &')
    row = session.place('/tmp/tm.out', 'row-' + pid, 30)
    check('the task manager lists it', row is not None)
    if row is None:
        return
    session.machine.click(row[0], row[1], 'right')
    menu = session.place('/tmp/tm.out', 'menu-affinity')
    check('its menu offers Set affinity', menu is not None)
    if menu is None:
        return
    session.machine.click(*menu)
    cells = {}
    for processor in range(8):
        cells[processor] = session.place('/tmp/tm.out', 'affinity-cpu-%d' % processor, 10)
    check('the affinity dialog shows the 8 processors', all(cells.values()))
    if not all(cells.values()):
        return
    session.shot('affinity-dialog')
    for processor in (0, 1, 4, 5, 6, 7):
        session.machine.click(*cells[processor])
    session.shot('affinity-chosen')
    ok = session.place('/tmp/tm.out', 'affinity-ok')
    session.machine.click(*ok)
    said = session.wait_for_line('/tmp/tm.out', r'affinity %s (\S+)' % pid)
    check('the dialog sets processors 2 and 3', said is not None and said.group(1) == '2-3',
          said.group(0) if said else '')
    taskset = session.output('taskset -p -c ' + pid)
    check('taskset reports 2-3', re.search(r'affinity list: 2-3', taskset) is not None, taskset)
    test_admission(session, pid, row)


def test_admission(session, pid, row):
    """Booted with realtimelimit=1, a deadline of 2 ms in every 10 ms is
    more than the processors' real-time share: the dialog, through an
    administrator, says the kernel refused it (admission control)."""
    session.machine.click(row[0], row[1], 'right')
    menu = session.place('/tmp/tm.out', 'menu-realtime')
    if menu is None:
        check('its menu offers Real-time policy', False)
        return
    session.machine.click(*menu)
    deadline = session.place('/tmp/tm.out', 'realtime-policy-3')
    check('the real-time dialog opens', deadline is not None)
    if deadline is None:
        return
    session.machine.click(*deadline)
    session.shot('realtime-dialog')
    session.machine.click(*session.place('/tmp/tm.out', 'realtime-ok'))
    if session.wait_for_line('/tmp/tm.out', r'password-asked', 10):
        session.machine.type_keys('root\n')
    refused = session.wait_for_line('/tmp/tm.out', r'realtime-refused (\d+)', 20)
    check('the deadline is refused by admission control (busy)', refused is not None and refused.group(1) == '16',
          refused.group(0) if refused else '')
    time.sleep(1)
    session.shot('realtime-refused')
    session.machine.monitor_command('sendkey ret')
    time.sleep(1)
    session.machine.monitor_command('sendkey esc')
    time.sleep(1)


def test_groups(session):
    session.machine.type_on_serial(b"su -c 'cpulimit create demo'\r")
    time.sleep(1.5)
    session.machine.type_on_serial(b'root\r')
    time.sleep(3)
    listed = session.output('cpulimit list')
    check('cpulimit made the group', 'demo' in listed, listed)
    tab = session.place('/tmp/tm.out', 'tab-groups')
    check('the task manager has a Groups tab', tab is not None)
    if tab is None:
        return
    session.machine.click(*tab)
    shown = session.wait_for_line('/tmp/tm.out', r'group demo (\d+) (\d+) (\d+) (\d+) (\d+) (\d+)')
    check('the Groups tab shows the group', shown is not None)
    row = session.place('/tmp/tm.out', 'group-row-demo')
    edit = session.place('/tmp/tm.out', 'group-edit')
    if row is None or edit is None:
        check('the Groups tab says where the group and Edit are', False)
        return
    session.machine.click(*row)
    session.machine.click(*edit)
    capped = session.place('/tmp/tm.out', 'group-capped')
    check('Edit opens the group dialog', capped is not None)
    if capped is None:
        return
    session.machine.click(*capped)
    session.shot('group-dialog')
    session.machine.click(*session.place('/tmp/tm.out', 'group-ok'))
    asked = session.wait_for_line('/tmp/tm.out', r'password-asked', 10)
    if asked:
        session.machine.type_keys('root\n')
    limits = session.wait_for_line('/tmp/tm.out', r'group-limits demo (\d+) (\d+) (\d+)')
    check('the dialog caps the group at half a processor', limits is not None and limits.group(2) == '50000000',
          limits.group(0) if limits else '')
    listed = session.output('cpulimit list')
    check('cpulimit lists the cap', re.search(r'50/100 ms .*demo', listed) is not None, listed)
    time.sleep(2)
    session.shot('groups-tab')


def main():
    if not os.path.exists(os.path.join(ROOT, 'build/amd64/system-disk.img')):
        print('PROCESSORS TEST: build the system disk first (make esp system-disk)')
        sys.exit(2)
    shutil.rmtree(OUTPUT, ignore_errors=True)
    work = tempfile.mkdtemp(prefix='fpos-processors-')
    machine = screenshots.Machine(ROOT, work, smp='8,sockets=2,cores=2,threads=2', numa_nodes=2,
                                  kernel_options='autologin=user realtimelimit=1')
    try:
        machine.log_in()
        session = Session(machine)
        test_power_page(session)
        test_processors_page(session)
        test_affinity(session)
        test_groups(session)
    finally:
        machine.stop()
        if not os.environ.get('PROCESSORS_TEST_KEEP'):
            shutil.rmtree(work, ignore_errors=True)
    if failures:
        print('PROCESSORS TEST FAILED: ' + ', '.join(failures))
        sys.exit(1)
    print('PROCESSORS TEST PASSED')


if __name__ == '__main__':
    main()
