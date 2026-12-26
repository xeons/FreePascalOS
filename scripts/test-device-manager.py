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
    Devices and drivers page opens it;
  - the device manager's part (/dev/devices, stage M2): an RTL8139 under
    driver.disable=rtl8139 is "disabled" with its status code and
    reason in devices --json, devices show and why, and in the Device
    Manager (its status line on its Driver page); devices timeline has
    the boot's bindings;
  - an NVMe drive added to an empty PCI Express root port through
    QEMU's monitor and found by devices rescan (as root) appears live:
    the open Device Manager hears the events and reads the devices
    again (one more device, its timeline), and devices events prints the
    node added and nvme bound;
  - the timeline's filter by kind and severity (--timeline-kind,
    --timeline-severity: fewer events than the whole);
  - its actions (stage M3, devicemanager --act): the PS/2 mouse port
    restarted, disabled and enabled after the box showing what it
    affects (Enter goes on, root's password as the administrator's), the
    system volume's controller refused as protected; the hot plugged
    NVMe drive reset (Reset Device), then safely removed (Eject: its
    slot powered off), and Scan for Hardware Changes;
  - the pages and tools of the driver pane (stages M4 to M6, --say-page
    and --answer): Resources with the resource ledger, Driver with the
    module copy and its signature, Parity (kernel/parity's nvme file),
    Health and History, the By host view; checking mode, fault
    injection and the trace ring of the hot plugged NVMe drive turned
    on and off, its module restarted on a fresh copy and rolled back,
    and a module of the index loaded.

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
    os.makedirs(OUTPUT, exist_ok=True)
    with open(os.path.join(OUTPUT, 'devices.json'), 'w') as saved:
        json.dump(tree, saved, indent=1)
    ids = [device['id'] for device in tree['devices']]
    check('each device once', len(ids) == len(set(ids)), repr(sorted({i for i in ids if ids.count(i) > 1})))
    kernel = [device['kernelId'] for device in tree['devices'] if device.get('kernelId')]
    check('each kernel node in one entry', len(kernel) == len(set(kernel)),
          repr(sorted({k for k in kernel if kernel.count(k) > 1})))
    check('every kernel node placed by its bus', not any(i.startswith('node/') for i in ids),
          repr([i for i in ids if i.startswith('node/')]))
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
    check('the USB tablet is there', len(tablet) == 1,
          repr([(d['id'], d['identifiers']) for d in tree['devices'] if d['bus'] == 'usb']))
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


def run_as_root(session, command, output, seconds=60):
    """Runs command as root through su (root's password typed), its
    output in the file output; that file's text."""
    machine = session.machine
    start = len(machine.received)
    machine.type_on_serial(('su -c "%s > %s 2>&1" root; m=42; echo STEP-$m\r' % (command, output)).encode())
    if machine.wait_for('Password: ', 10, start):
        machine.type_on_serial(b'root\r')
    machine.wait_for('STEP-42', seconds, start)
    return session.output('cat ' + output)


def test_device_manager_states(session, tree):
    """The RTL8139 left to driver.disable=: disabled, with its reason."""
    rtl = with_identifier(tree or {}, '10ec:8139')
    check('the RTL8139 is a device', len(rtl) == 1, repr([d['id'] for d in (tree or {}).get('devices', [])][:40]))
    if not rtl:
        return None
    check('devices --json: it is disabled with its status code',
          rtl[0]['status'] == 'disabled' and rtl[0].get('statusCode') == 'DEVICE-DISABLED/DRIVER-DISABLED',
          repr({key: rtl[0].get(key) for key in ('status', 'statusCode', 'statusText')}))
    check('and the reason names the driver', 'rtl8139' in rtl[0].get('statusText', ''), rtl[0].get('statusText'))
    candidates = rtl[0].get('binding', {}).get('candidates', [])
    check('its candidate rtl8139 is disabled', any(c['driver'] == 'rtl8139' and c['outcome'] == 'disabled'
                                                    for c in candidates), repr(candidates))
    shown = session.output('devices show ' + rtl[0]['id'])
    check('devices show: disabled with the reason and code',
          re.search(r'Status:\s+\[off\] Disabled: [^\n]*rtl8139', shown) is not None and
          'DEVICE-DISABLED/DRIVER-DISABLED' in shown, shown[-800:])
    why = session.output('devices why 10ec:8139')
    check('devices why: its driver is disabled', 'Disabled: its driver is disabled (driver.disable=rtl8139)' in why and
          re.search(r'disabled\s+rtl8139 by', why) is not None, why[-400:])
    timeline = session.output('devices timeline')
    check('devices timeline has the boot\'s bindings', re.search(r'bound (xhci|ahci|virtio)', timeline) is not None,
          timeline[-600:])
    return rtl[0]['id']


def test_live(session, rtl_id):
    """The Device Manager on the disabled device; then a hot plug seen
    live by it and by devices events."""
    if rtl_id is None:
        return
    session.output('devicemanager --page driver %s > /tmp/dm3.out 2>&1 &' % rtl_id)
    status = session.wait_for_line('/tmp/dm3.out', r'status %s (\S+) (\S+): (.*)' % re.escape(rtl_id), 60)
    check('the Device Manager shows the RTL8139 disabled with its code',
          status is not None and status.group(1) == 'disabled' and
          status.group(2) == 'DEVICE-DISABLED/DRIVER-DISABLED', status.group(0) if status else '')
    check('and the reason', status is not None and 'rtl8139' in status.group(3), status.group(0) if status else '')
    before = session.wait_for_line('/tmp/dm3.out', r'devices (\d+) interrupts', 20)
    time.sleep(3)
    session.shot('device-manager-disabled-driver')
    session.output('devices events -t 45 > /tmp/events.log 2>&1 &')
    time.sleep(2)
    answer = session.machine.monitor_command('device_add nvme,id=hotnvme,bus=hotport,serial=hotplug1,drive=hot')
    check('QEMU added an NVMe drive', 'Error' not in (answer or ''), repr(answer))
    time.sleep(2)
    rescanned = run_as_root(session, 'devices rescan', '/tmp/rescan.out', 90)
    check('devices rescan (as root) found it', re.search(r'rescanned: [1-9]\d* functions arrived', rescanned)
          is not None, rescanned[-400:])
    added = session.wait_for_line('/tmp/dm3.out', r'event added (\d+)', 30)
    check('the open Device Manager heard the node added', added is not None)
    updated = session.wait_for_line('/tmp/dm3.out', r'(updated|resync) generation (\d+)', 30)
    check('and read the devices again', updated is not None)
    after = None
    deadline = time.time() + 30
    while time.time() < deadline:
        lines = [re.search(r'devices (\d+) interrupts', line) for line in session.program_lines('/tmp/dm3.out')]
        counts = [int(match.group(1)) for match in lines if match]
        if before and counts and counts[-1] > int(before.group(1)):
            after = counts[-1]
            break
        time.sleep(1)
    check('with the drive in its tree', after is not None, repr(before.group(0) if before else None))
    bound = session.wait_for_line('/tmp/dm3.out', r'event bound \d+ nvme', 30)
    check('and heard nvme bound', bound is not None)
    time.sleep(2)
    session.shot('device-manager-hot-plugged')
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(45)
    events = session.output('cat /tmp/events.log')
    check('devices events printed the node added', re.search(r'#\d+\s+pci/\S+\s+added', events) is not None,
          events[-600:])
    check('and nvme bound', re.search(r'pci/\S+\s+bound nvme, started', events) is not None, events[-600:])
    listed = session.output('devices tree')
    check('devices tree has the NVMe controller with nvme', re.search(r'\] #\d+  driver nvme', listed) is not None,
          listed[-600:])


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


def device_action(session, device_id, key, output):
    """devicemanager --act KEY on device_id, going on in its box; the
    line that ends the action."""
    # Quoted: an ACPI device's identifier is its namespace path (acpi/\_SB_...).
    session.output("devicemanager --act %s '%s' > %s 2>&1 &" % (key, device_id, output))
    impact = session.wait_for_line(output, r'action %s %s (\S+) affected (\d+) users (\d+)' %
                                   (key, re.escape(device_id)), 60)
    check('%s: the Device Manager shows what it affects' % key, impact is not None and
          impact.group(1) not in ('refused', 'forced-only') and (key == 'enable' or int(impact.group(2)) >= 1),
          impact.group(0) if impact else '')
    time.sleep(2)
    session.shot('device-manager-%s-impact' % key)
    session.machine.monitor_command('sendkey ret')
    if session.wait_for_line(output, r'password-asked', 10):
        session.machine.type_keys('root\n')
    # A change that could cost control of the machine (an input device
    # in use): kept with Keep, which has the focus.
    if session.wait_for_line(output, r'keep-asked \d+', 8):
        time.sleep(1)
        session.machine.monitor_command('sendkey ret')
    ended = session.wait_for_line(output, r'action %s %s (done|not done.*|refused.*|cancelled)' %
                                  (key, re.escape(device_id)), 90)
    check('%s: done' % key, ended is not None and ended.group(1) == 'done', ended.group(0) if ended else '')
    status = session.wait_for_line(output, r'status %s (\S+)' % re.escape(device_id), 30)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    return status.group(1) if status else None


def test_actions(session, tree):
    """Restart, disable and enable the PS/2 mouse port; the system
    volume's controller protected."""
    mouse = with_identifier(tree or {}, 'acpi:PNP0F13')
    check('the PS/2 mouse port is a device', len(mouse) == 1,
          repr([d['id'] for d in (tree or {}).get('devices', []) if 'acpi' in d['id']][:30]))
    if mouse:
        mouse_id = mouse[0]['id']
        status = device_action(session, mouse_id, 'restart', '/tmp/dm-restart.out')
        check('restart: the port is started again', status == 'started', repr(status))
        status = device_action(session, mouse_id, 'disable', '/tmp/dm-disable.out')
        check('disable: the port is left without a driver', status not in (None, 'started'), repr(status))
        status = device_action(session, mouse_id, 'enable', '/tmp/dm-enable.out')
        check('enable: the port is started again', status == 'started', repr(status))
    test_undo(session, mouse[0]['id'] if mouse else None)
    session.output('devicemanager --act restart pci/0000:00:1f.2 > /tmp/dm-protected.out 2>&1 &')
    refused = session.wait_for_line('/tmp/dm-protected.out', r'action restart pci/0000:00:1f.2 refused: (.*)', 60)
    protected = session.wait_for_line('/tmp/dm-protected.out', r'action restart pci/0000:00:1f.2 forced-only', 5)
    check('the system volume\'s controller is refused as protected', refused is not None and protected is not None,
          refused.group(0) if refused else '')
    time.sleep(2)
    session.shot('device-manager-protected')
    session.machine.monitor_command('sendkey ret')
    time.sleep(1)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    test_reset_eject_rescan(session)


def undo_newest(session, output):
    """devicemanager --act undo: Edit > Undo, going on in its box."""
    session.output('devicemanager --act undo > %s 2>&1 &' % output)
    shown = session.wait_for_line(output, r'undo #(\d+) ', 60)
    time.sleep(2)
    session.machine.monitor_command('sendkey ret')
    if session.wait_for_line(output, r'password-asked', 10):
        session.machine.type_keys('root\n')
    ended = session.wait_for_line(output, r'undo #(\d+) (done|not done.*|cancelled)', 90)
    time.sleep(1)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    return ended


def test_undo(session, mouse_id):
    """Disable and Enable are kept and journalled; Edit > Undo undoes the
    newest (the enable: the port without a driver), then that undo."""
    if not mouse_id:
        return
    listed = run_as_root(session, 'devices actions', '/tmp/dm-actions.out', 30)
    check('undo: the window\'s disable and enable are kept with their undo',
          re.search(r'disable acpi/\S+ .*\(undo: enable', listed) is not None and
          re.search(r'enable acpi/\S+ .*\(undo: disable', listed) is not None, listed[-500:])
    first = undo_newest(session, '/tmp/dm-undo1.out')
    check('undo: Edit > Undo undoes the enable', first is not None and first.group(2) == 'done',
          first.group(0) if first else '')
    shown = session.output("devices show '%s'" % mouse_id)
    check('undo: the port is without a driver again', re.search(r'Code:\s+DEVICE-UNBOUND/BY-ADMINISTRATOR', shown) is not None,
          shown[-300:])
    second = undo_newest(session, '/tmp/dm-undo2.out')
    check('undo: and undoing that gives it its driver again', second is not None and second.group(2) == 'done',
          second.group(0) if second else '')
    # Its driver's start may take a moment (the PS/2 mouse's reset).
    for attempt in range(6):
        shown = session.output("devices show '%s'" % mouse_id)
        if re.search(r'Status:\s+\[ok\] Started', shown):
            break
        time.sleep(2)
    status_line = re.search(r'Status:.*', shown)
    check('undo: the port has its driver', re.search(r'Status:\s+\[ok\] Started', shown) is not None,
          status_line.group(0) if status_line else shown[-300:])


def page_lines(session, device_id, key, output, view=None):
    """The lines of device_id's page KEY as the window shows it
    (--say-page)."""
    session.output("devicemanager --say-page %s--page %s '%s' > %s 2>&1 &" %
                   ('--view %s ' % view if view else '', key, device_id, output))
    ended = session.wait_for_line(output, r'page-end %s' % key, 60)
    # Each line as the window says it ("devicemanager: page-line TEXT").
    lines = [re.sub(r'^(devicemanager: )?page-line ', '', line) for line in session.program_lines(output)
             if re.match(r'^(devicemanager: )?page-line ', line)]
    time.sleep(1)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    return ended is not None, lines, '\n'.join(lines[-12:])


def tool_action(session, key, device_id, answer, output):
    """devicemanager --act KEY --answer ANSWER on device_id, root's
    password given to the system settings service; the line that ends
    it."""
    session.output("devicemanager --act %s --answer '%s' '%s' > %s 2>&1 &" % (key, answer, device_id, output))
    if session.wait_for_line(output, r'password-asked', 20):
        session.machine.type_keys('root\n')
    ended = session.wait_for_line(output, r'action %s %s.* (done.*|not done.*|refused.*|cancelled)$' %
                                  (re.escape(key), re.escape(device_id)), 120)
    time.sleep(1)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    return ended.group(0) if ended else session.output('cat ' + output)[-300:]


def test_driver_tools(session, nvme_id):
    """The driver pane's pages (Resources with the ledger, Driver with
    the module and its signature, Health, History, Parity), the By host
    view, and the driver tools of the Action menu: checking mode, fault
    injection, the trace ring, a fresh module copy and its roll back,
    and loading a module."""
    shown, lines, text = page_lines(session, nvme_id, 'resources', '/tmp/dm-page-resources.out')
    check('Resources page: the resource ledger\'s holdings', shown and
          any('Held by its driver (the resource ledger)' in line for line in lines), text[-400:])
    shown, lines, text = page_lines(session, nvme_id, 'driver', '/tmp/dm-page-driver.out')
    check('Driver page: its module and signature', shown and any(line.startswith('Module:     nvme, copy') for line in lines)
          and any(line.startswith('Signature:  signed') for line in lines), text[-600:])
    check('Driver page: the developer tools\' switches', any('Checking mode: off' in line for line in lines) and
          any('Fault injection: none' in line for line in lines) and any('Trace ring: off' in line for line in lines),
          text[-600:])
    shown, lines, text = page_lines(session, nvme_id, 'parity', '/tmp/dm-page-parity.out')
    check('Parity page: the NVMe driver follows Linux\'s', shown and
          any(line.startswith('Follows:    Linux 7.3.7 drivers/nvme/host') for line in lines), text[-400:])
    shown, lines, text = page_lines(session, nvme_id, 'health', '/tmp/dm-page-health.out')
    check('Health page: shown', shown and len(lines) > 0, text[-300:])
    shown, lines, text = page_lines(session, nvme_id, 'history', '/tmp/dm-page-history.out')
    check('History page: its states and recoveries', shown and 'States:' in lines and
          any(line.startswith('Recoveries:') or line.startswith('Recovery:') for line in lines), text[-400:])
    shown, lines, text = page_lines(session, nvme_id, 'overview', '/tmp/dm-view-host.out', view='host')
    text = session.output('cat /tmp/dm-view-host.out')
    check('By host view: chosen', 'view host' in text, text[-300:])
    ended = tool_action(session, 'check-driver', nvme_id, 'yes', '/tmp/dm-check.out')
    check('checking mode: turned on for nvme', re.search(r'check-driver \S+ on done', ended) is not None, ended)
    modules = session.output('cat /dev/modules')
    check('checking mode: /dev/modules lists nvme', re.search(r'^checking .*nvme', modules, re.M) is not None,
          modules[-300:])
    ended = tool_action(session, 'check-driver', nvme_id, 'yes', '/tmp/dm-check2.out')
    check('checking mode: and off again', re.search(r'check-driver \S+ off done', ended) is not None, ended)
    ended = tool_action(session, 'inject', nvme_id, 'fault-after=1000000', '/tmp/dm-inject.out')
    modules = session.output('cat /dev/modules')
    check('fault injection: armed for nvme', 'done' in ended and
          re.search(r'^inject nvme: fault-after=1000000', modules, re.M) is not None, ended + modules[-200:])
    ended = tool_action(session, 'inject', nvme_id, 'clear', '/tmp/dm-inject2.out')
    modules = session.output('cat /dev/modules')
    check('fault injection: cleared', 'done' in ended and 'inject nvme:' not in modules, ended)
    ended = tool_action(session, 'trace', nvme_id, 'yes', '/tmp/dm-trace.out')
    check('trace ring: on', re.search(r'trace \S+ on done', ended) is not None, ended)
    # Each disk read a little (the hot plugged drive's among them), then
    # the ring.
    shown = run_as_root(session, "for d in \\$(ls /dev | grep -E '^disk[0-9]+\\$'); do dd if=/dev/\\$d of=/dev/null "
                        "bs=4096 count=16; done; devices drivers trace '%s' show" % nvme_id, '/tmp/dm-trace-show.out', 60)
    check('trace ring: the requests of a read', re.search(r'trace ring of', shown) is not None and
          re.search(r'(->|<-) ', shown) is not None, shown[-400:])
    ended = tool_action(session, 'trace', nvme_id, 'yes', '/tmp/dm-trace2.out')
    check('trace ring: off', re.search(r'trace \S+ off done', ended) is not None, ended)
    ended = tool_action(session, 'restart-module', nvme_id, 'yes', '/tmp/dm-restart-module.out')
    check('restart module: a fresh copy of nvme', re.search(r'restart-module \S+ nvme done', ended) is not None, ended)
    ended = tool_action(session, 'rollback-module', nvme_id, 'yes', '/tmp/dm-rollback-module.out')
    check('roll back module: the copy before', re.search(r'rollback-module \S+ nvme done', ended) is not None, ended)
    shown = session.output("devices show '%s'" % nvme_id)
    check('the drive has nvme after the copies changed', re.search(r'Status:\s+\[ok\] Started', shown) is not None,
          shown[-300:])
    ended = tool_action(session, 'load-module', nvme_id, 'e1000', '/tmp/dm-load-module.out')
    modules = session.output('cat /dev/modules')
    check('load module: e1000 from the index', 'done' in ended and
          re.search(r'^loaded e1000 ', modules, re.M) is not None, ended + modules[-200:])


def test_kept_driver(session, rtl_id):
    """Enable Driver on the RTL8139 its driver.disable= left without a
    driver, then Disable Driver: kept through the system settings
    service, journalled; the Firmware and Dependencies pages."""
    if not rtl_id:
        return
    ended = tool_action(session, 'enable-driver', rtl_id, 'yes', '/tmp/dm-enable-driver.out')
    check('Enable Driver: rtl8139 enabled and kept', 'done' in ended, ended)
    actions = run_as_root(session, 'devices actions', '/tmp/dm-actions2.out', 30)
    check('Enable Driver: journalled', re.search(r'driver-enable rtl8139', actions) is not None, actions[-300:])
    ended = tool_action(session, 'disable-driver', rtl_id, 'yes', '/tmp/dm-disable-driver.out')
    check('Disable Driver: rtl8139 disabled again', 'done' in ended, ended)
    shown, lines, text = page_lines(session, rtl_id, 'firmware', '/tmp/dm-page-firmware.out')
    check('Firmware page: shown', shown and any(line.startswith('Loaded:') for line in lines), text[-300:])
    shown, lines, text = page_lines(session, rtl_id, 'dependencies', '/tmp/dm-page-dependencies.out')
    check('Dependencies page: suppliers and consumers', shown and 'Needs (suppliers):' in lines and
          'Needed by (consumers):' in lines, text[-300:])


def test_reset_eject_rescan(session):
    """Reset Device, Safely Remove and Scan for Hardware Changes on the
    NVMe drive hot plugged in test_live (behind the hot plug port)."""
    listed = session.output('devices tree')
    found = re.search(r'\[(pci/[^\]]+)\] #\d+  driver nvme', listed)
    check('the hot plugged NVMe drive is there to reset and eject', found is not None, listed[-400:])
    if not found:
        return
    nvme_id = found.group(1)
    test_driver_tools(session, nvme_id)
    status = device_action(session, nvme_id, 'reset', '/tmp/dm-reset.out')
    check('reset: the drive is started again', status == 'started', repr(status))
    device_action(session, nvme_id, 'eject', '/tmp/dm-eject.out')
    # The box saying it can be unplugged was closed; now the window.
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)
    told = session.output('cat /tmp/dm-eject.out')
    check('eject: the box says it can be unplugged', 'done' in told, told[-300:])
    listed = session.output('devices show %s' % nvme_id)
    check('eject: the drive is ejected or gone with its slot powered off',
          re.search(r'DEVICE-STOPPED/EJECTED|not connected|no such device|removed', listed, re.I) is not None,
          listed[-300:])
    session.output('devicemanager --act rescan > /tmp/dm-rescan.out 2>&1 &')
    if session.wait_for_line('/tmp/dm-rescan.out', r'password-asked', 30):
        session.machine.type_keys('root\n')
    ended = session.wait_for_line('/tmp/dm-rescan.out', r'action rescan (done|not done.*|cancelled)', 90)
    check('rescan: Scan for Hardware Changes is done', ended is not None and ended.group(1).startswith('done'),
          ended.group(0) if ended else '')
    time.sleep(2)
    session.machine.monitor_command('sendkey alt-f4')
    time.sleep(2)


def test_timeline(session):
    """The timeline's filter (Devices.Timeline): kind and severity."""
    session.output('devicemanager --timeline-kind binding --timeline-severity notice > /tmp/dm-timeline.out 2>&1 &')
    shown = session.wait_for_line('/tmp/dm-timeline.out', r'timeline kind binding severity notice boots this shown (\d+)',
                                  60)
    check('the timeline filtered to bindings, notices and worse', shown is not None and int(shown.group(1)) > 0,
          shown.group(0) if shown else '')
    every = None
    session.output('devicemanager > /tmp/dm-timeline-all.out 2>&1 &')
    every = session.wait_for_line('/tmp/dm-timeline-all.out', r'timeline kind all severity info boots this shown (\d+)',
                                  60)
    check('the whole timeline shows more', every is not None and shown is not None and
          int(every.group(1)) > int(shown.group(1)), (every.group(0) if every else '') + ' / ' +
          (shown.group(0) if shown else ''))
    time.sleep(2)
    session.shot('device-manager-timeline-filtered')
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
    with open(os.path.join(work, 'hot.img'), 'wb') as image:
        image.truncate(16 * 1024 * 1024)
    # An RTL8139 its driver is disabled for, and an empty hot plug port
    # (QEMU's ACPI hot plug of bridges off, so the port's own slot is
    # the one the kernel scans: docs/architecture/device-nodes.md).
    machine = screenshots.Machine(ROOT, work, kernel_options='autologin=user driver.disable=rtl8139', qemu_arguments=(
        '-netdev', 'user,id=net1', '-device', 'rtl8139,netdev=net1',
        '-device', 'pcie-root-port,id=hotport,chassis=1,slot=1',
        '-global', 'ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off',
        '-drive', 'if=none,id=hot,format=raw,file=hot.img'))
    try:
        machine.log_in()
        session = Session(machine)
        tree = test_command(session)
        test_recording(session)
        test_report(session)
        rtl_id = test_device_manager_states(session, tree)
        test_window(session, tree)
        test_control_panel(session)
        test_live(session, rtl_id)
        test_actions(session, tree)
        test_kept_driver(session, rtl_id)
        test_timeline(session)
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
