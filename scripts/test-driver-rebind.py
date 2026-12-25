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
Stop and start test (migration phase 3, docs/architecture/stop-and-start.md):
boots q35 with the drivers phase 3 converted and, for each, while its
device is in use, restarts, rebinds, unbinds and binds its driver
through the devices command, checking that

- the action is done and its device is started again (or unbound);
- the resource ledger finds nothing left after each driver removal
  ("nothing left after its driver's removal" in the log);
- its users go on: a network card pings its gateway (each card on a
  QEMU user network of its own), a disk reads on (a second disk, never
  the system's), sound plays on;
- USB: single interfaces (usb-storage, HID, audio) restart and rebind
  without their device being set up again, a hub's restart brings the
  device behind it back, and the xHCI controller restarts, rebinds,
  unbinds, binds and cycles 5 times while the USB keyboard types, the
  USB disk reads and USB audio plays: the disk keeps its name, the
  keyboard types, every node comes back;
- unbound, a card's interface has no link and a disk's reads fail;
  bound again, they work;
- the system volume's disk (AHCI) is refused without --force;
- devices cycle under load: N restarts, each with nothing left;
- the PS/2 keyboard types before and after its port's restart and
  rebind (QEMU sendkey), the mouse port restarts beside it;
- the ACPI drivers (power.aml's batteries, AC adapter, thermal zone,
  lid and power button, the processors) restart, unbind and bind, the
  battery count, thermal policy and lid following; the EC-like and
  timer devices and the console's COM port refuse with their reasons;
  cros-ec-lpc (no Framework controller in QEMU) restarts, unbinds and
  binds;
- a second COM port (serial8250) writes before and after its restart;
- an SD card (sdhci-pci) reads after a restart, rebind and bind, and
  fails while unbound; an eMMC (QEMU's emmc) on a second sdhci-pci is an
  MMC disk and reads after its controller's restart;
- the later parts (scripts/driver_rebind_groups.py): the wireless
  layer's unregister path on the simulated radio's node (FPOS0003 in
  tools/DriverRebindTest/rebind-devices.asl), joined to wifisim's
  access point across each action; the displays: the standard VGA
  (bochs, the console's) and a virtio GPU, the console drawing again
  after each start and, with the display server up, its desktop and a
  window back on each (screen dumps) while it keeps the displays open.

    test-driver-rebind.py <esp-directory> <system-disk-image>

DRIVERS (environment, comma separated) picks the parts: net, disk,
audio, usb, refuse, cycle, input, acpi, serial, sdhci, wireless,
platform, pci, display (default all).
TEST_KERNEL_OPTIONS adds kernel options (driver.check=all: checking
mode). Exits with 0 when every check passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import types

import driver_rebind_groups as groups

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
parts = set((os.environ.get('DRIVERS') or
             'net,disk,audio,usb,refuse,cycle,input,acpi,serial,sdhci,wireless,platform,pci,display').split(','))
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'driver-rebind-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    # The usb part: the mouse behind the hub has its first interface drop
    # fail (as a controller refusing it would).
    fault = ' usbdropfault=1-8.1' if 'usb' in parts else ''
    test_drivers = ' driver.test=gpio' if 'platform' in parts else ''
    options.write(('mode=text autologin=root ' + os.environ.get('TEST_KERNEL_OPTIONS', '') + fault +
                   test_drivers).strip() + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
for name in ('blk', 'nvme', 'sata', 'stick', 'hubstick', 'sd', 'emmc'):
    with open(os.path.join(work, name + '.img'), 'wb') as image:
        # A recognizable first block for the reads.
        image.write(b'REBIND-' + name.encode() + b'\n' + bytes(512 - 8 - len(name)))
        image.truncate(32 * 1024 * 1024)
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

# (part, the device's identifier for devices, the driver, its gateway
# for the cards).
cards = [('virtio-net', '1af4:1000', '10.0.4.2'),
         ('e1000', '8086:100e', '10.0.5.2'),
         ('e1000e', '8086:10d3', '10.0.6.2'),
         ('rtl8139', '10ec:8139', '10.0.7.2')]
if os.environ.get('CARDS'):
    cards = [card for card in cards if card[0] in os.environ['CARDS'].split(',')]
machine = []
if 'net' in parts or 'cycle' in parts:
    machine += ['-netdev', 'user,id=n4,net=10.0.4.0/24', '-device', 'virtio-net-pci,netdev=n4',
                '-netdev', 'user,id=n5,net=10.0.5.0/24', '-device', 'e1000,netdev=n5',
                '-netdev', 'user,id=n6,net=10.0.6.0/24', '-device', 'e1000e,netdev=n6',
                '-netdev', 'user,id=n7,net=10.0.7.0/24', '-device', 'rtl8139,netdev=n7']
if 'disk' in parts or 'cycle' in parts:
    machine += ['-drive', 'if=none,id=blk,format=raw,file=' + os.path.join(work, 'blk.img'),
                '-device', 'virtio-blk-pci,drive=blk',
                '-drive', 'if=none,id=nv,format=raw,file=' + os.path.join(work, 'nvme.img'),
                '-device', 'nvme,drive=nv,serial=rebind1',
                # A second AHCI controller (the first holds the system
                # volume), at a known place.
                '-device', 'ahci,id=ahci2,addr=0x10',
                '-drive', 'if=none,id=sata,format=raw,file=' + os.path.join(work, 'sata.img'),
                '-device', 'ide-hd,drive=sata,bus=ahci2.0']
if 'audio' in parts:
    machine += ['-audiodev', 'none,id=snd', '-device', 'intel-hda', '-device', 'hda-duplex,audiodev=snd',
                '-device', 'AC97,audiodev=snd']
if 'usb' in parts:
    machine += ['-device', 'qemu-xhci,id=xhci', '-device', 'usb-kbd,bus=xhci.0,port=1,id=usbkbd',
                '-drive', 'if=none,id=stick,format=raw,file=' + os.path.join(work, 'stick.img'),
                '-device', 'usb-storage,bus=xhci.0,port=2,drive=stick',
                '-audiodev', 'none,id=usbsnd', '-device', 'usb-audio,bus=xhci.0,port=3,audiodev=usbsnd',
                # A hub with a mouse and a second stick behind it.
                '-device', 'usb-hub,bus=xhci.0,port=4,id=usbhub', '-device', 'usb-mouse,bus=xhci.0,port=4.1',
                '-drive', 'if=none,id=hubstick,format=raw,file=' + os.path.join(work, 'hubstick.img'),
                '-device', 'usb-storage,bus=xhci.0,port=4.2,drive=hubstick']

if 'acpi' in parts:
    subprocess.run(['python3', '-I', os.path.join(root, 'tools/AcpiPowerTest/make-table.py'),
                    os.path.join(work, 'power.aml'), '--ssdt', '--buttons'], check=True, stdout=subprocess.DEVNULL)
    machine += ['-acpitable', 'file=' + os.path.join(work, 'power.aml')]
if parts & {'wireless', 'platform'}:
    table = groups.compile_table(work)
    if table is None:
        print('[driver-rebind] FAIL: iasl (acpica) is needed for the wireless and platform parts')
        sys.exit(1)
    machine += ['-acpitable', 'file=' + table]
if 'pci' in parts:
    machine += groups.PCI_DEVICES
if 'display' in parts:
    machine += groups.DISPLAY_DEVICES
if 'sdhci' in parts:
    # Two controllers at known places: an SD card on the first, an eMMC
    # on the second (each card goes on the first free bus).
    machine += ['-device', 'sdhci-pci,addr=0x1c', '-drive',
                'if=none,id=sd,format=raw,file=' + os.path.join(work, 'sd.img'), '-device', 'sd-card,drive=sd',
                '-device', 'sdhci-pci,addr=0x1d', '-drive',
                'if=none,id=emmc,format=raw,file=' + os.path.join(work, 'emmc.img'), '-device', 'emmc,drive=emmc']
monitor_path = os.path.join(work, 'monitor.socket')
machine += ['-monitor', 'unix:%s,server,nowait' % monitor_path]
# The console's COM port is the first; the second (serial8250's) is
# written to a file.
serial_two = ['-serial', 'file:' + os.path.join(work, 'com2.log')] if 'serial' in parts else []

accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '2G', '-smp', '2'] + accelerator + [
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')] + machine + [
    '-serial', 'pipe:' + os.path.join(work, 'serial')] + serial_two + [
    '-display', 'none', '-no-reboot'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
serial_in = None
deadline = time.time() + 60
while serial_in is None and time.time() < deadline and qemu.poll() is None:
    try:
        descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
        os.set_blocking(descriptor, True)
        serial_in = os.fdopen(descriptor, 'wb', buffering=0)
    except OSError:
        time.sleep(0.1)
received = bytearray()
# Written as it arrives, so a hung or killed run still leaves it.
live_log = open(os.path.join(work, 'serial-live.log'), 'wb', buffering=0)


def collect(seconds):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                live_log.write(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for_pattern(pattern, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if re.search(pattern, received[start:]):
            return True
    return re.search(pattern, received[start:]) is not None


def wait_for(text, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return text.encode() in received[start:]


def type_line(text):
    for byte in text.encode() + b'\r':
        try:
            serial_in.write(bytes([byte]))
        except BrokenPipeError:
            return
        time.sleep(0.01)


counter = [0]


def run(command, seconds=60):
    """Runs command in the shell: the text after it and whether it
    exited with 0."""
    counter[0] += 1
    marker = 'DONE%d' % counter[0]
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    # The marker with its status (the echoed command line has $?).
    wait_for_pattern(re.escape(marker).encode() + rb'-\d', seconds, start)
    collect(0.3)
    text = received[start:].decode('utf-8', 'replace')
    found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
    return text, found is not None and found.group(1) == '0'


checks = []


def check(name, passed):
    checks.append((name, passed))
    print('[driver-rebind] ' + ('pass: ' if passed else 'FAIL: ') + name, flush=True)


def nothing_left(text):
    """The ledger's check after each removal found nothing."""
    return ("nothing left after its driver's removal" in text and
            "left after its driver's removal:" not in text)


def action(command, device, what, extra=''):
    text, ok = run('devices %s %s --yes %s' % (command, device, extra), 120)
    collect(2)
    check('%s: devices %s done' % (what, command), ok and ': done' in text)
    return text


def started(device):
    text, ok = run('devices show ' + device)
    return ok and re.search(r'Status:\s+\[ok\]', text) is not None


def removal_check(what, start):
    collect(1)
    log = received[start:].decode('utf-8', 'replace')
    check(what + ': the ledger finds nothing left after the removal', nothing_left(log))


shell = serial_in is not None and wait_for('fpos:/$ ', 180)
check('the shell runs', shell)
if shell:
    # The services start after the prompt; what is typed meanwhile may
    # be lost.
    collect(8)

monitor = None
for attempt in range(50):
    try:
        monitor = socket.socket(socket.AF_UNIX)
        monitor.connect(monitor_path)
        break
    except OSError:
        monitor = None
        time.sleep(0.1)


def to_monitor(command):
    if monitor is not None:
        monitor.sendall((command + '\n').encode())
        time.sleep(0.06)


KEY_NAMES = {' ': 'spc', '-': 'minus', '.': 'dot', '/': 'slash', '>': 'shift-dot'}


def type_on_keyboard(text):
    for character in text:
        to_monitor('sendkey ' + KEY_NAMES.get(character, character))
    to_monitor('sendkey ret')


def keyboard_types(word):
    """The PS/2 keyboard types a command the shell runs."""
    start = len(received)
    type_on_keyboard('echo ' + word)
    return wait_for('\n' + word, 15, start)

if shell and 'net' in parts:
    for driver, device, gateway in cards:
        configured = wait_for('configured, address ' + gateway.rsplit('.', 1)[0] + '.', 30)
        if not configured:
            # The system configures the first card; the others get an
            # address of their own network (the interface is found by its
            # hardware address in the log).
            found = re.search(rb'\[network\] (eth\d+): ' + {
                'virtio-net': rb'virtio', 'e1000': rb'Intel 82540EM', 'e1000e': rb'Intel 82574L',
                'rtl8139': rb'Realtek RTL8139'}[driver].replace(rb' ', rb' '), received)
            if found:
                run('ifconfig %s %s/24 up' % (found.group(1).decode(), gateway.rsplit('.', 1)[0] + '.15'))
                configured = True
        check(driver + ': its interface is configured', configured)
        _, ok = run('ping -c 2 -W 5 ' + gateway, 40)
        check(driver + ': pings its gateway', ok)
        # Restart while pinging.
        type_line('ping -c 25 -i 0.2 -W 5 %s > /tmp/ping-%s.log &' % (gateway, driver))
        collect(1)
        start = len(received)
        action('restart', device, driver)
        removal_check(driver + ' restart', start)
        check(driver + ': started again', started(device))
        collect(6)
        _, ok = run('ping -c 2 -W 5 ' + gateway, 40)
        check(driver + ': pings again after the restart', ok)
        start = len(received)
        action('rebind', device, driver)
        removal_check(driver + ' rebind', start)
        _, ok = run('ping -c 2 -W 5 ' + gateway, 40)
        check(driver + ': pings after the rebind', ok)
        start = len(received)
        action('unbind', device, driver)
        removal_check(driver + ' unbind', start)
        text, ok = run('devices show ' + device)
        check(driver + ': unbound', 'unbound' in text.lower() or 'DEVICE-UNBOUND' in text)
        _, ok = run('ping -c 1 -W 2 ' + gateway, 30)
        check(driver + ': no replies while unbound', not ok)
        action('bind', device, driver)
        check(driver + ': started after the bind', started(device))
        collect(4)
        _, ok = run('ping -c 2 -W 5 ' + gateway, 40)
        check(driver + ': pings after the bind', ok)



def find_disk(label):
    """The /dev disk whose first block starts with REBIND-label."""
    for number in range(12):
        text, ok = run('head -c 16 /dev/disk%d' % number, 20)
        if ok and ('REBIND-' + label) in text:
            return 'disk%d' % number
    return None


def reads(disk):
    text, ok = run('head -c 16 /dev/' + disk, 30)
    return ok and 'REBIND-' in text


disks = [('virtio-blk', '1af4:1001', 'blk'), ('nvme', '1b36:0010', 'nvme'), ('ahci', 'pci/0000:00:10.0', 'sata')]
if shell and 'disk' in parts:
    for driver, device, label in disks:
        disk = find_disk(label)
        check(driver + ': its disk is there', disk is not None)
        if disk is None:
            continue
        # Reads go on while the driver restarts.
        type_line('dd if=/dev/%s of=/dev/null bs=4096 count=8192 > /tmp/dd-%s.log 2>&1 &' % (disk, driver))
        collect(0.5)
        start = len(received)
        action('restart', device, driver)
        removal_check(driver + ' restart', start)
        check(driver + ': started again', started(device))
        check(driver + ': its disk reads after the restart', reads(disk))
        start = len(received)
        action('rebind', device, driver)
        removal_check(driver + ' rebind', start)
        check(driver + ': its disk reads after the rebind', reads(disk))
        start = len(received)
        action('unbind', device, driver)
        removal_check(driver + ' unbind', start)
        check(driver + ': its disk fails while unbound', not reads(disk))
        action('bind', device, driver)
        check(driver + ': started after the bind', started(device))
        check(driver + ': its disk reads after the bind', reads(disk))

if shell and 'audio' in parts:
    # Playing while the driver restarts: the output's streams move to
    # the default and its place comes back; capture waits for the input.
    for driver, device in (('hd-audio', '8086:2668'), ('ac97', '8086:2415')):
        check(driver + ': started', started(device))
        type_line('head -c 400000 /dev/zero > /dev/audio &')
        collect(0.5)
        start = len(received)
        action('restart', device, driver)
        removal_check(driver + ' restart', start)
        check(driver + ': started again', started(device))
        start = len(received)
        action('unbind', device, driver)
        removal_check(driver + ' unbind', start)
        action('bind', device, driver)
        check(driver + ': started after the bind', started(device))
        text, ok = run('ls /dev/audio0 /dev/audioin', 20)
        check(driver + ': its device files are there', ok)

def usb_nodes():
    """The USB nodes with a driver: {name: driver}, from devices tree."""
    text, ok = run('devices tree', 60)
    return dict((name, driver) for name, driver in re.findall(r'\[(usb/[^\]]+)\] #\d+\s+driver (\S+)', text))


def usb_node_of(nodes, driver):
    for name, bound in sorted(nodes.items()):
        if bound == driver:
            return name
    return None


def set_up_again(start):
    """A USB device was set up (enumerated) since start."""
    return re.search(rb'\[usb\] Port [\d.-]+: device [0-9a-f]{4}:[0-9a-f]{4}, ', received[start:]) is not None


def all_started(nodes):
    return all(started(name) for name in nodes)


if shell and 'usb' in parts:
    xhci = '1b36:000d'
    collect(3)
    nodes = usb_nodes()
    keyboard_node = usb_node_of(nodes, 'hid')
    storage_node = usb_node_of(nodes, 'usb-storage')
    audio_node = usb_node_of(nodes, 'audio')
    hub_node = usb_node_of(nodes, 'hub')
    check('usb: the keyboard, disk, audio and hub interfaces are bound (%s)' % ', '.join(sorted(nodes)),
          None not in (keyboard_node, storage_node, audio_node, hub_node))
    stick = find_disk('stick')
    check('usb: the stick is a disk', stick is not None)
    check('usb keyboard: types before', keyboard_types('usbkbd-before'))
    # Single interfaces: their drivers stop, the device stays set up.
    for what, node in (('usb-storage', storage_node), ('usb keyboard', keyboard_node), ('usb audio', audio_node)):
        if node is None:
            continue
        if what == 'usb-storage' and stick is not None:
            type_line('dd if=/dev/%s of=/dev/null bs=4096 count=8192 > /tmp/dd-usb.log 2>&1 &' % stick)
            collect(0.5)
        if what == 'usb audio':
            type_line('head -c 400000 /dev/zero > /dev/audio &')
            collect(0.5)
        for command in ('restart', 'rebind'):
            start = len(received)
            action(command, node, what)
            removal_check('%s %s' % (what, command), start)
            check('%s: started again after the %s' % (what, command), started(node))
            check('%s: its device not set up again by the %s' % (what, command), not set_up_again(start))
            if what == 'usb-storage' and stick is not None:
                check('usb-storage: %s reads after the %s' % (stick, command), reads(stick))
            if what == 'usb keyboard':
                check('usb keyboard: types after the ' + command, keyboard_types('usbkbd-' + command))
    if hub_node is not None:
        hub_place = hub_node.rsplit(':', 1)[0]
        behind = [name for name in nodes if name.startswith(hub_place + '.')]
        mouse_node = hub_place + '.1:1.0'
        hub_stick = find_disk('hubstick')
        check('usb hub: the stick behind it is a disk', hub_stick is not None)
        # The mouse's interface: its endpoints are not dropped (usbdropfault),
        # their memory kept with the device, not charged to its driver.
        if mouse_node in nodes:
            start = len(received)
            action('restart', mouse_node, 'usb mouse (its drop failing)')
            check('usb mouse: the drop failed as injected',
                  wait_for("would not drop an interface's endpoints", 10, start))
            removal_check('usb mouse restart with its drop failing', start)
        if hub_stick is not None:
            type_line('dd if=/dev/%s of=/dev/null bs=4096 count=8192 > /tmp/dd-hub.log 2>&1 &' % hub_stick)
            collect(0.5)
        start = len(received)
        action('restart', hub_node, 'usb hub')
        removal_check('usb hub restart', start)
        check('usb hub: started again', started(hub_node))
        # No wait here: the restart settled once the hub's ports were looked at.
        check('usb hub: the devices behind it are back (%s)' % ', '.join(behind),
              set(behind) <= set(usb_nodes()) and all_started(behind))
        if hub_stick is not None:
            # A parked disk failed at the settle would read nothing (a new
            # one would have another name).
            check('usb hub: the stick behind it kept its disk (%s) and reads' % hub_stick, reads(hub_stick))
    # The controller, with the keyboard, disk and audio in use.
    for command in ('restart', 'rebind'):
        if stick is not None:
            type_line('dd if=/dev/%s of=/dev/null bs=4096 count=8192 > /tmp/dd-usb.log 2>&1 &' % stick)
        type_line('head -c 400000 /dev/zero > /dev/audio &')
        collect(0.5)
        start = len(received)
        action(command, xhci, 'xhci')
        removal_check('xhci ' + command, start)
        check('xhci: started again after the ' + command, started(xhci))
        collect(3)
        again = usb_nodes()
        check('xhci: every USB node back after the %s' % command, set(nodes) <= set(again) and all_started(nodes))
        if stick is not None:
            check('xhci: the stick keeps its name and reads after the ' + command, reads(stick))
        check('xhci: the usb keyboard types after the ' + command, keyboard_types('xhci-' + command))
    start = len(received)
    action('unbind', xhci, 'xhci')
    removal_check('xhci unbind', start)
    text, ok = run('devices show ' + xhci)
    check('xhci: unbound', 'unbound' in text.lower())
    if stick is not None:
        check('xhci: the stick fails while unbound', not reads(stick))
    action('bind', xhci, 'xhci')
    check('xhci: started after the bind', started(xhci))
    collect(3)
    if stick is not None:
        check('xhci: the stick reads after the bind', reads(stick))
    check('xhci: the usb keyboard types after the bind', keyboard_types('xhci-bind'))
    if stick is not None:
        type_line('dd if=/dev/%s of=/dev/null bs=4096 count=40000 > /tmp/cycle-usb.log 2>&1 &' % stick)
        collect(0.5)
    start = len(received)
    text, ok = run('devices cycle %s 5 --yes' % xhci, 400)
    check('xhci: five cycles under load', ok and 'done, 5 cycles, 0 leaks' in text)
    removal_check('xhci cycles', start)
    collect(3)
    if stick is not None:
        check('xhci: the stick reads after the cycles', reads(stick))
    check('xhci: the usb keyboard types after the cycles', keyboard_types('xhci-cycles'))
    check('xhci: every USB node back after the cycles', set(nodes) <= set(usb_nodes()))

if shell and 'refuse' in parts:
    # The system volume's disk is on the AHCI controller.
    text, ok = run('devices restart pci/0000:00:1f.2 --yes', 60)
    check('the system volume\'s controller is refused without --force',
          not ok and 'only with --force' in text)
    text, ok = run('devices restart pci/0000:00:1f.2 --dry-run', 60)
    check('and --dry-run shows the system volume among its users', ok and 'system volume' in text)

if shell and 'cycle' in parts:
    for driver, device, gateway in cards[:1]:
        type_line('ping -c 100 -i 0.2 -W 5 %s > /tmp/cycle-ping.log &' % gateway)
        collect(1)
        start = len(received)
        text, ok = run('devices cycle %s 5 --yes' % device, 300)
        check(driver + ': five cycles under load', ok and 'done, 5 cycles, 0 leaks' in text)
        removal_check(driver + ' cycles', start)
        _, ok = run('ping -c 2 -W 5 ' + gateway, 40)
        check(driver + ': pings after the cycles', ok)
    for driver, device, label in disks[:1]:
        disk = find_disk(label)
        if disk is None:
            continue
        type_line('dd if=/dev/%s of=/dev/null bs=4096 count=40000 > /tmp/cycle-dd.log 2>&1 &' % disk)
        collect(0.5)
        text, ok = run('devices cycle %s 5 --yes' % device, 300)
        check(driver + ': five cycles under load', ok and 'done, 5 cycles, 0 leaks' in text)
        check(driver + ': its disk reads after the cycles', reads(disk))

if shell and 'input' in parts:
    if 'usb' in parts:
        # sendkey goes to the USB keyboard while there is one.
        to_monitor('device_del usbkbd')
        collect(2)
    check('ps/2 keyboard: types before', keyboard_types('kbd-before'))
    for command in ('restart', 'rebind'):
        start = len(received)
        action(command, 'PNP0303:00', 'ps/2 keyboard')
        removal_check('ps/2 keyboard ' + command, start)
        check('ps/2 keyboard: started again after the ' + command, started('PNP0303:00'))
        check('ps/2 keyboard: types after the ' + command, keyboard_types('kbd-after-' + command))
    start = len(received)
    action('restart', 'PNP0F13:00', 'ps/2 mouse')
    removal_check('ps/2 mouse restart', start)
    check('ps/2 mouse: started again', started('PNP0F13:00'))
    to_monitor('mouse_move 10 10')
    to_monitor('mouse_button 1')
    to_monitor('mouse_button 0')
    check('ps/2 keyboard: types after the mouse port\'s restart', keyboard_types('kbd-after-mouse'))
    text, ok = run('devices restart PNP0303:00 --dry-run', 30)
    check('ps/2 keyboard: the impact names /dev/keyboard', ok and 'keyboard' in text and 'input' in text)


def resolved(name):
    """The name devices takes for a kernel node: its own, else the
    device manager's (acpi/NAME), else its node number."""
    for candidate in (name, 'acpi/' + name):
        _, ok = run('devices show ' + candidate)
        if ok:
            return candidate
    text, ok = run('devices tree', 60)
    found = re.search(r'#(\d+)[^\n]*' + re.escape(name), text) or re.search(re.escape(name) + r'[^\n]*#(\d+)', text)
    return found.group(1) if found else name


if shell and 'acpi' in parts:
    for what, device, follows in (
            ('battery', 'PNP0C0A:01', 'batteries now'),
            ('ac adapter', 'ACPI0003:00', None),
            ('thermal zone', 'LNXTHERM:00', 'the thermal policy has it again'),
            ('lid', 'PNP0C0D:00', 'no lid switch'),
            ('power button', 'PNP0C0C:00', None),
            ('fixed power button', 'LNXPWRBN:00', None),
            # Not a Framework machine: bound with no controller and no
            # cells, it stops and starts all the same.
            ('cros-ec-lpc', 'FRMWC004:00', None)):
        device = resolved(device)
        check(what + ': started', started(device))
        start = len(received)
        action('restart', device, what)
        removal_check(what + ' restart', start)
        check(what + ': started again', started(device))
        if follows is not None:
            check(what + ': followed after the restart', wait_for(follows, 10, start))
        start = len(received)
        action('unbind', device, what)
        removal_check(what + ' unbind', start)
        text, ok = run('devices show ' + device)
        check(what + ': unbound', 'unbound' in text.lower())
        action('bind', device, what)
        check(what + ': started after the bind', started(device))
    start = len(received)
    action('unbind', 'LNXTHERM:00', 'thermal zone')
    check('thermal zone: left out of the policy while unbound', wait_for('left out of the thermal policy', 10, start))
    action('bind', 'LNXTHERM:00', 'thermal zone')
    processor = re.search(rb'\[devices\] ((?:ACPI0007|LNXCPU):00) [^\n]*: started, processor', received)
    if processor is not None:
        name = processor.group(1).decode()
        start = len(received)
        action('restart', name, 'processor')
        removal_check('processor restart', start)
        check('processor: started again', started(name))
    for what, device, reason in (('rtc-cmos', 'PNP0B00:00', 'clock'), ('hpet', 'PNP0103:00', 'HPET'),
                                 ('the console\'s COM port', 'PNP0501:00', 'console')):
        text, ok = run('devices restart %s --yes' % device, 60)
        check(what + ': refused with its reason', not ok and reason in text)

if shell and 'serial' in parts:
    com2 = os.path.join(work, 'com2.log')
    _, ok = run('echo serial-before > /dev/serial1', 30)
    check('serial: COM2 written before', ok)
    start = len(received)
    action('restart', 'PNP0501:01', 'serial')
    removal_check('serial restart', start)
    check('serial: started again', started('PNP0501:01'))
    check('serial: the port let go and taken back', wait_for('its driver started again', 10, start))
    _, ok = run('echo serial-after > /dev/serial1', 30)
    collect(1)
    written = open(com2, 'rb').read() if os.path.exists(com2) else b''
    check('serial: COM2 writes after the restart', ok and b'serial-before' in written and b'serial-after' in written)

if shell and 'sdhci' in parts:
    disk = find_disk('sd')
    check('sdhci: its card is a disk', disk is not None)
    if disk is not None:
        device = 'pci/0000:00:1c.0'
        type_line('dd if=/dev/%s of=/dev/null bs=4096 count=4096 > /tmp/dd-sd.log 2>&1 &' % disk)
        collect(0.5)
        for command in ('restart', 'rebind'):
            start = len(received)
            action(command, device, 'sdhci')
            removal_check('sdhci ' + command, start)
            check('sdhci: started again after the ' + command, started(device))
            check('sdhci: its card reads after the ' + command, reads(disk))
            check('sdhci: the disk statistics filter moved to the new device after the ' + command,
                  wait_for(disk + ": its filter moved to the new driver's device", 5, start))
        start = len(received)
        action('unbind', device, 'sdhci')
        removal_check('sdhci unbind', start)
        check('sdhci: its card fails while unbound', not reads(disk))
        action('bind', device, 'sdhci')
        check('sdhci: started after the bind', started(device))
        check('sdhci: its card reads after the bind', reads(disk))
    emmc = find_disk('emmc')
    check('sdhci: the eMMC is a disk', emmc is not None)
    check('sdhci: the eMMC came up as an MMC card',
          re.search(r'\[sdhci\] disk[0-9]+: MMC card ', received.decode('utf-8', 'replace')) is not None)
    if emmc is not None:
        device = 'pci/0000:00:1d.0'
        start = len(received)
        action('restart', device, 'sdhci eMMC')
        removal_check('sdhci eMMC restart', start)
        check('sdhci: the eMMC controller started again', started(device))
        check('sdhci: the eMMC reads after the restart', reads(emmc))

screen_path = os.path.join(work, 'screen.ppm')


def take_screen(device=''):
    """A screen dump of the display (QEMU's device id; '' for the
    first): a function of x, y giving the pixel's hex RGB ('' outside),
    with its size."""
    try:
        os.remove(screen_path)
    except OSError:
        pass
    to_monitor('screendump ' + screen_path + ((' ' + device) if device else ''))
    time.sleep(1)
    try:
        data = open(screen_path, 'rb').read()
        header = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', data)
        width, height = int(header.group(1)), int(header.group(2))
        start = header.end()
    except (OSError, AttributeError):
        missing = lambda x, y: ''
        missing.size = (0, 0)
        missing.colours = 0
        return missing

    def pixel(x, y):
        if not (0 <= x < width and 0 <= y < height):
            return ''
        offset = start + (y * width + x) * 3
        return data[offset:offset + 3].hex()
    pixel.size = (width, height)
    # How many colours a sample of the picture has (1: blank).
    pixel.colours = len({data[offset:offset + 3] for offset in range(start, len(data) - 2, 3 * 97)})
    return pixel


helpers = types.SimpleNamespace(run=run, action=action, check=check, started=started, removal_check=removal_check,
                                resolved=resolved, wait_for=wait_for, collect=collect, received=received,
                                type_line=type_line, take_screen=take_screen)
if shell and 'wireless' in parts:
    groups.wireless_part(helpers)
if shell and 'platform' in parts:
    groups.platform_part(helpers)
if shell and 'pci' in parts:
    groups.pci_part(helpers)
# Last: the display server it starts keeps the screens.
if shell and 'display' in parts:
    groups.display_part(helpers)

if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = not checks or any(not passed for _, passed in checks)
if failed:
    print('[driver-rebind] serial log in ' + os.path.join(work, 'serial.log'))
    print('DRIVER REBIND TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('DRIVER REBIND TEST PASSED')
