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
Control test (migration phase 8, docs/architecture/driver-framework.md,
"As built (phase 8)"): the boot menu, safe mode and last known good on
q35, driven over the serial console.

- Safe mode (the kernel option safemode): the boot set and the modules
  marked safe only; virtio-net and the display's driver (bochs) are left
  out, DEVICE-DISABLED/SAFE-MODE with the reason, and nothing loads them
  later; the USB keyboard (usb-hid, boot set) and PS/2 (i8042) work, the
  firmware's framebuffer is the console; login and devices info say
  safe mode is on; /dev/modules says safe-mode on.
- The boot menu (\\FreePascalOS\\menu.txt with one choice): its built-in
  entries are listed; S starts safe mode; D opens the driver list from
  \\FreePascalOS\\boot\\drivers, Space marks its first driver, T types
  virtio-net, Enter starts with both joined to options.txt's own
  driver.disable= (rtl8139 kept).
- Last known good: the recovery test's module hangs in its start
  (driver.inject=recovery-test:hang-in=start); the machine is stopped
  there (as a power cut would). The next boot names the module in its
  log, and with driver.last-known-good=on leaves it out
  (DEVICE-DISABLED/LAST-KNOWN-GOOD, devices info says why) and starts.
  The boot after that names nothing: the last one settled.
- Boot records (the same disk): the driver service keeps each boot's
  devices and events (/var/lib/drivers/boots); the boot without the
  edu device lists the one before (devices boots), remembers the edu
  device as not connected with when it was last seen and its driver,
  shows the boot before's timeline filtered by kind and severity, and
  devices forget leaves the device out.
- Eject and rescan (a USB stick and an NVMe disk behind a hot plug
  root port, each with a FAT volume): devices eject unmounts the
  stick's volume, flushes and stops it (DEVICE-STOPPED/EJECTED, the
  volume gone); the NVMe disk's eject powers its slot off; a built-in
  device (the xHCI controller) is refused as not removable; devices
  rescan offers the devices without a driver again.
- Kept actions and undo (a disk of its own, two boots): devices
  disable of the network card and power idle off of the xHCI controller
  are journalled (devices actions) and given again by the driver service
  at the next boot; devices undo enables the card again and the undo is
  journalled as an action of its own, in the timeline; disabling the
  USB keyboard the console reads is provisional: undone by itself
  without Enter within 15 s, kept with it; drivers disable and enable
  virtio-net unbind and bind its card again.
- The drivers command line (an NVMe disk and the network card):
  drivers show (module, signature, Linux reference, devices, faults,
  checking, rules) from devices and /bin/drivers, drivers resources,
  drivers list --installed (and --json), drivers check on and off
  (/dev/modules' checking line), drivers inject (armed, logged, a rule
  it does not know refused, cleared through /bin/drivers), the trace
  ring on, shown with a read's requests, captured and off, swap,
  rollback and restart of virtio-net, load and unload, install of a
  package that is not there, devices drivers handing the drivers
  program's own subcommands over, devices power --json and devices show
  --tab (parity, driver, all, and as JSON).

    test-control.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import os
import re
import shutil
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

work = os.path.join(build_directory, 'control-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
checks = []
logs = []
SHELL = r'fpos:/\$ '


class Machine:
    def __init__(self, name, options, disk, devices=(), menu=None):
        self.name = name
        self.directory = os.path.join(work, name)
        os.makedirs(self.directory)
        esp = os.path.join(self.directory, 'esp')
        shutil.copytree(esp_directory, esp)
        with open(os.path.join(esp, 'FreePascalOS', 'options.txt'), 'w') as file:
            file.write(('mode=text autologin=root ' + options + ' ' +
                        os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        if menu is not None:
            with open(os.path.join(esp, 'FreePascalOS', 'menu.txt'), 'w') as file:
                file.write(menu)
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        os.mkfifo(os.path.join(self.directory, 'serial.out'))
        os.mkfifo(os.path.join(self.directory, 'serial.in'))
        accelerator = ['-accel', 'kvm'] if os.access('/dev/kvm', os.W_OK) else []
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + esp,
            '-device', 'qemu-xhci,id=xhci,p2=8,p3=8',
            '-device', 'usb-kbd,bus=xhci.0'] + disk + list(devices) + [
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 30
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.directory, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()
        self.counter = 0

    def collect(self, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 65536)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, pattern, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if re.search(pattern, self.log()[start:], re.M):
                return True
        return re.search(pattern, self.log()[start:], re.M) is not None

    def log(self):
        return self.received.decode('utf-8', 'replace')

    def send(self, data):
        for byte in data:
            try:
                self.serial_in.write(bytes([byte]))
            except (BrokenPipeError, AttributeError):
                return
            time.sleep(0.02)

    def run(self, command, seconds=60):
        self.counter += 1
        marker = 'DONE%d' % self.counter
        start = len(self.log())
        self.send(command.encode() + b'; echo ' + marker.encode() + b'-$?\r')
        self.wait_for(re.escape(marker) + r'-\d', seconds, start + len(command))
        self.collect(0.3)
        return self.log()[start:]

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        path = os.path.join(self.directory, 'serial.log')
        with open(path, 'wb') as output:
            output.write(self.received)
        logs.append(path)


def check(name, passed):
    checks.append((name, bool(passed)))


def has(text, pattern):
    return re.search(pattern, text, re.M) is not None


def system_disk_arguments(image, snapshot=True):
    drive = 'if=none,id=system,format=raw,file=' + image
    if snapshot:
        drive += ',snapshot=on'
    return ['-drive', drive, '-device', 'virtio-blk-pci,drive=system']


NETWORK = ['-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0']

# --- safe mode -------------------------------------------------------------

machine = Machine('safe-mode', 'safemode', system_disk_arguments(system_disk), NETWORK + ['-vga', 'std'])
shell = machine.wait_for(SHELL, 240)
log = machine.log()
check('safe mode: the kernel says so', has(log, r'\[modules\] safe mode: the boot set and the modules marked safe'))
check('safe mode: the shell started (the system volume from the boot set)', shell)
check('safe mode: virtio-net is not loaded', not has(log, r'\[modules\] linked virtio-net '))
check('safe mode: bochs (the display driver) is not loaded', not has(log, r'\[modules\] linked bochs '))
check('safe mode: PS/2 from the boot set', has(log, r'\[modules\] linked i8042 at .*from the boot set'))
check('safe mode: the USB keyboard has its driver (usb-hid, boot set)',
      has(log, r'\[modules\] linked usb-hid at .*from the boot set'))
check('safe mode: login says safe mode is on', has(log, r'Safe mode: only the boot set\'s drivers and input run'))
if shell:
    output = machine.run('devices show 1af4:1000')
    check('safe mode: virtio-net\'s device is DEVICE-DISABLED/SAFE-MODE', has(output, r'DEVICE-DISABLED/SAFE-MODE'))
    check('safe mode: with the reason', has(output, r'not loaded in safe mode'))
    output = machine.run('devices info')
    check('safe mode: devices info says so', has(output, r'Safe mode: only the boot set'))
    output = machine.run('cat /dev/modules')
    check('safe mode: /dev/modules says safe-mode on', has(output, r'^safe-mode on'))
    machine.run('sleep 3')
    check('safe mode: nothing loads virtio-net later', not has(machine.log(), r'\[modules\] linked virtio-net '))
machine.stop()

# --- the boot menu ------------------------------------------------------------

MENU = 'timeout = 60\nThe usual start | \n'
# S: safe mode.
machine = Machine('menu-safe', '', system_disk_arguments(system_disk), NETWORK, MENU)
listed = machine.wait_for(r'Disable a driver for this boot', 120)
check('boot menu: the built-in entries are listed with menu.txt\'s',
      listed and has(machine.log(), r'Safe mode: the boot set and input only') and
      has(machine.log(), r'The usual start'))
machine.send(b'S')
check('boot menu: S starts safe mode', machine.wait_for(r'Boot choice: Safe mode', 30))
check('boot menu: the kernel got safemode', machine.wait_for(r'\[modules\] safe mode: ', 180))
machine.stop()

# D: the driver list; Space marks the first, T types one, Enter starts.
machine = Machine('menu-disable', 'driver.disable=rtl8139', system_disk_arguments(system_disk), NETWORK, MENU)
listed = machine.wait_for(r'Disable a driver for this boot', 120)
machine.send(b'D')
shown = machine.wait_for(r'Disable a driver for this boot\s*\r?\n.*Space marks', 30)
with open(os.path.join(esp_directory, 'FreePascalOS', 'boot', 'drivers')) as stream:
    first = [line.split()[0] for line in stream if line.strip() and not line.startswith('#')][0]
check('boot menu: D shows the driver list from \\FreePascalOS\\boot\\drivers (first: %s)' % first,
      shown and has(machine.log(), r'\[ \] %s ' % re.escape(first)))
machine.send(b' ')
check('boot menu: Space marks it', machine.wait_for(r'\[x\] %s ' % re.escape(first), 20))
machine.send(b'T')
machine.wait_for(r'Driver names, separated by commas: ', 20)
machine.send(b'virtio-net\r')
machine.wait_for(r'Typed: virtio-net', 20)
machine.send(b'\r')
check('boot menu: Enter starts with them',
      machine.wait_for(r'Boot choice: disable for this boot: %s,virtio-net' % re.escape(first), 30))
check('boot menu: joined to options.txt\'s driver.disable=',
      machine.wait_for(r'Options: .*driver\.disable=rtl8139,%s,virtio-net' % re.escape(first), 120))
shell = machine.wait_for(SHELL, 240)
check('boot menu: virtio-net is left out', shell and not has(machine.log(), r'\[modules\] linked virtio-net '))
if shell:
    output = machine.run('devices show 1af4:1000')
    check('boot menu: virtio-net\'s device is disabled by driver.disable=',
          has(output, r'DEVICE-DISABLED/DRIVER-DISABLED'))
machine.stop()

# --- last known good ------------------------------------------------------------

disk = os.path.join(work, 'system-lkg.img')
shutil.copy(system_disk, disk)
HANG = 'driver.test=recovery driver.inject=recovery-test:hang-in=start'
machine = Machine('lkg-hang', HANG, system_disk_arguments(disk, snapshot=False), ['-device', 'edu'])
hung = machine.wait_for(r'\[inject\] recovery-test: hang-in', 240)
check('last known good: the test module hangs in its start', hung)
# The record is on the disk before the module loads: wait a moment, then
# stop the machine as a power cut would.
machine.collect(2)
machine.stop()

machine = Machine('lkg-next', HANG + ' driver.last-known-good=on', system_disk_arguments(disk, snapshot=False),
                  ['-device', 'edu'])
shell = machine.wait_for(SHELL, 240)
log = machine.log()
check('last known good: the next boot names the module',
      has(log, r'\[modules\] last known good: the last boot stopped while recovery-test was starting'))
check('last known good: and leaves it out (driver.last-known-good=on)',
      has(log, r'recovery-test was starting: left out for this boot'))
check('last known good: the machine starts', shell)
check('last known good: the module did not hang again', not has(log, r'\[inject\] recovery-test: hang-in'))
if shell:
    output = machine.run('devices show 1234:11e8')
    check('last known good: its device is DEVICE-DISABLED/LAST-KNOWN-GOOD',
          has(output, r'DEVICE-DISABLED/LAST-KNOWN-GOOD'))
    output = machine.run('devices info')
    check('last known good: devices info says why',
          has(output, r'The last start stopped while recovery-test was starting: it is left out for this boot'))
    output = machine.run('cat /dev/modules')
    check('last known good: /dev/modules names it', has(output, r'^last-known-good recovery-test disabled'))
    machine.run('sync')
machine.stop()

machine = Machine('lkg-after', 'driver.last-known-good=on', system_disk_arguments(disk, snapshot=False))
shell = machine.wait_for(SHELL, 240)
check('last known good: the boot after names nothing (the last one settled)',
      shell and not has(machine.log(), r'\[modules\] last known good: '))
# --- the boots the driver service kept (the same disk) ----------------------
if shell:
    machine.collect(8)
    output = machine.run('log -s driverservice -g "boot record"')
    check('boot records: the driver service keeps this boot\'s', has(output, r'boot record \d+: \d+ devices'))
    output = machine.run('devices boots')
    boots = re.findall(r'^boot (\d+)  started', output, re.M)
    check('boot records: devices boots lists the earlier boot (%s)' % ', '.join(boots), len(boots) >= 1)
    output = machine.run('devices list --all')
    check('boot records: the edu device of the boot before is remembered, not connected',
          has(output, r'\[gone\].*(1234:11E8|PCI device|pci/0000:00:05\.0)'))
    output = machine.run('devices show pci/0000:00:05.0')
    check('boot records: it says when it was last seen and its driver then',
          has(output, r'last seen in boot \d+') and has(output, r'Last seen boot'))
    output = machine.run('devices timeline --boot previous --kind binding')
    check('boot records: the boot before\'s timeline, binding events only',
          has(output, r'^--- boot \d+, started ') and has(output, r'bound') and not has(output, r' added'))
    output = machine.run('devices timeline --boot all --severity warning --json')
    check('boot records: --severity warning --json keeps warnings and errors only',
          '"severity"' in output and not re.search(r'"severity": "(info|notice)"', output))
    output = machine.run('devices forget pci/0000:00:05.0; devices list --all')
    check('boot records: devices forget leaves it out', has(output, r'forgot pci/0000:00:05\.0') and
          not has(output, r'\[gone\].*pci/0000:00:05\.0'))
machine.stop()

# --- eject and rescan ----------------------------------------------------------

def fat_image(name, label):
    path = os.path.join(work, name)
    with open(path, 'wb') as stream:
        stream.truncate(64 * 1024 * 1024)
    subprocess.run(['mkfs.fat', '-F', '16', '-n', label, path], check=True, stdout=subprocess.DEVNULL)
    return path


stick = fat_image('stick.img', 'EJECTUSB')
card = fat_image('card.img', 'EJECTNVM')
EJECT = ['-drive', 'if=none,id=stick,format=raw,file=' + stick,
         '-device', 'usb-storage,bus=xhci.0,drive=stick',
         '-device', 'pcie-root-port,id=hotport,chassis=1,slot=1',
         '-drive', 'if=none,id=card,format=raw,file=' + card,
         '-device', 'nvme,serial=eject1,drive=card,bus=hotport']
machine = Machine('eject', '', system_disk_arguments(system_disk), EJECT)
shell = machine.wait_for(SHELL, 240)
check('eject: the machine starts', shell)
if shell:
    machine.collect(5)
    output = machine.run('volumes')
    check('eject: the stick\'s and the card\'s volumes are mounted',
          has(output, r'EJECTUSB') and has(output, r'EJECTNVM'))
    tree = machine.run('devices tree')
    found = re.search(r'\[(usb/[^\]]+)\] #\d+\s+driver usb-storage', tree)
    check('eject: the stick\'s node (%s)' % (found.group(1) if found else 'none'), found)
    if found:
        stick_node = found.group(1)
        output = machine.run('devices eject %s --dry-run' % stick_node)
        check('eject: the dry run names the mounted volume', has(output, r'/volumes/\S+ on '))
        output = machine.run('echo written > /volumes/$(volumes | grep EJECTUSB | cut -d" " -f1)/note.txt; '
                             'devices eject %s --yes' % stick_node, 120)
        check('eject: its volume is unmounted first', has(output, r'^unmounted /volumes/'))
        check('eject: done, it can be unplugged', has(output, r'eject: done: it can be unplugged now'))
        output = machine.run('devices show %s' % stick_node)
        check('eject: the stick says DEVICE-STOPPED/EJECTED', has(output, r'DEVICE-STOPPED/EJECTED'))
        output = machine.run('volumes')
        check('eject: its volume is gone', not has(output, r'EJECTUSB'))
    output = machine.run('devices eject 1b36:000d --yes')
    check('eject: a built-in device is refused as not removable', has(output, r'it is not removable'))
    output = machine.run('devices tree')
    found = re.search(r'\[(pci/[^\]]+)\] #\d+\s+driver nvme', output)
    check('eject: the card\'s node (%s)' % (found.group(1) if found else 'none'), found)
    if found:
        output = machine.run('devices eject %s --yes' % found.group(1), 120)
        check('eject: the card is ejected', has(output, r'eject: done: it can be unplugged now'))
        check('eject: its slot is powered off',
              machine.wait_for(r'hot plug: ejected, the slot is powered off', 30))
    output = machine.run('devices rescan')
    check('rescan: done', has(output, r'^rescanned: \d+ functions arrived'))
machine.stop()

# --- kept actions and undo -------------------------------------------------------

def run_confirming(machine, command, seconds=90):
    """command, Enter sent once it asks to keep the change."""
    machine.counter += 1
    marker = 'DONE%d' % machine.counter
    start = len(machine.log())
    machine.send(command.encode() + b'; echo ' + marker.encode() + b'-$?\r')
    if machine.wait_for(r'press Enter within \d+ s', 60, start):
        machine.collect(1)
        machine.send(b'\r')
    machine.wait_for(re.escape(marker) + r'-\d', seconds, start + len(command))
    machine.collect(0.3)
    return machine.log()[start:]


disk = os.path.join(work, 'system-kept.img')
shutil.copy(system_disk, disk)
machine = Machine('kept-first', '', system_disk_arguments(disk, snapshot=False), NETWORK)
shell = machine.wait_for(SHELL, 240)
check('kept actions: the machine starts', shell)
if shell:
    machine.collect(5)
    output = machine.run('devices disable 1af4:1000 --yes')
    check('kept actions: devices disable of the network card is done and journalled',
          has(output, r'disable: done, .*\(#\d+; undo: devices undo \d+\)'))
    output = machine.run('devices show 1af4:1000')
    check('kept actions: the card has no driver', has(output, r'Code:\s+DEVICE-UNBOUND/BY-ADMINISTRATOR'))
    output = machine.run('devices power 1b36:000d idle off')
    check('kept actions: power idle off is kept', has(output, r'power idle: done'))
    output = machine.run('devices actions')
    check('kept actions: devices actions lists both with their undo',
          has(output, r'^#\d+ .* root disable pci/\S+ \(undo: enable') and
          has(output, r'^#\d+ .* root idle-power pci/\S+ off \(undo: idle-power'))
    machine.run('sync')
machine.stop()

machine = Machine('kept-second', '', system_disk_arguments(disk, snapshot=False), NETWORK)
shell = machine.wait_for(SHELL, 240)
check('kept actions: the next boot starts', shell)
if shell:
    machine.collect(10)
    output = machine.run('log -s driverservice -g settings')
    check('kept actions: the driver service gives them again at start',
          has(output, r'settings: disable pci/\S+:') and has(output, r'settings: \d+ applied from'))
    output = machine.run('devices show 1af4:1000')
    check('kept actions: the card is still without a driver after the boot', has(output, r'Code:\s+DEVICE-UNBOUND/BY-ADMINISTRATOR'))
    output = machine.run('devices power 1b36:000d')
    check('kept actions: the controller is still kept up', has(output, r'Idle power-down: forbidden'))
    output = machine.run('devices undo 1')
    check('kept actions: devices undo 1 enables it again', has(output, r'undo: done, .*\(#\d+'))
    output = machine.run('devices show 1af4:1000')
    check('kept actions: the card has its driver again', has(output, r'virtio-net') and
          not has(output, r'Code:\s+DEVICE-UNBOUND/BY-ADMINISTRATOR'))
    output = machine.run('devices actions')
    check('kept actions: the undo is an action of its own, the first says it was undone',
          has(output, r'^#\d+ .* enable pci/\S+ \(undoes #1\)') and has(output, r'^#1 .*\(undone by #\d+\)'))
    output = machine.run('devices timeline --kind configuration')
    check('kept actions: this boot\'s undo in the timeline with its own undo', has(output, r'action.*enable by root') and
          has(output, r'Undo: disable'))
    tree = machine.run('devices tree')
    keyboard = re.search(r'\[(usb/[^\]]+)\] #\d+\s+driver (?:hid|usb-hid|usbhid)', tree)
    check('kept actions: the USB keyboard\'s node (%s)' % (keyboard.group(1) if keyboard else 'none'), keyboard)
    if keyboard:
        output = machine.run('devices disable %s --yes' % keyboard.group(1), 90)
        check('provisional: disabling the keyboard the console reads waits for Enter',
              has(output, r'disable: provisional: it stops .*input device in use'))
        check('provisional: without Enter within 15 s it is undone by itself',
              has(output, r'not confirmed within 15 s: undone'))
        output = machine.run('devices show %s' % keyboard.group(1))
        check('provisional: the keyboard has its driver again', not has(output, r'Code:\s+DEVICE-UNBOUND/BY-ADMINISTRATOR'))
        output = run_confirming(machine, 'devices disable %s --yes' % keyboard.group(1))
        check('provisional: with Enter it is kept', has(output, r'disable: kept') and has(output, r'disable: done'))
        output = machine.run('devices undo')
        check('provisional: and undone by devices undo', has(output, r'undo: done'))
        output = machine.run('devices actions')
        check('provisional: the automatic undo is journalled as one', has(output, r'\(automatic\)'))
    output = machine.run('devices drivers disable virtio-net --yes')
    check('drivers disable: virtio-net off, its card unbound', has(output, r'disabled, 1 devices unbound'))
    output = machine.run('devices drivers enable virtio-net')
    check('drivers enable: on again, its card bound again', has(output, r'enabled, 1 devices bound again'))
    output = machine.run('devices show 1af4:1000')
    check('drivers enable: the card has virtio-net again', not has(output, r'DEVICE-NO-DRIVER'))
machine.stop()

# --- the drivers command line ------------------------------------------------------

TOOLS = NETWORK + ['-drive', 'if=none,id=card,format=raw,file=' + fat_image('tools.img', 'TOOLSNVM'),
                   '-device', 'nvme,serial=tools1,drive=card']
machine = Machine('driver-tools', '', system_disk_arguments(system_disk), TOOLS)
shell = machine.wait_for(SHELL, 240)
check('drivers: the machine starts', shell)
if shell:
    machine.collect(5)
    tree = machine.run('devices tree')
    found = re.search(r'\[(pci/[^\]]+)\] #\d+\s+driver nvme', tree)
    check('drivers: the NVMe disk\'s node (%s)' % (found.group(1) if found else 'none'), found)
    nvme_node = found.group(1) if found else 'none'
    output = machine.run('devices drivers show nvme')
    check('drivers show: the module, its signature and its Linux reference',
          has(output, r'^\s+Module:\s+nvme, copy \d+') and has(output, r'^\s+Signature:\s+signed') and
          has(output, r'^\s+Follows:\s+Linux 7\.3\.7 drivers/nvme/host'))
    check('drivers show: its devices, faults, checking and rules', has(output, r'^Devices') and
          has(output, r'^Faults and restarts') and has(output, r'Checking mode: off') and has(output, r'^Rules'))
    output = machine.run('drivers show nvme')
    check('drivers show: the same through /bin/drivers', has(output, r'^\s+Signature:\s+signed'))
    output = machine.run('devices drivers resources nvme')
    check('drivers resources: the ledger of its device', has(output, r'^' + re.escape(nvme_node)) and
          has(output, r'^\s+\S+\s+\d+'))
    output = machine.run('devices drivers list --installed')
    check('drivers list --installed: loaded and available modules',
          has(output, r'^virtio-net\s+module\s+loaded') and has(output, r'^e1000\s+module\s+available'))
    output = machine.run('devices drivers list --installed --json')
    check('drivers list --installed --json', has(output, r'"name": "virtio-net"') and has(output, r'"kind": "module"'))
    output = machine.run('devices drivers check nvme on')
    check('drivers check: on', has(output, r'drivers check nvme on: done'))
    output = machine.run('cat /dev/modules')
    check('drivers check: /dev/modules lists it', has(output, r'^checking .*nvme'))
    output = machine.run('devices drivers show nvme')
    check('drivers check: drivers show says so', has(output, r'Checking mode: on'))
    output = machine.run('devices drivers check nvme off')
    check('drivers check: off', has(output, r'drivers check nvme off: done'))
    output = machine.run('devices drivers inject nvme fault-after=1000000')
    check('drivers inject: armed', has(output, r'drivers inject nvme: done'))
    output = machine.run('cat /dev/modules')
    check('drivers inject: /dev/modules lists the rules', has(output, r'^inject nvme: fault-after=1000000'))
    check('drivers inject: the kernel log says so', machine.wait_for(r'\[inject\] armed for nvme at run time', 10))
    output = machine.run('devices drivers inject nvme bogus=1')
    check('drivers inject: a rule it does not know is refused', has(output, r'not done'))
    output = machine.run('drivers inject nvme clear')
    output = machine.run('cat /dev/modules')
    check('drivers inject: cleared through /bin/drivers', not has(output, r'^inject nvme:'))
    output = machine.run('devices drivers trace %s on' % nvme_node)
    check('drivers trace: on', has(output, r'trace .* on: its trace ring is on'))
    machine.run('cat /volumes/$(volumes | grep TOOLSNVM | cut -d" " -f1)/* > /dev/null 2>&1; '
                'dd if=/dev/$(ls /dev | grep -E "^disk[0-9]+$" | tail -n 1) of=/dev/null bs=4096 count=32')
    output = machine.run('devices drivers trace %s show' % nvme_node)
    check('drivers trace show: the read\'s requests', has(output, r'^trace ring of') and has(output, r'(->|<-) '))
    output = machine.run('devices drivers trace %s capture /tmp/trace.txt; cat /tmp/trace.txt | head -n 3' % nvme_node)
    check('drivers trace capture: written to a file', has(output, r'capture: \d+ entries in /tmp/trace.txt') and
          has(output, r'^trace ring of'))
    output = machine.run('devices drivers trace %s off' % nvme_node)
    check('drivers trace: off', has(output, r'its trace ring is off'))
    output = machine.run('devices drivers swap virtio-net', 120)
    check('drivers swap: the installed file replaces the running copy', has(output, r'drivers swap virtio-net: done'))
    output = machine.run('cp /lib/modules/$(uname -r)/virtio-net.fmod /tmp/virtio-net.fmod; '
                         'devices drivers swap virtio-net /tmp/virtio-net.fmod', 120)
    check('drivers swap NAME FILE: the file installed and swapped in',
          has(output, r'drivers swap virtio-net: done: /tmp/virtio-net.fmod installed and running'))
    output = machine.run('devices drivers rollback virtio-net', 120)
    check('drivers rollback: the copy before is back', has(output, r'drivers rollback virtio-net: done'))
    output = machine.run('drivers restart virtio-net', 120)
    check('drivers restart: a fresh copy, through /bin/drivers', has(output, r'drivers restart virtio-net: done'))
    output = machine.run('devices show 1af4:1000')
    check('drivers restart: the card has virtio-net', has(output, r'virtio-net') and
          has(output, r'Status:\s+\[ok\] Started'))
    output = machine.run('devices drivers load e1000')
    check('drivers load: done', has(output, r'drivers load e1000: done'))
    output = machine.run('devices drivers unload e1000')
    check('drivers unload: done', has(output, r'drivers unload e1000: done'))
    output = machine.run('devices drivers install /nonexistent.pkg')
    check('drivers install: a package that is not there is not installed', has(output, r'did not go through'))
    output = machine.run('devices drivers index')
    check('devices drivers: the drivers program\'s own subcommands are run by it', has(output, r'\S') and
          not has(output, r'usage: devices'))
    output = machine.run('devices power 1b36:000d --json')
    check('devices power --json: the power record by name', has(output, r'"status": "') and
          has(output, r'"idle_allowed": (true|false)') and has(output, r'"suspends": \d+'))
    output = machine.run('devices show %s --tab=parity' % nvme_node)
    check('devices show --tab=parity: its Linux reference', has(output, r'^Follows:\s+Linux 7\.3\.7'))
    output = machine.run('devices show %s --tab=driver' % nvme_node)
    check('devices show --tab=driver: module and signature', has(output, r'^Signature:\s+signed'))
    output = machine.run('devices show %s --tab=all' % nvme_node)
    check('devices show --tab=all: every page', has(output, r'^== Overview') and has(output, r'^== History') and
          has(output, r'^== Parity') and has(output, r'^States:'))
    output = machine.run('devices show %s --all' % nvme_node)
    check('devices show --all: every page', has(output, r'^== Firmware') and has(output, r'^== Dependencies'))
    output = machine.run('devices show %s --tab=dependencies' % nvme_node)
    check('devices show --tab=dependencies', has(output, r'^Needs \(suppliers\):'))
    output = machine.run('devices show %s --tab=history --json' % nvme_node)
    check('devices show --tab --json: the page as JSON', has(output, r'"history": "'))
machine.stop()

failed = False
for name, passed in checks:
    print('[control] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[control] serial logs: ' + ' '.join(logs))
    print('CONTROL TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('CONTROL TEST PASSED: %d checks' % len(checks))
