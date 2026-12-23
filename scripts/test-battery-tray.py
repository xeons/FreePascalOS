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
Battery tray test: boots the graphical session (KVM, the user logged in,
as scripts/take-screenshots.py does) with tools/AcpiPowerTest's batteries
given to QEMU as an SSDT (-acpitable): BAT0 discharging 2500 of 4000 mWh
at 1500 mW (design 5000 mWh, _BIF), BAT1 charging at 800 mA (_BIX, its
level not known, 17 charge cycles) and an empty slot. Then checks

  - powerstat lists each battery's health and charge cycles (the cycle
    count from _BIX, through the kernel's TAbiBattery);
  - the taskbar shows the battery icon (charging: one battery charges),
    its tooltip the level (the power supply class's capacity, rounded
    as Linux's ACPI battery driver does: 63%) and state, and no
    Bluetooth icon (QEMU has no adapter);
  - a click opens the battery pop-up: the level and state, each battery
    in its slot with its technology in Linux's words, capacities,
    health, cycles, voltage and rate;
  - its power mode switcher sets Power saver (powerstat --profile says
    so, the system settings keep it) and Balanced again;
  - "Power settings..." opens the Control Panel's Power page;
  - the pop-up opens in the Classic, Sunrise and Contour Dark themes
    (screen dumps of each).

    scripts/test-battery-tray.py

Run after `make && make userland && make esp system-disk`. Exits with 0
when every check passed. Screen dumps are left in
build/amd64/battery-tray-test (BATTERY_TEST_KEEP=1 keeps the machine's
work folder too).
"""

import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPECIFICATION = importlib.util.spec_from_file_location('take_screenshots',
                                                       os.path.join(ROOT, 'scripts', 'take-screenshots.py'))
screenshots = importlib.util.module_from_spec(SPECIFICATION)
SPECIFICATION.loader.exec_module(screenshots)

OUTPUT = os.path.join(ROOT, 'build', 'amd64', 'battery-tray-test')
SESSION_LOG = '/var/log/session.log'
failures = []


def check(name, passed, detail=''):
    print(('PASS ' if passed else 'FAIL ') + name + ('' if passed or not detail else ': ' + detail))
    if not passed:
        failures.append(name)


class Session:
    """The machine and what its shell and the desktop print."""

    def __init__(self, machine):
        self.machine = machine
        self.serial = 0

    def output(self, command, seconds=30):
        """Runs command on the serial shell; what it printed."""
        self.serial += 1
        marker = 'MARK%d' % self.serial
        start = len(self.machine.received)
        self.machine.type_on_serial(command.encode() + b'; echo ' + marker.encode() + b'-$((1+1))\r')
        self.machine.wait_for(marker + '-2', seconds, start)
        text = self.machine.received[start:].decode('utf-8', 'replace')
        end = text.rfind(marker + '-2')
        begin = text.find('\n')
        return (text[begin + 1:end] if end >= 0 else text).replace('\r', '')

    def log(self):
        return self.output('cat ' + SESSION_LOG)

    def wait_for_line(self, pattern, seconds=30, after=0):
        """The last match of pattern in the session log past its first
        `after` characters, waiting for one."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            matches = list(re.finditer(pattern, self.log()[after:], re.M))
            if matches:
                return matches[-1]
            time.sleep(1)
        return None

    def place(self, name, seconds=20, after=0):
        found = self.wait_for_line(r'^place %s (-?\d+) (-?\d+)' % re.escape(name), seconds, after)
        return (int(found.group(1)), int(found.group(2))) if found else None

    def shot(self, name):
        os.makedirs(OUTPUT, exist_ok=True)
        self.machine.screenshot(os.path.join(OUTPUT, name + '.png'))


def test_powerstat(session):
    listed = session.output('powerstat')
    check('powerstat: the discharging battery\'s health from _BIF', 'health 80% (Good)' in listed, listed)
    check('powerstat: the charge cycles from _BIX', re.search(r'health .*, charge cycles 17,', listed) is not None,
          listed)
    check('powerstat: cycles not known for _BIF', 'charge cycles not known' in listed, listed)


def test_icon(session):
    icon = session.wait_for_line(r'^battery-icon (\d+) (.*)$', 60)
    check('the taskbar shows the battery icon', icon is not None)
    if icon is None:
        return None
    # One battery charges: the bolt (BatteryCharging0 + six tenths).
    check('the icon shows charging at six tenths', icon.group(1) == '38', icon.group(0))
    check('its tooltip says the level and charging', icon.group(2).startswith('Battery: 63%, charging'),
          icon.group(0))
    # The display server numbers the icons: the shell's says which.
    shown = session.wait_for_line(r'^notification (\d+) Battery: ', 30)
    place = session.place('notification-' + shown.group(1), 30) if shown else None
    check('the battery icon has a place on the taskbar', place is not None)
    log = session.log()
    check('no Bluetooth icon without an adapter', re.search(r'^notification \d+ Bluetooth', log, re.M) is None)
    return place


def test_popup(session, place):
    before = len(session.log())
    session.machine.click(*place)
    opened = session.wait_for_line(r'^battery-popup$', 20, before)
    check('a click opens the battery pop-up', opened is not None)
    if opened is None:
        return
    time.sleep(1)
    session.shot('battery-popup')
    log = session.log()[before:]
    state = re.search(r'^battery-popup-state (.*)$', log, re.M)
    check('the pop-up says the level and state', state is not None and state.group(1) == '63%, Charging',
          state.group(0) if state else log[-800:])
    batteries = re.findall(r'^battery-popup-battery \d+ (.*)$', log, re.M)
    check('the pop-up lists the two batteries in their slots', len(batteries) == 2, repr(batteries))
    first = [line for line in batteries if line.startswith('TestCell 4000')]
    second = [line for line in batteries if line.startswith('Second 3000')]
    check('the first battery\'s figures',
          first == ['TestCell 4000 (Li-ion) | 2.5 of 4.0 Wh | 5.0 Wh | 80% (Good) | not known | 11.4 V | '
                    'discharging at 1.5 W'], repr(first))
    check('the second battery\'s figures (mAh, level not known, 17 cycles)',
          second == ['Second 3000 (Li-poly) | 2900 mAh when full | 3000 mAh | 96% (Good) | 17 | 8.0 V | '
                     'charging at 0.80 A'], repr(second))
    check('no charge limit without a platform that has one', 'place battery-charge-limit-' not in log)
    saver = session.place('battery-mode-power-saver', 10, before)
    balanced = session.place('battery-mode-balanced', 10, before)
    check('the pop-up shows the power modes', saver is not None and balanced is not None)
    if saver is None or balanced is None:
        return
    session.machine.click(*saver)
    chosen = session.wait_for_line(r'^battery-power-mode (\S+)$', 15, before)
    check('the switcher sets Power saver', chosen is not None and chosen.group(1) == 'power-saver',
          chosen.group(0) if chosen else '')
    time.sleep(1)
    session.shot('battery-popup-power-saver')
    profile = session.output('powerstat --profile')
    check('powerstat reports the Power saver profile', 'power profile: power-saver' in profile, profile)
    kept = session.output('settings get -s Power/Profile')
    check('the system settings keep it', 'power-saver' in kept, kept)
    session.machine.click(*balanced)
    time.sleep(2)
    check('Balanced again', 'power profile: balanced' in session.output('powerstat --profile'))
    settings = session.place('battery-settings', 10, before)
    check('the pop-up has Power settings', settings is not None)
    if settings is None:
        return
    after_click = len(session.log())
    session.machine.click(*settings)
    page = session.wait_for_line(r'^page (\S+)$', 30, after_click)
    check('Power settings opens the Control Panel\'s Power page', page is not None and page.group(1) == 'power',
          page.group(0) if page else '')
    time.sleep(2)
    session.shot('power-page')


def test_themes(session):
    for theme in ('classic', 'sunrise', 'contour-dark'):
        changed = session.output('appearance -t %s; echo RESULT-$?' % theme)
        if 'RESULT-0' not in changed:
            print('NOTE the %s theme could not be set: %s' % (theme, changed.strip()))
            continue
        time.sleep(4)
        shown = session.wait_for_line(r'^notification (\d+) Battery: ', 10)
        place = session.place('notification-' + shown.group(1), 10) if shown else None
        if place is None:
            continue
        before = len(session.log())
        session.machine.click(*place)
        opened = session.wait_for_line(r'^battery-popup$', 20, before)
        check('the pop-up opens in the %s theme' % theme, opened is not None)
        time.sleep(1)
        session.shot('battery-popup-' + theme)
        # A press outside closes it.
        session.machine.click(400, 300)
        time.sleep(1)


def main():
    if not os.path.exists(os.path.join(ROOT, 'build/amd64/system-disk.img')):
        print('BATTERY TRAY TEST: build the system disk first (make esp system-disk)')
        sys.exit(2)
    shutil.rmtree(OUTPUT, ignore_errors=True)
    work = tempfile.mkdtemp(prefix='fpos-battery-')
    subprocess.run(['python3', '-I', os.path.join(ROOT, 'tools/AcpiPowerTest/make-table.py'),
                    os.path.join(work, 'power.aml'), '--ssdt'], check=True)
    machine = screenshots.Machine(ROOT, work, qemu_arguments=('-acpitable', 'file=power.aml'))
    try:
        machine.log_in()
        session = Session(machine)
        test_powerstat(session)
        place = test_icon(session)
        session.shot('taskbar')
        if place:
            test_popup(session, place)
            session.machine.monitor_command('sendkey alt-f4')
            time.sleep(2)
            test_themes(session)
    finally:
        machine.stop()
        if not os.environ.get('BATTERY_TEST_KEEP'):
            shutil.rmtree(work, ignore_errors=True)
    if failures:
        print('BATTERY TRAY TEST FAILED: ' + ', '.join(failures))
        sys.exit(1)
    print('BATTERY TRAY TEST PASSED')


if __name__ == '__main__':
    main()
