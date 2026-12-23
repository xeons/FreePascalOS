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
Device Manager test: boots the graphical session (KVM, the user logged
in, as scripts/take-screenshots.py does) and checks

  - devices --json: QEMU's PCI functions are there, each with the
    built-in driver that took it (xhci, virtio-*, bochs, hd-audio, ahci), the
    host bridge the PCI core's; the USB tablet under the xHCI
    controller's root hub, its HID interface taken; the ACPI root bridge
    and the PS/2 devices; interrupt sources, the xHCI controller's with
    interrupts counted;
  - devices tree, show, find and resources;
  - devices record and --from: a recording reads back the same devices
    (devices diff says no differences);
  - devices report writes the hardware report with devices.txt and
    devices.json, the hardware address replaced by a placeholder;
  - the Device Manager opens (the screen changes, the tree is drawn),
    searches, starts on a device and a page, and the Control Panel's
    Devices and drivers page opens it.

    scripts/test-device-manager.py

Run after `make && make userland && make esp system-disk`. Exits with 0
when every check passed. Screen dumps are left in
build/amd64/device-manager-test (DEVICE_TEST_KEEP=1 keeps the machine's
work folder too).
"""

import importlib.util
import json
import os
import re
import shutil
import sys
import tempfile
import time

from PIL import Image, ImageChops

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPECIFICATION = importlib.util.spec_from_file_location('take_screenshots',
                                                       os.path.join(ROOT, 'scripts', 'take-screenshots.py'))
screenshots = importlib.util.module_from_spec(SPECIFICATION)
SPECIFICATION.loader.exec_module(screenshots)

OUTPUT = os.path.join(ROOT, 'build', 'amd64', 'device-manager-test')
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

    def output(self, command, seconds=60):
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
        return (text[begin + 1:end] if end >= 0 else text).replace('\r', '')

    def program_lines(self, path):
        return self.output('cat ' + path).split('\n')

    def wait_for_line(self, path, pattern, seconds=30):
        """The last match of pattern in a program's output file, waiting
        for one."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            found = None
            for line in self.program_lines(path):
                match = re.search(pattern, line)
                if match:
                    found = match
            if found:
                return found
            time.sleep(1)
        return None

    def place(self, path, name, seconds=20):
        found = self.wait_for_line(path, r'place %s (-?\d+) (-?\d+)' % re.escape(name), seconds)
        return (int(found.group(1)), int(found.group(2))) if found else None

    def shot(self, name):
        os.makedirs(OUTPUT, exist_ok=True)
        path = os.path.join(OUTPUT, name + '.png')
        self.machine.screenshot(path)
        return path


def read_json(session, command):
    """The JSON command prints (into a file first, then shown between
    markers, so the shell's echo cannot mix in)."""
    session.output(command + ' > /tmp/out.json 2>/tmp/out.err; echo status $? > /tmp/out.status', 120)
    status = session.output('cat /tmp/out.status')
    text = session.output('echo BEGIN-JSON; cat /tmp/out.json; echo END-JSON', 120)
    begin = text.find('BEGIN-JSON\n')
    end = text.rfind('END-JSON')
    if begin < 0 or end < 0:
        return None, status + text[-400:]
    try:
        return json.loads(text[begin + len('BEGIN-JSON\n'):end]), status
    except ValueError as error:
        return None, '%s: %s' % (error, text[begin:begin + 400])


def devices_with(tree, **wanted):
    found = []
    for device in tree.get('devices', []):
        if all(device.get(key) == value for key, value in wanted.items()):
            found.append(device)
    return found


def with_identifier(tree, identifier):
    return [device for device in tree.get('devices', []) if identifier in device.get('identifiers', [])]


def test_command(session):
    tree, detail = read_json(session, 'devices --json')
    check('devices --json prints the tree', tree is not None and tree.get('format') == 1, detail)
    if tree is None:
        return None
    pci = [device for device in tree['devices'] if device['bus'] == 'pci' and '.' in device['id']]
    check('QEMU\'s PCI functions are there', len(pci) >= 6, repr([device['id'] for device in pci]))
    drivers = {device['driver'] for device in pci}
    # The device manager's driver names (Io.BuiltinDrivers); virtio's
    # are per device kind (virtio-blk, virtio-net, virtio-gpu).
    for driver in ('xhci', 'virtio-', 'bochs', 'hd-audio', 'ahci'):
        found = any(name == driver or (driver.endswith('-') and name.startswith(driver)) for name in drivers)
        check('a PCI function taken by ' + driver.rstrip('-'), found, repr(sorted(drivers)))
    host = with_identifier(tree, '8086:29c0')
    check('the host bridge is the PCI core\'s', len(host) == 1 and host[0]['status'] == 'started' and
          host[0]['driverImplied'], repr(host))
    xhci = [device for device in pci if device['driver'] == 'xhci']
    tablet = with_identifier(tree, 'usb:v0627p0001')
    check('the USB tablet is there', len(tablet) == 1, repr([d['id'] for d in tree['devices'] if d['bus'] == 'usb']))
    if tablet and xhci:
        hub = [device for device in tree['devices'] if device['id'] == tablet[0]['parent']]
        check('the tablet is on the xHCI controller\'s root hub',
              len(hub) == 1 and hub[0]['parent'] == xhci[0]['id'], repr(hub))
        parts = [device for device in tree['devices'] if device['parent'] == tablet[0]['id']]
        check('its HID interface has a class driver',
              len(parts) >= 1 and parts[0]['status'] == 'started' and parts[0]['driver'] != '', repr(parts))
        check('the tablet is input', 'input' in tablet[0]['groups'], repr(tablet[0]['groups']))
    check('the ACPI root bridge (PNP0A08)', len(with_identifier(tree, 'acpi:PNP0A08')) >= 1)
    check('the PS/2 keyboard (PNP0303)', len(with_identifier(tree, 'acpi:PNP0303')) >= 1)
    check('the network interface', any(device['id'].startswith('net/') for device in tree['devices']))
    interrupts = tree.get('interrupts', [])
    check('interrupt sources', len(interrupts) >= 3, repr(interrupts[:3]))
    if xhci:
        counted = [source for source in interrupts
                   if any(owner.get('device') == xhci[0]['id'] for owner in source['owners'])]
        check('the xHCI controller\'s interrupts are counted', counted and counted[0]['count'] > 0, repr(counted))
    check('a user sees no addresses', not tree.get('root'), repr(tree.get('root')))
    listed = session.output('devices')
    check('devices lists by type', 'USB controllers' in listed and 'devices:' in listed, listed[-600:])
    shown_tree = session.output('devices tree')
    check('devices tree shows the root bus', 'PCI root bus 0000:00' in shown_tree, shown_tree[-600:])
    if xhci:
        shown = session.output('devices show ' + xhci[0]['id'])
        check('devices show: the controller\'s driver', 'Driver:      xhci' in shown, shown[-600:])
    found = session.output('devices find 0627:0001')
    check('devices find: the tablet by its identifier', 'usb/' in found and '(no devices match)' not in found,
          found[-400:])
    resources = session.output('devices resources')
    check('devices resources lists the interrupts', 'Interrupts (' in resources, resources[-600:])
    missing = session.output('devices show pci/9999:99:99.9; echo status $?')
    check('an unknown device is an error', 'status 1' in missing, missing)
    return tree


def test_recording(session):
    recorded = session.output('devices record /tmp/rec', 120)
    check('devices record', 'Recorded' in recorded, recorded)
    tree, detail = read_json(session, 'devices --from /tmp/rec --json')
    check('the recording reads back', tree is not None and len(tree.get('devices', [])) > 10, detail)
    diff = session.output('devices diff /tmp/rec now', 120)
    check('no differences between the recording and now', 'No differences.' in diff, diff[-600:])


def test_report(session):
    written = session.output('devices report -o /tmp/reports', 300)
    check('devices report writes the report', 'Report written' in written, written[-600:])
    listing = session.output('ls /tmp/reports/*')
    check('with devices.txt and devices.json', 'devices.txt' in listing and 'devices.json' in listing, listing)
    check('and report.txt', 'report.txt' in listing, listing)
    names = session.output('ls /tmp/reports').split()
    folder = '/tmp/reports/' + names[0] if len(names) == 1 else '/tmp/reports'
    leaked = session.output('cat %s/devices.json %s/devices.txt | grep -c 52:54:00' % (folder, folder))
    check('no hardware address in it', leaked.strip().endswith('0'), leaked)
    kept = session.output('cat %s/devices.json | grep -c address-1' % folder)
    check('a placeholder in its place', not kept.strip().endswith('0') and kept.strip()[-1:].isdigit(), kept)


def changed_fraction(first, second):
    a = Image.open(first).convert('RGB')
    b = Image.open(second).convert('RGB')
    difference = ImageChops.difference(a, b).convert('L').point(lambda value: 255 if value > 16 else 0)
    histogram = difference.histogram()
    return histogram[255] / float(a.width * a.height)


def distinct_colours(path, box):
    picture = Image.open(path).convert('RGB').crop(box)
    return len(picture.getcolors(1 << 20) or [])


def test_window(session, tree):
    before = session.shot('desktop')
    session.output('devicemanager > /tmp/dm.out 2>&1 &')
    read = session.wait_for_line('/tmp/dm.out', r'devices (\d+) interrupts (\d+)', 60)
    check('the Device Manager reads the devices', read is not None and int(read.group(1)) > 10,
          read.group(0) if read else '')
    tree_place = session.place('/tmp/dm.out', 'tree')
    search = session.place('/tmp/dm.out', 'search')
    check('it says where its tree and search box are', tree_place is not None and search is not None)
    time.sleep(3)
    opened = session.shot('device-manager')
    check('the screen changes when it opens', changed_fraction(before, opened) > 0.15,
          '%.3f' % changed_fraction(before, opened))
    if tree_place:
        x, y = tree_place
        colours = distinct_colours(opened, (max(0, x - 120), max(0, y - 200), x + 120, y + 200))
        check('the tree is drawn (text and icons)', colours > 12, str(colours))
    if search:
        session.machine.click(*search)
        session.machine.type_keys('xhci')
        searched = session.wait_for_line('/tmp/dm.out', r'search (\S+)', 20)
        check('the search box filters', searched is not None and searched.group(1) == 'xhci',
              searched.group(0) if searched else '')
        time.sleep(2)
        filtered = session.shot('device-manager-search')
        check('the tree changes with the search', changed_fraction(opened, filtered) > 0.01)
    attention = session.place('/tmp/dm.out', 'attention')
    if attention:
        session.machine.click(*attention)
        toggled = session.wait_for_line('/tmp/dm.out', r'filter attention (\S+)', 20)
        check('Needs attention filters', toggled is not None and toggled.group(1) == 'on')
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    xhci = [device for device in (tree or {}).get('devices', []) if device.get('driver') == 'xhci']
    if xhci:
        session.output('devicemanager --view connection --page resources %s > /tmp/dm2.out 2>&1 &' % xhci[0]['id'])
        chose = session.wait_for_line('/tmp/dm2.out', r'chose (\S+)', 60)
        check('it starts on the device asked for', chose is not None and chose.group(1) == xhci[0]['id'],
              chose.group(0) if chose else '')
        page = session.wait_for_line('/tmp/dm2.out', r'page (\S+)', 20)
        check('on the page asked for', page is not None and page.group(1) == 'resources')
        time.sleep(3)
        session.shot('device-manager-xhci-resources')
        for view in ('resource', 'type'):
            button = session.place('/tmp/dm2.out', 'view-' + view)
            if button:
                session.machine.click(*button)
                switched = session.wait_for_line('/tmp/dm2.out', r'view %s' % view, 20)
                check('the %s view button' % view, switched is not None)
                time.sleep(2)
                session.shot('device-manager-by-' + view)
        session.machine.monitor_command('sendkey alt-f4')
        time.sleep(2)


def test_control_panel(session):
    session.output('controlpanel devices > /tmp/cp.out 2>&1 &')
    button = session.place('/tmp/cp.out', 'devices-open', 60)
    check('the Control Panel has a Devices and drivers page', button is not None)
    if button is None:
        return
    time.sleep(2)
    session.shot('control-panel-devices')
    session.machine.click(*button)
    started = session.wait_for_line('/tmp/cp.out', r'started devicemanager', 20)
    check('its button opens the Device Manager', started is not None)
    time.sleep(4)
    session.shot('control-panel-opened-device-manager')
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)


def main():
    if not os.path.exists(os.path.join(ROOT, 'build/amd64/system-disk.img')):
        print('DEVICE MANAGER TEST: build the system disk first (make esp system-disk)')
        sys.exit(2)
    shutil.rmtree(OUTPUT, ignore_errors=True)
    work = tempfile.mkdtemp(prefix='fpos-devices-')
    machine = screenshots.Machine(ROOT, work)
    try:
        machine.log_in()
        session = Session(machine)
        tree = test_command(session)
        test_recording(session)
        test_report(session)
        test_window(session, tree)
        test_control_panel(session)
    finally:
        machine.stop()
        if not os.environ.get('DEVICE_TEST_KEEP'):
            shutil.rmtree(work, ignore_errors=True)
    if failures:
        print('DEVICE MANAGER TEST FAILED: ' + ', '.join(failures))
        sys.exit(1)
    print('DEVICE MANAGER TEST PASSED')


if __name__ == '__main__':
    main()
