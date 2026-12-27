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
Module unload and swap test (migration phase 7, docs/architecture/
driver-framework-recovery.md, "As built (phase 7)"): q35 with its system
disk on AHCI, a virtio-net card, USB audio on xHCI and QEMU's edu
device for the recovery test driver. Two boots.

The first (driver.test=recovery):
- the copies are listed (drivers copies), each with its copy number
  and hash;
- the system volume's driver: drivers unload ahci is refused, the
  reason saying to reload it; drivers reload ahci while dd reads the
  system disk: its requests are held, the read and the shell's programs
  go on; a restart of the AHCI controller under the mounted root (what
  the request watchdog did in the phase 9 review) leaves the shell
  loading programs;
- drivers reload virtio-net while a ping runs: a new copy replaces the old,
  the ping goes on, nothing leaked; drivers rollback virtio-net brings
  the first copy's bytes back;
- drivers reload usb-audio while /dev/audio plays: the writer waits and
  finishes, the output keeps its place (/dev/audio0);
- a library in use (usb-core) is refused, its users named;
- drivers cycle: recovery-test, virtio-net and usb-audio unloaded and
  loaded CYCLES times each (100 by default), the kernel's pages after
  within a margin of before, and every other loaded module that may be
  unloaded cycled 3 times (MODULE_CYCLES_ALL=1: CYCLES times too);
- suspend to idle with the modules loaded, a reload after the resume.

The second (driver.test=recovery,recoveryunload, the test driver's
script in kernel/drivers/test/Drivers.RecoveryTest.pas):
- a reload whose new copy does not start the device rolls back, the
  device running on the old copy;
- an unload whose driver leaked three blocks reports them (3 blocks)
  and frees them with its heap;
- an unload of a copy whose routine's address the kernel's data holds
  keeps the copy; the next copy clears it and the reaper frees the kept
  one;
- a restart whose stop hangs in module code: the ladder starts the
  device on a fresh copy, the old one kept (hung) while the call is in
  it and freed once it returned;
- an unload whose stop hangs: the device is disabled, the module stays
  loaded, the system goes on.

    test-module-unload.py <esp-directory> <system-disk-image>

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
CYCLES = int(os.environ.get('MODULE_CYCLES', '100'))
CYCLE_ALL = os.environ.get('MODULE_CYCLES_ALL') == '1'
# The kernel's pages after the cycles may exceed those before by this
# much (caches the cycles filled: the log, slab pages kept by the heap).
PAGE_MARGIN = 512

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'module-unload-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copy(system_disk, os.path.join(work, 'system.img'))

checks = []


def check(name, passed):
    checks.append((name, bool(passed)))
    print('[module-unload] ' + ('pass: ' if passed else 'FAIL: ') + name, flush=True)


class Machine:
    def __init__(self, name, test_words):
        self.name = name
        self.directory = os.path.join(work, name)
        os.makedirs(self.directory)
        shutil.copytree(esp_directory, os.path.join(self.directory, 'esp'))
        with open(os.path.join(self.directory, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write(('mode=text autologin=root driver.test=' + test_words + ' ' +
                           os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.directory, 'serial' + suffix))
        accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '2G', '-smp', '2'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.directory, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
            '-netdev', 'user,id=n0', '-device', 'virtio-net-pci,netdev=n0,addr=0x13',
            '-device', 'edu,addr=0x14',
            '-device', 'qemu-xhci,id=xhci,addr=0x15',
            '-audiodev', 'none,id=snd', '-device', 'usb-audio,bus=xhci.0,port=1,audiodev=snd',
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.directory, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()
        self.live_log = open(os.path.join(self.directory, 'serial-live.log'), 'wb', buffering=0)
        self.counter = 0

    def collect(self, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    self.live_log.write(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def log(self, start=0):
        return self.received[start:].decode('utf-8', 'replace')

    def wait_for_pattern(self, pattern, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if re.search(pattern, self.log(start)):
                return True
        return re.search(pattern, self.log(start)) is not None

    def type_line(self, text):
        for byte in text.encode() + b'\r':
            try:
                self.serial_in.write(bytes([byte]))
            except BrokenPipeError:
                return
            time.sleep(0.01)

    def run(self, command, seconds=60):
        self.counter += 1
        marker = 'DONE%d' % self.counter
        start = len(self.received)
        self.type_line(command + '; echo ' + marker + '-$?')
        end = time.time() + seconds
        pattern = re.escape(marker).encode() + rb'-\d'
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if re.search(pattern, self.received[start + len(command):]):
                break
        self.collect(0.3)
        text = self.received[start:].decode('utf-8', 'replace')
        found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
        return text, found is not None and found.group(1) == '0'

    def started(self, device, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            text, ok = self.run('devices show ' + device)
            if ok and re.search(r'Status:[^\n]*Started', text):
                return True
            self.collect(1)
        return False

    def shell(self):
        return self.serial_in is not None and self.wait_for_pattern(r'fpos:/\$ ', 240)

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.directory, 'serial.log'), 'wb') as output:
            output.write(self.received)


def copy_of(machine, name):
    """The live copy number of module name, from drivers copies."""
    text, ok = machine.run('drivers copies')
    found = re.search(r'^' + re.escape(name) + r'\s+live\s+copy (\d+)', text, re.MULTILINE)
    return int(found.group(1)) if ok and found else None


def programs_load(machine):
    """The shell still loads programs from the system volume."""
    text, ok = machine.run('ls /bin | head -n 3 && echo PROGRAMS-OK', 60)
    return ok and 'PROGRAMS-OK' in text


AHCI = 'pci/0000:00:1f.2'
NET = 'pci/0000:00:13.0'
EDU = 'pci/0000:00:14.0'

# --- The first boot ----------------------------------------------------------
first = Machine('first', 'recovery')
shell = first.shell()
check('first boot: the shell runs', shell)
if shell:
    first.collect(5)
    text, ok = first.run('drivers copies')
    check('drivers copies lists the loaded copies with their copy number and hash',
          ok and re.search(r'^ahci\s+live\s+copy \d+\s+[0-9A-F]{16}', text, re.MULTILINE) is not None and
          re.search(r'^virtio-net\s+live\s+copy \d+\s', text, re.MULTILINE) is not None)
    text, ok = first.run('drivers modules')
    check('drivers modules says each copy\'s number, hash and state',
          ok and re.search(r'^loaded virtio-net [^\n]* copy \d+ [0-9A-F]{16} live references', text, re.MULTILINE))

    # --- The system volume ----------------------------------------------------
    text, ok = first.run('drivers unload ahci')
    check('the system volume\'s driver is not unloaded, and the reason says to reload it',
          not ok and 'refused' in text and 'system volume' in text and 'reload it' in text)
    text, ok = first.run('devices show ' + AHCI)
    check('ahci still runs after the refusal', ok and re.search(r'Status:[^\n]*Started', text))
    old = copy_of(first, 'ahci')
    first.type_line('dd if=/dev/disk0 of=/dev/null bs=4096 count=16384 > /tmp/dd-ahci.log 2>&1 && echo DD-OK >> /tmp/dd-ahci.log &')
    first.collect(0.5)
    start = len(first.received)
    text, ok = first.run('drivers reload ahci', 180)
    check('drivers reload ahci: done, the system volume\'s requests held meanwhile',
          ok and 'ahci: done' in text)
    new = copy_of(first, 'ahci')
    check('drivers reload ahci: a new copy runs the controller', old is not None and new is not None and new > old)
    check('the read across the reload finished', first.wait_for_pattern(r'DD-OK', 120) or
          'DD-OK' in first.run('cat /tmp/dd-ahci.log', 60)[0])
    check('the shell loads programs after the reload', programs_load(first))
    check('nothing left after the old ahci copy',
          re.search(r'\[modules\] ahci: leaked', first.log(start)) is None)
    # What the request watchdog did in the phase 9 review: the system
    # disk's controller restarted under the mounted root.
    first.type_line('dd if=/dev/disk0 of=/dev/null bs=4096 count=16384 > /tmp/dd-restart.log 2>&1 && echo DD-OK >> /tmp/dd-restart.log &')
    first.collect(0.5)
    text, ok = first.run('devices restart %s --force --yes' % AHCI, 180)
    check('a restart of the system disk\'s controller under the mounted root', ok)
    check('the read across the restart finished', first.wait_for_pattern(r'DD-OK', 120) or
          'DD-OK' in first.run('cat /tmp/dd-restart.log', 60)[0])
    check('the shell loads programs after the restart', programs_load(first))

    # --- virtio-net during a transfer -----------------------------------------
    check('virtio-net: its interface is configured', first.wait_for_pattern(r'configured, address 10\.0\.2\.', 60))
    _, ok = first.run('ping -c 2 -W 5 10.0.2.2', 40)
    check('virtio-net: pings its gateway', ok)
    first.type_line('ping -c 40 -i 0.2 -W 5 10.0.2.2 > /tmp/ping.log 2>&1 &')
    first.collect(1.5)
    start = len(first.received)
    old = copy_of(first, 'virtio-net')
    text, ok = first.run('drivers reload virtio-net', 120)
    found = re.search(r'virtio-net: done, 1 devices, copy (\d+) replaced copy (\d+)', text)
    check('drivers reload virtio-net during a transfer: a new copy replaces the old one',
          ok and found is not None and old is not None and int(found.group(2)) == old and int(found.group(1)) > old)
    check('virtio-net: nothing leaked by the old copy',
          'did not free' not in text and re.search(r'\[modules\] virtio-net: leaked', first.log(start)) is None)
    check('virtio-net: the old copy freed', first.wait_for_pattern(r'\[modules\] virtio-net: copy %d unloaded' % (old or 0), 30, start))
    first.collect(9)
    text, ok = first.run('cat /tmp/ping.log', 30)
    found = re.search(r'(\d+) packets transmitted, (\d+) (packets )?received', text)
    check('virtio-net: the ping went on across the reload (at most 5 of 40 lost)',
          found is not None and int(found.group(2)) >= 35)
    _, ok = first.run('ping -c 2 -W 5 10.0.2.2', 40)
    check('virtio-net: pings on the new copy', ok)
    text, ok = first.run('drivers rollback virtio-net', 120)
    check('drivers rollback virtio-net: the copy the reload replaced comes back', ok and 'virtio-net: done' in text)
    _, ok = first.run('ping -c 2 -W 5 10.0.2.2', 40)
    check('virtio-net: pings after the rollback', ok)

    # --- USB audio while playing ----------------------------------------------
    text, ok = first.run('ls /dev/audio0', 20)
    check('usb-audio: its output is there', ok)
    first.type_line('head -c 1000000 /dev/zero > /dev/audio && echo PLAYED-OK &')
    first.collect(1.5)
    start = len(first.received)
    text, ok = first.run('drivers reload usb-audio', 120)
    check('drivers reload usb-audio while playing: done', ok and 'usb-audio: done' in text)
    check('usb-audio: the player waited and finished', first.wait_for_pattern(r'PLAYED-OK', 60, start))
    text, ok = first.run('ls /dev/audio0', 20)
    check('usb-audio: the output kept its place', ok)
    check('usb-audio: kept, not gone, across the reload',
          re.search(r'audio[^\n]*held', first.log(start), re.IGNORECASE) is not None or
          re.search(r'\[audio\][^\n]*gone', first.log(start)) is None)

    # --- Refusals ---------------------------------------------------------------
    text, ok = first.run('drivers unload usb-core')
    check('a library in use is not unloaded, its users named', not ok and 'refused' in text and 'others link against (' in text)
    text, ok = first.run('drivers unload no-such-module')
    check('a module not loaded', not ok and 'not loaded' in text)

    # --- Cycles -------------------------------------------------------------------
    for name, device in (('recovery-test', EDU), ('virtio-net', NET), ('usb-audio', None)):
        started_at = time.time()
        text, ok = first.run('drivers cycle %s %d' % (name, CYCLES), 120 + CYCLES * 20)
        found = re.search(r'%s: done[^\n]*?(\d+) cycles, kernel pages (\d+) before, (\d+) after' % re.escape(name), text)
        check('drivers cycle %s %d: every cycle unloaded and loaded it' % (name, CYCLES),
              ok and found is not None and int(found.group(1)) == CYCLES)
        if found:
            before, after = int(found.group(2)), int(found.group(3))
            print('[module-unload] %s: %d cycles in %.0f s, kernel pages %d before, %d after' %
                  (name, CYCLES, time.time() - started_at, before, after), flush=True)
            check('drivers cycle %s: the kernel\'s memory after within %d pages of before' % (name, PAGE_MARGIN),
                  after <= before + PAGE_MARGIN)
        check('drivers cycle %s: nothing leaked' % name, 'did not free' not in text)
        if device:
            check('drivers cycle %s: its device runs afterwards' % name, first.started(device))
    _, ok = first.run('ping -c 2 -W 5 10.0.2.2', 40)
    check('virtio-net: pings after its cycles', ok)
    text, ok = first.run('drivers copies')
    names = re.findall(r'^(\S+)\s+live\s', text, re.MULTILINE)
    others = [name for name in names if name not in ('recovery-test', 'virtio-net', 'usb-audio')]
    cycled = 0
    refused = []
    kept = []
    for name in others:
        text, ok = first.run('drivers unload %s --dry-run' % name)
        if not ok:
            reason = re.search(r'refused \((.*)\)', text)
            refused.append('%s (%s)' % (name, reason.group(1) if reason else text.strip()[:80]))
            continue
        count = CYCLES if CYCLE_ALL else 3
        text, ok = first.run('drivers cycle %s %d' % (name, count), 120 + count * 20)
        # A copy something still points into is kept, never freed: correct,
        # reported with what points into it (the kernel log's "kept by"),
        # and then it is not loaded again.
        if ok and 'its memory kept' in text:
            why = re.search(r'its memory is kept: ([^)\n]*)', text)
            kept.append('%s (%s)' % (name, why.group(1) if why else '?'))
            check('drivers cycle %s: kept, with the reason' % name, why is not None)
            first.run('drivers load %s' % name, 60)
            continue
        check('drivers cycle %s %d' % (name, count), ok and re.search(r': done[^\n]*%d cycles' % count, text))
        check('drivers cycle %s: nothing leaked' % name, 'did not free' not in text)
        cycled += 1
    print('[module-unload] the other modules: %d cycled, %d refused, %d kept' % (cycled, len(refused), len(kept)),
          flush=True)
    for line in refused:
        print('[module-unload]   refused: ' + line, flush=True)
    for line in kept:
        print('[module-unload]   kept: ' + line, flush=True)
    check('most of the other modules cycle', cycled >= len(kept))
    # Frameworks hand a module's state back at its unload (the display
    # layer its held display's routines, the platform layer the
    # controller's table, the WMI bus its drivers' slots).
    # The I/O manager deletes a going module's driver objects (a disk
    # driver's dispatch table named its routines from the kernel's heap).
    # i801's companion platform device names its driver by a copy now.
    for name in ('bochs', 'framework-platform', 'i801', 'nvme', 'virtio-blk', 'usb-storage'):
        if name in others:
            check('drivers cycle %s: freed, not kept (its framework handed its state back)' % name,
                  not any(line.startswith(name + ' ') for line in kept))
    # A WMI driver's slot (8 of them) is let go at its unload: wmi-bmof
    # (QEMU has no WMI device) cycled 10 times, freed each time.
    if 'wmi-bmof' not in names:
        _, ok = first.run('drivers load wmi-bmof', 60)
        check('drivers load wmi-bmof (by name, no device)', ok)
        if ok:
            text, ok = first.run('drivers cycle wmi-bmof 10', 320)
            check('drivers cycle wmi-bmof 10: its WMI driver slot let go at each unload',
                  ok and re.search(r': done[^\n]*10 cycles', text) is not None and 'its memory kept' not in text)
    check('the shell loads programs after the cycles', programs_load(first))

    # --- Suspend to idle ------------------------------------------------------------
    start = len(first.received)
    first.run('suspend --idle --wake-after-ms 1500', 90)
    check('suspend to idle with the modules loaded', first.wait_for_pattern(r'woke from suspend to idle after', 60, start))
    text, ok = first.run('drivers reload virtio-net', 120)
    check('a reload after the resume', ok and 'virtio-net: done' in text)
    _, ok = first.run('ping -c 2 -W 5 10.0.2.2', 40)
    check('virtio-net: pings after the resume and the reload', ok)
    check('first boot: no panic', 'KERNEL PANIC' not in first.log())
first.stop()

# --- The second boot: the test driver's script ---------------------------------
second = Machine('second', 'recovery,recoveryunload')
shell = second.shell()
check('second boot: the shell runs', shell)
if shell:
    second.collect(5)
    check('the recovery test driver runs', second.started(EDU))
    # 2nd start fails: a reload rolls back.
    old = copy_of(second, 'recovery-test')
    start = len(second.received)
    text, ok = second.run('drivers reload recovery-test', 120)
    check('a swap that rolls back: the new copy did not start the device',
          'rolled back' in text and second.wait_for_pattern(r'this start fails', 10, start))
    check('a swap that rolls back: the device runs on the old copy', second.started(EDU))
    check('a swap that rolls back: the old copy is live', copy_of(second, 'recovery-test') == old)
    # 2nd stop leaks.
    start = len(second.received)
    text, ok = second.run('drivers unload recovery-test', 120)
    found = re.search(r'(\d+) heap blocks \((\d+) bytes\) it did not free, freed with its heap', text)
    check('a module leaking on purpose: reported (at least its 3 blocks of 100 bytes), freed with its heap',
          found is not None and int(found.group(1)) >= 3 and int(found.group(2)) >= 300)
    check('a module leaking on purpose: the kernel log says so',
          re.search(r'\[modules\] recovery-test: leaked \d+ heap blocks', second.log(start)) is not None)
    text, ok = second.run('devices show ' + EDU)
    check('unloaded: its device has no driver (DEVICE-NO-DRIVER/MODULE-UNLOADED)',
          ok and 'DEVICE-NO-DRIVER/MODULE-UNLOADED' in text)
    # The 3rd start was the rollback's; the 4th (this load) leaves a
    # routine's address in the kernel's data.
    start = len(second.received)
    text, ok = second.run('drivers load recovery-test', 60)
    check('loaded again: its device runs', ok and second.started(EDU))
    check('the 4th start leaves a routine\'s address in the kernel\'s data',
          second.wait_for_pattern(r'leaves a routine\'s address', 20, start))
    text, ok = second.run('drivers unload recovery-test', 120)
    check('a copy the kernel\'s data points into is kept', ok and 'its memory kept' in text)
    text, ok = second.run('drivers copies')
    check('drivers copies lists it as kept, with why', ok and re.search(r'^recovery-test\s+kept\s', text, re.MULTILINE))
    start = len(second.received)
    text, ok = second.run('drivers load recovery-test', 60)
    check('the next copy clears the address', ok and second.wait_for_pattern(r'clears the address it left', 20, start))
    check('the reaper frees the kept copy',
          second.wait_for_pattern(r'\[modules\] recovery-test: its kept copy is freed', 90, start))
    # 4th stop hangs (a restart): a fresh copy.
    start = len(second.received)
    second.run('devices restart %s --yes' % EDU, 120)
    check('a stop that hangs in module code', second.wait_for_pattern(r'its stop sleeps in its own code', 30, start))
    check('the ladder starts the device on a fresh copy',
          second.wait_for_pattern(r'\[modules\] recovery-test: a fresh copy for the recovery of', 90, start))
    check('the old copy is kept while the call is in it',
          second.wait_for_pattern(r'the old copy is kept while a call into it can still return', 30, start))
    check('the device runs on the fresh copy', second.started(EDU, 60))
    text, ok = second.run('drivers copies')
    check('drivers copies lists the hung copy', ok and re.search(r'^recovery-test\s+hung\s', text, re.MULTILINE))
    check('the hung call returns', second.wait_for_pattern(r'its hung stop returns', 60, start))
    check('then the reaper frees the hung copy',
          second.wait_for_pattern(r'the call left in its old copy returned: the copy goes', 60, start))
    # 5th stop hangs (an unload): disabled, kept loaded.
    start = len(second.received)
    text, ok = second.run('drivers unload recovery-test', 180)
    check('a module hanging in its stop is not unloaded', not ok)
    text, ok = second.run('devices show ' + EDU)
    check('its device is failed', ok and re.search(r'Status:[^\n]*(Failed|Disabled)', text, re.IGNORECASE))
    text, ok = second.run('drivers copies')
    check('the module stays loaded', ok and re.search(r'^recovery-test\s+live\s', text, re.MULTILINE))
    check('the system goes on', programs_load(second))
    second.wait_for_pattern(r'its hung stop returns', 60, start)
    check('second boot: no panic', 'KERNEL PANIC' not in second.log())
second.stop()

failed = not checks or any(not passed for _, passed in checks)
passed_count = sum(1 for _, passed in checks if passed)
print('[module-unload] %d of %d checks passed' % (passed_count, len(checks)))
if failed:
    print('[module-unload] serial logs in ' + work)
    print('MODULE UNLOAD TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('MODULE UNLOAD TEST PASSED')
