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
User-mode PCI drivers in QEMU (docs/architecture/
driver-framework-user-mode-u5.md): PCI grants (configuration space,
ports, interrupts, DMA in a translated IOMMU domain of the function's
own, fencing and the function's reset).

Each IOMMU's machine (q35, kernel-irqchip=split, intremap=on; intel-iommu
with caching mode, then amd-iommu with dma-remap) has virtio-rng,
virtio-keyboard and virtio-tablet (modern only, iommu_platform) and an
RTL8139, booted with driver.test=pci, driver.mode=virtio-rng:user and
driver.disable=rtl8139 (the kernel's own driver kept off the card):

  - drivers index: virtio-rng dual mode in user mode, virtio-input user
    mode only, rtl8139test a test driver;
  - each function bound to its relay: virtio's with MSI-X, the RTL8139
    with INTx, all with DMA in a domain of their own;
  - virtio-rng: its entropy source (virtio_rng.N) is read through the
    relay; it keeps being read after crash-every=2;
  - virtio-input: the keyboard (relaykeyboardN) and the tablet are
    published; keys sent with QEMU's sendkey and the tablet's motion
    come through as reports; Caps Lock pressed on it lights it: the
    relay's lock lights (DriverControlInputLights, 1.6) go out on its
    status queue (QEMU's info virtio-queue-status) and reach QEMU's
    keyboard state (its VNC display's vnc_key_guest_leds trace);
  - rtl8139test: frames looped back through its DMA buffers alike; the
    same while it crashes every 2 s; its host exiting, its DMA going
    outside the domain (an IOMMU fault: the instance ends, the host is
    restarted, the frames are alike again and the kernel still runs) and
    an interrupt left unacknowledged (a hang after 2 s) each end in a
    restart; the ledger finds nothing left after an unbind;
  - suspend to idle and back with the hosts running, the frames alike
    after.

A machine without an IOMMU (iommu=off) refuses rtl8139test DMA
(no DMA: no IOMMU translates it; its start fails); with
driver.dma-without-iommu=unconfined it is given unconfined DMA and loops.

The card reader's machine (rtsx; make rtsx-pci-qemu-test runs it alone)
has QEMU's pci-testdev, which rtsxtest binds: the rtsx-pci driver whole
on a modelled RTS525A with a modelled 16 MiB SD card (there is no QEMU
card reader). The card comes up and is published through the block
class as a disk of the block layer (its size, "SD card"); the shell's dd
reads its blocks (the model's pattern, compared by SHA-256), writes
blocks elsewhere and reads them back, and the relay counts the requests.

    test-user-mode-pci-drivers.py <esp-directory> <system-disk-image>

PCI_TESTS= picks machines (intel, amd, none, unconfined, rtsx).
"""

import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

PREFIX = '[user-mode-pci-drivers] '
BASE_OPTIONS = 'driver.test=pci driver.mode=virtio-rng:user driver.disable=rtl8139'
VIRTIO = 'disable-legacy=on,iommu_platform=on'
DEVICES = ['-device', 'virtio-rng-pci,' + VIRTIO,
           '-device', 'virtio-keyboard-pci,id=keyboard,' + VIRTIO,
           '-device', 'virtio-tablet-pci,' + VIRTIO,
           '-netdev', 'user,id=net0', '-device', 'rtl8139,netdev=net0']


class Machine:
    def __init__(self, name, kernel_options, devices, machine_options='q35', memory='1G'):
        self.work = os.path.join(build_directory, 'user-mode-pci-qemu-test-' + name)
        shutil.rmtree(self.work, ignore_errors=True)
        os.makedirs(self.work)
        shutil.copytree(esp_directory, os.path.join(self.work, 'esp'))
        with open(os.path.join(self.work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write(('mode=text autologin=root ' + kernel_options + ' ' +
                           os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(system_disk, os.path.join(self.work, 'system.img'))
        shutil.copy(firmware_variables, os.path.join(self.work, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.work, 'serial' + suffix))
        self.monitor_path = os.path.join(self.work, 'monitor.sock')
        accelerator = (['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK)
                       else [])
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', machine_options, '-cpu', 'max', '-m', memory, '-smp', '4'] +
            accelerator + devices + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(self.work, 'system.img'),
            '-serial', 'pipe:' + os.path.join(self.work, 'serial'),
            '-monitor', 'unix:' + self.monitor_path + ',server,nowait',
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.work, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()
        self.checks = []

    def collect(self, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return text.encode() in self.received[start:]

    def type_line(self, text):
        for byte in text.encode() + b'\r':
            self.serial_in.write(bytes([byte]))
            time.sleep(0.01)

    def start_command(self, command, marker):
        start = len(self.received)
        self.type_line(command + '; echo ' + marker + '-$?')
        return start

    def finished(self, marker, start, command):
        """The command's status once it printed it, else None."""
        text = self.text(start)[len(command):]
        found = re.search(re.escape(marker) + r'-(\d+)', text)
        return None if found is None else found.group(1) == '0'

    def run(self, command, marker, seconds=30):
        """Runs command in the shell: what it printed and whether it exited 0."""
        start = self.start_command(command, marker)
        end = time.time() + seconds
        while time.time() < end and self.finished(marker, start, command) is None and self.qemu.poll() is None:
            self.collect(0.2)
        self.collect(0.2)
        return self.text(start), self.finished(marker, start, command) is True

    def monitor(self, command):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(self.monitor_path)
            connection.settimeout(5)
            time.sleep(0.2)
            try:
                connection.recv(65536)
            except socket.timeout:
                pass
            connection.sendall(command.encode() + b'\n')
            time.sleep(0.3)
            try:
                return connection.recv(65536).decode('utf-8', 'replace')
            except socket.timeout:
                return ''

    def check(self, name, passed):
        self.checks.append((name, bool(passed)))

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.work, 'serial.log'), 'wb') as log:
            log.write(self.received)

    def text(self, start=0):
        return self.received[start:].decode('utf-8', 'replace')

    def report(self, prefix):
        failed = False
        for name, passed in self.checks:
            print(PREFIX + ('pass: ' if passed else 'FAIL: ') + prefix + ': ' + name)
            failed = failed or not passed
        if failed:
            print(PREFIX + 'serial log in ' + os.path.join(self.work, 'serial.log'))
        else:
            shutil.rmtree(self.work, ignore_errors=True)
        return not failed


def relay_line(text, driver):
    for line in text.splitlines():
        if (' driver ' + driver + '  ') in line and 'removed' not in line:
            return line
    return ''


def restarts_of(text, driver):
    found = re.search(r'restarts (\d+)', relay_line(text, driver))
    return int(found.group(1)) if found else -1


def node_of(machine, driver, tag):
    text, ok = machine.run('devices tree', tag)
    found = re.search(r'\[([^\]]+)\] #\d+  driver ' + re.escape(driver), text)
    return found.group(1) if found else None


def driver_log(machine, prefix, tag):
    """The driver hosts' messages starting with prefix (the log service
    keeps a host's standard error)."""
    text, ok = machine.run("log show -g '" + prefix + "'", tag, 30)
    return text




def running(machine, driver, seconds=60, start=0):
    return machine.wait_for(driver + ' runs in process', seconds, start)


def bound_line(text, driver):
    found = re.findall(r'\[relay\] [^\r\n]*\) bound to ' + re.escape(driver) + r'\b', text)
    return found[-1] if found else ''


def entropy_bytes(machine, tag):
    """The virtio_rng source's bytes_read, -1 if it is not there."""
    text, ok = machine.run('devices find "virtio_rng"', 'RNGFIND' + tag)
    found = re.search(r'\[(class/\d+)\]', text)
    if found is None:
        return -1
    text, ok = machine.run('devices show ' + found.group(1), 'RNGSHOW' + tag)
    value = re.search(r'bytes_read:\s*(\d+)', text)
    return int(value.group(1)) if value else -1


def loop(machine, count, tag, seconds=60):
    text, ok = machine.run('pcidrivertest loop %d' % count, 'LOOP' + tag, seconds)
    return ok and ('loop: %d of %d alike' % (count, count)) in text


def wait_restart(machine, start, failure, seconds=30):
    """The relay's recovery for failure, then rtl8139test running again."""
    recovered = machine.wait_for('rtl8139test (process', seconds, start) and \
        re.search(r'rtl8139test \(process \d+\): ' + re.escape(failure) + ', recovering', machine.text(start))
    again = running(machine, 'rtl8139test', seconds, start)
    return bool(recovered), again


def status_used(machine):
    """The virtio keyboard's status queue's used index (-1 unknown)."""
    text = machine.monitor('info virtio-queue-status /machine/peripheral/keyboard/virtio-backend 1')
    found = re.search(r'used_idx:\s+(\d+)', text)
    return int(found.group(1)) if found else -1


def guest_lights(trace_path):
    """The keyboard lights QEMU's VNC display was last told (caps, num,
    scroll), None if never."""
    try:
        with open(trace_path, 'r', errors='replace') as trace:
            found = re.findall(r'vnc_key_guest_leds\D*caps (\d),? num (\d),? scroll (\d)', trace.read())
    except OSError:
        return None
    return tuple(int(value) for value in found[-1]) if found else None


def run_iommu(name, iommu_device, bound_dma):
    trace_path = os.path.join(build_directory, 'user-mode-pci-qemu-test-' + name + '-trace.log')
    if os.path.exists(trace_path):
        os.remove(trace_path)
    machine = Machine(name, 'intremap=on iommu=on ' + BASE_OPTIONS,
                      ['-device', iommu_device] + DEVICES +
                      ['-vnc', 'unix:' + os.path.join(build_directory, 'user-mode-pci-qemu-test-' + name + '-vnc.sock'),
                       '-trace', 'enable=vnc_key_guest_leds,file=' + trace_path],
                      'q35,kernel-irqchip=split', '2G')
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 180)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report(name)
    machine.check('interrupt remapping is on', 'interrupt remapping on' in machine.text())

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists virtio-rng, dual mode in user mode',
                  ok and re.search(r'virtio-rng 1\.0\.0  dual mode, runs in user mode', text))
    machine.check('and virtio-input, user mode only', re.search(r'virtio-input 1\.0\.0  user mode only', text))
    machine.check('and the rtl8139test test driver', re.search(r'rtl8139test 1\.0\.0  user mode only, test', text))

    for driver in ('virtio-rng', 'virtio-input', 'rtl8139test'):
        machine.check(driver + ' runs', running(machine, driver, 90))
    machine.collect(3)
    text = machine.text()
    rng = bound_line(text, 'virtio-rng')
    machine.check('virtio-rng is bound with MSI-X and ' + bound_dma + ' (' + rng + ')',
                  'MSI-X' in rng and bound_dma in rng)
    card = bound_line(text, 'rtl8139test')
    machine.check('rtl8139test is bound with INTx and ' + bound_dma + ' (' + card + ')',
                  'INTx' in card and bound_dma in card)
    machine.check('virtio-input publishes the keyboard',
                  re.search(r'virtio-input: input device "[^"]*Keyboard[^"]*", keyboard relaykeyboard\d', text))
    machine.check('and the tablet as a pointing device',
                  re.search(r'virtio-input: input device "[^"]*Tablet[^"]*", pointing device', text))

    first = entropy_bytes(machine, '1')
    machine.collect(3)
    second = entropy_bytes(machine, '2')
    machine.check('the virtio_rng entropy source is read through the relay (%d, then %d bytes)' % (first, second),
                  second > 0)

    # Keys to the virtio keyboard (QEMU sends to the active keyboard,
    # virtio's once its driver is ready) and the tablet's motion.
    text, ok = machine.run('drivers', 'DRIVERS0')
    before = re.findall(r'virtio-input[^\r\n]*', text)
    start = len(machine.received)
    for key in ('x', 'y', 'shift-z'):
        machine.monitor('sendkey ' + key)
    machine.monitor('mouse_move 100 200')
    machine.collect(2)
    # The relay's keyboard is the console's input: the keys land on the
    # shell's line, which a line kill (Ctrl-U) empties again.
    machine.check('keys sent to the virtio keyboard reach the console through the relay (xyZ)',
                  'xyZ' in machine.text(start))
    machine.serial_in.write(b'\x15')
    machine.collect(1)
    # Caps Lock on the virtio keyboard: its light, through the relay's
    # lights request and the status queue, to QEMU's keyboard state.
    before = status_used(machine)
    # The lights sent at publication (the system's Num Lock, on at boot).
    shown = guest_lights(trace_path)
    machine.check('the keyboard was sent its lights when published (%s)' % (shown,),
                  shown is not None and shown[0] == 0)
    if shown is None:
        shown = (0, 0, 0)
    machine.monitor('sendkey caps_lock')
    machine.collect(2)
    after = status_used(machine)
    machine.check('Caps Lock on the virtio keyboard sends its light on the status queue (used %d, then %d)' %
                  (before, after), after > before >= 0)
    machine.check('and QEMU\'s keyboard shows Caps Lock (%s)' % (guest_lights(trace_path),),
                  guest_lights(trace_path) == (1,) + shown[1:])
    machine.monitor('sendkey caps_lock')
    machine.collect(2)
    machine.check('Caps Lock again puts it out (%s)' % (guest_lights(trace_path),),
                  guest_lights(trace_path) == shown)
    machine.check('the relay says the keyboard has lock lights',
                  re.search(r'virtio-input: input device "[^"]*Keyboard[^"]*", keyboard relaykeyboard\d+, lock lights',
                            machine.text()))
    text, ok = machine.run('drivers', 'DRIVERS0B')
    machine.check('the keys and the motion are virtio-input\'s completed reports',
                  'virtio-input (process' not in machine.text(start) and
                  re.search(r'driver virtio-input[^\n]*\n[^\n]*\n\s*requests \d+ submitted, ([2-9]|\d\d+) completed', text))

    machine.check('rtl8139test loops frames through its DMA buffers', loop(machine, 50, '1'))
    text, ok = machine.run('pcidrivertest counters', 'COUNTERS1')
    machine.check('and takes its interrupts (' + ' '.join(re.findall(r'counters: [^\r\n]*', text)) + ')',
                  ok and re.search(r'interrupts [1-9]', text))

    text, ok = machine.run('drivers inject rtl8139test crash-every=2', 'INJECT1')
    machine.check('crash-every injected into rtl8139test', ok)
    text, ok = machine.run('pcidrivertest loop-repeat 20 100', 'REPEAT', 300)
    machine.run('drivers inject rtl8139test clear', 'CLEAR1')
    machine.check('the frames stay alike while rtl8139test crashes every 2 s',
                  ok and 'loop-repeat: 100 of 100 rounds alike' in text)
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS1')
    machine.check('rtl8139test restarted and runs (' + relay_line(text, 'rtl8139test').strip() + ')',
                  restarts_of(text, 'rtl8139test') >= 2 and 'running' in relay_line(text, 'rtl8139test'))

    machine.run('drivers inject virtio-rng crash-every=2', 'INJECT2')
    machine.collect(7)
    machine.run('drivers inject virtio-rng clear', 'CLEAR2')
    machine.collect(4)
    third = entropy_bytes(machine, '3')
    machine.collect(3)
    fourth = entropy_bytes(machine, '4')
    text, ok = machine.run('drivers', 'DRIVERS2')
    machine.check('virtio-rng restarted and is still read (%d, then %d bytes; %s)' %
                  (third, fourth, relay_line(text, 'virtio-rng').strip()),
                  restarts_of(text, 'virtio-rng') >= 2 and fourth > 0)

    for command, failure, what in (
            ('exit', 'the host ended', 'its host exiting'),
            ('bad-dma', "the device's DMA reached memory it was not given", 'its DMA outside the domain'),
            ('hang-irq', 'an interrupt was not acknowledged', 'an interrupt left unacknowledged')):
        machine.collect(2)
        start = len(machine.received)
        machine.run('pcidrivertest ' + command, command.upper().replace('-', ''), 20)
        recovered, again = wait_restart(machine, start, failure, 40)
        machine.check(what + ' ends the instance ("' + failure + '")', recovered)
        machine.check('rtl8139test is restarted after ' + what, again)
        if command == 'bad-dma':
            machine.check('the IOMMU reported the fault', re.search(r'\[iommu\][^\r\n]*fault', machine.text(start), re.I))
        machine.collect(2)
        machine.check('and loops frames alike after ' + what, loop(machine, 20, command))

    node = node_of(machine, 'rtl8139test', 'TREE1')
    machine.check("the card's node is bound to rtl8139test", node is not None)
    if node:
        node = "'" + node + "'"
        start = len(machine.received)
        text, ok = machine.run('devices unbind --yes ' + node, 'UNBIND', 40)
        machine.check('devices unbind stops rtl8139test', ok)
        machine.collect(3)
        machine.check('the ledger finds nothing left of rtl8139test',
                      re.search(r'\[ledger\] [^\r\n]*\(rtl8139test\): nothing left', machine.text(start)) and
                      'left after its removal:' not in machine.text(start))
        text, ok = machine.run('devices bind ' + node, 'BIND', 40)
        machine.check('devices bind starts it again', ok and running(machine, 'rtl8139test', 30, start))
        machine.check('and it loops frames', loop(machine, 20, 'bind'))

    if name == 'intel':
        # Rematching moves a dual-mode PCI function between modes, as it
        # does USB interfaces: virtio-rng to the kernel's build and back
        # when the driver service sends the index again (its restart).
        for mode, what in (('kernel', 'the kernel\'s build'), ('user', 'user mode')):
            machine.run('drivers mode virtio-rng ' + mode, 'MODE' + mode.upper())
            start = len(machine.received)
            machine.run('service restart driverservice', 'DSRESTART' + mode.upper(), 60)
            machine.check('the index sent again, rematching restarts virtio-rng in ' + what,
                          machine.wait_for('virtio-rng runs in the other mode now: restarted', 60, start))
            if mode == 'user':
                machine.check('virtio-rng runs in a host again', running(machine, 'virtio-rng', 30, start))
            machine.collect(3)
            text, ok = machine.run('drivers', 'DRIVERS' + mode.upper())
            machine.check('virtio-rng\'s relay is ' + ('gone' if mode == 'kernel' else 'running') + ' (' +
                          relay_line(text, 'virtio-rng').strip() + ')',
                          ('running' in relay_line(text, 'virtio-rng')) == (mode == 'user'))
            first = entropy_bytes(machine, 'M1' + mode)
            machine.collect(2)
            machine.check('and the entropy source reads in ' + what + ' (%d bytes)' % first, first > 0)

    text, ok = machine.run('suspend --idle --wake-after-ms 3000', 'IDLE', 90)
    machine.check('suspend to idle and back with the hosts running', ok)
    machine.check('the relay suspended the hosts before the freeze',
                  re.search(r'\[relay\] system suspend: (\d+) of \1 driver hosts suspended their devices',
                            machine.text()) is not None)
    machine.collect(3)
    machine.check('rtl8139test loops frames alike after it', loop(machine, 20, 'idle'))
    machine.check('nothing panicked', 'PANIC' not in machine.text() and 'panic' not in machine.text().lower())
    machine.check('no checking mode check failed', 'CHECK FAILED' not in machine.text())
    machine.stop()
    return machine.report(name)


def run_without_iommu(name, options, expect_dma):
    machine = Machine(name, 'iommu=off ' + BASE_OPTIONS + ' ' + options, DEVICES)
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 180)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report(name)
    machine.wait_for(') bound to rtl8139test', 60)
    machine.collect(5)
    card = bound_line(machine.text(), 'rtl8139test')
    if expect_dma:
        machine.check('rtl8139test is given unconfined DMA (' + card + ')', 'DMA not isolated (no IOMMU)' in card)
        machine.check('rtl8139test runs', running(machine, 'rtl8139test', 60))
        machine.check('and loops frames', loop(machine, 20, 'U'))
    else:
        machine.check('rtl8139test is refused DMA without an IOMMU (' + card + ')',
                      'no DMA: no IOMMU translates it' in card)
        machine.collect(5)
        machine.check('its start fails for want of DMA',
                      'rtl8139test: no grant for the ports or DMA' in driver_log(machine, 'rtl8139test:', 'LOG'))
    machine.stop()
    return machine.report(name)


def card_pattern(first_block, count):
    """The model card's blocks (RtsxReaderModel's TModelSdCard: byte i of
    the card is i * 7 + i div 512, modulo 256)."""
    first = first_block * 512
    return bytes(((first + index) * 7 + (first + index) // 512) & 0xFF for index in range(count * 512))


def sha256_of(text):
    found = re.search(r'\b([0-9a-f]{64})\b', text)
    return found.group(1) if found else ''


def run_rtsx(name):
    import hashlib
    machine = Machine(name, 'driver.test=pci', ['-device', 'pci-testdev'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 180)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report(name)
    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists the rtsxtest test driver',
                  ok and re.search(r'rtsxtest 1\.0\.0  user mode only, test', text))
    machine.check('rtsxtest runs', running(machine, 'rtsxtest', 90))
    machine.wait_for('SD card', 30)
    machine.collect(2)
    found = re.search(r'\[block\] (disk\d+): [^\r\n]*\(32768 blocks of 512 bytes\) SD card', machine.text())
    machine.check('the card is published through the block class: ' + (found.group(0) if found else 'no disk'),
                  found)
    if not found:
        machine.stop()
        return machine.report(name)
    disk = found.group(1)
    text, ok = machine.run('dd if=/dev/%s of=/dev/null bs=512 count=1' % disk, 'PROBE')
    machine.check('dd opens the disk', ok)
    if not ok:
        print(PREFIX + 'dd: ' + ' '.join(text.split()[-40:]))
    text, ok = machine.run('dd if=/dev/%s bs=512 skip=1000 count=8 2>/dev/null | sha256sum' % disk, 'READ')
    expected = hashlib.sha256(card_pattern(1000, 8)).hexdigest()
    machine.check('dd reads its blocks 1000-1007, the card\'s (%s)' % sha256_of(text), sha256_of(text) == expected)
    text, ok = machine.run('dd if=/dev/%s bs=4096 skip=2 count=64 2>/dev/null | sha256sum' % disk, 'READLONG')
    expected = hashlib.sha256(card_pattern(16, 512)).hexdigest()
    machine.check('and 256 KiB in 4 KiB pieces (%s)' % sha256_of(text), sha256_of(text) == expected)
    text, ok = machine.run('drivers', 'BEFORE')
    before = re.search(r'driver rtsxtest[^\n]*\n[^\n]*\n\s*requests (\d+) submitted', text)
    text, ok = machine.run('dd if=/dev/%s of=/tmp/blocks bs=512 skip=1000 count=8 2>/dev/null && '
                           'dd if=/tmp/blocks of=/dev/%s bs=512 seek=3000 count=8 2>/dev/null && sync' % (disk, disk),
                           'WRITE', 60)
    machine.check('dd writes blocks 3000-3007', ok)
    text, ok = machine.run('dd if=/dev/%s bs=512 skip=3000 count=8 2>/dev/null | sha256sum' % disk, 'READBACK')
    expected = hashlib.sha256(card_pattern(1000, 8)).hexdigest()
    machine.check('they read back as written (%s)' % sha256_of(text), sha256_of(text) == expected)
    text, ok = machine.run('drivers', 'AFTER')
    after = re.search(r'driver rtsxtest[^\n]*\n[^\n]*\n\s*requests (\d+) submitted', text)
    machine.check('the relay took them as requests (%s, then %s)' %
                  (before.group(1) if before else '?', after.group(1) if after else '?'),
                  before and after and int(after.group(1)) > int(before.group(1)))
    machine.check('the driver host did not restart', 'rtsxtest (process' not in machine.text())
    machine.stop()
    return machine.report(name)


wanted = os.environ.get('PCI_TESTS', 'intel,amd,none,unconfined,rtsx').split(',')
passed = True
if 'intel' in wanted:
    passed = run_iommu('intel', 'intel-iommu,intremap=on,caching-mode=on', 'DMA in a domain of its own') and passed
if 'amd' in wanted:
    passed = run_iommu('amd', 'amd-iommu,intremap=on,dma-remap=on', 'DMA in a domain of its own') and passed
if 'none' in wanted:
    passed = run_without_iommu('none', '', False) and passed
if 'unconfined' in wanted:
    passed = run_without_iommu('unconfined', 'driver.dma-without-iommu=unconfined', True) and passed
if 'rtsx' in wanted:
    passed = run_rtsx('rtsx') and passed
if not passed:
    print('USER-MODE PCI DRIVER TEST FAILED')
    sys.exit(1)
print('USER-MODE PCI DRIVER TEST PASSED')
