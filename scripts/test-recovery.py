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
Recovery test (migration phase 9, docs/architecture/driver-framework-
recovery.md): q35 with an NVMe disk, a USB stick on xHCI, the simulated
radio's node (FPOS0003) and QEMU's edu device for the recovery test
driver, failures injected with driver.inject= and the request watchdog's
limit at 3 s (request.watchdog=3000):

- a hung request: nvme loses its 25th request (request-lose=25, four
  times); the watchdog finds the disk stalled, the ladder restarts the
  driver around a function level reset (the first time: "reset via
  flr"), the disk reads again, nothing left after each removal; the
  fourth failure in 10 minutes disables the device until reboot: failed,
  its reads failing, its recovery.state property saying why;
- a health reporter: the simulated radio's 'firmware' reporter fires
  twice; the first report is recovered by the reporter (the radio off
  the medium and back), the second, inside its grace period, goes on to
  the device's recovery, which restarts the driver; health.firmware
  counts both;
- a USB port reset: the stick's first three transfers time out
  (bus-timeout=1, three times); three in a row send the device to the
  ladder, which restarts it around a reset on its port; the stick's disk
  is there and reads;
- a fault in module code: the recovery test driver's start faults
  (fault-in=start, once) and is unwound at its recovery point; the
  ladder starts it again and it runs;
- a thread ending late: the test driver's thread returns 400 ms after
  it tells the driver it is done; the check after its removal waits for
  it and finds nothing left (as NVMe's recovery thread, which signals
  and then returns).

    test-recovery.py <esp-directory> <system-disk-image>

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
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(root, 'scripts'))
import driver_rebind_groups as groups  # noqa: E402

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'recovery-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
INJECT = ('nvme:request-lose=25,times=4;'
          'simulated-radio:report=firmware,report=firmware,times=1;'
          'usb-storage:bus-timeout=1,times=3;'
          'recovery-test:fault-in=thread,fault-in=deferred,times=1;'
          'virtio-rng:fault-in=start,hang-in=stop,times=1;'
          'e1000:fault-in=stop,times=1;'
          'virtio-blk:fault-after=4,times=1;'
          'virtio-net:alloc-fail=1,times=1')
# PROTECTION_KEYS=1 (make recovery-pks-qemu-test): the same with
# supervisor protection keys on (pks=on, QEMU's TCG with PKS), the test
# driver's faulting start writing into the kernel's data instead.
PROTECTION_KEYS = os.environ.get('PROTECTION_KEYS') == '1'
TEST_OPTIONS = 'recovery,recoveryfault,recoverypks pks=on' if PROTECTION_KEYS else 'recovery,recoveryfault'
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root driver.test=' + TEST_OPTIONS + ' request.watchdog=3000 driver.inject=' + INJECT +
                   ' ' + os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
for name in ('nvme', 'stick', 'vblk'):
    with open(os.path.join(work, name + '.img'), 'wb') as image:
        image.write(b'RECOVER-' + name.encode() + b'\n' + bytes(512 - 9 - len(name)))
        image.truncate(32 * 1024 * 1024)
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

table = groups.compile_table(work)
if table is None:
    print('[recovery] FAIL: iasl (acpica) is needed for the simulated radio\'s node')
    sys.exit(1)
machine = ['-drive', 'if=none,id=nv,format=raw,file=' + os.path.join(work, 'nvme.img'),
           '-device', 'nvme,drive=nv,serial=recover1',
           '-device', 'qemu-xhci,id=xhci',
           '-drive', 'if=none,id=stick,format=raw,file=' + os.path.join(work, 'stick.img'),
           '-device', 'usb-storage,bus=xhci.0,port=2,drive=stick',
           '-device', 'edu',
           '-device', 'virtio-rng-pci,addr=0x10',
           '-netdev', 'user,id=n0', '-device', 'e1000,netdev=n0,addr=0x11',
           '-drive', 'if=none,id=vb,format=raw,file=' + os.path.join(work, 'vblk.img'),
           '-device', 'virtio-blk-pci,drive=vb,addr=0x12',
           '-netdev', 'user,id=n1', '-device', 'virtio-net-pci,netdev=n1,addr=0x13',
           '-acpitable', 'file=' + table]

accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
# KVM does not give guests PKS (Linux 7.3's VMX has no PKS support): TCG.
if PROTECTION_KEYS:
    accelerator = []
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max,+pks' if PROTECTION_KEYS else 'max', '-m', '2G',
    '-smp', '2'] + accelerator + [
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')] + machine + [
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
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


def log():
    return received.decode('utf-8', 'replace')


def wait_for_pattern(pattern, seconds):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if re.search(pattern, log()):
            return True
    return re.search(pattern, log()) is not None


def type_line(text):
    for byte in text.encode() + b'\r':
        try:
            serial_in.write(bytes([byte]))
        except BrokenPipeError:
            return
        time.sleep(0.01)


counter = [0]


def run(command, seconds=60):
    counter[0] += 1
    marker = 'DONE%d' % counter[0]
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    end = time.time() + seconds
    pattern = re.escape(marker).encode() + rb'-\d'
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if re.search(pattern, received[start + len(command):]):
            break
    collect(0.3)
    text = received[start:].decode('utf-8', 'replace')
    found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
    return text, found is not None and found.group(1) == '0'


checks = []


def check(name, passed):
    checks.append((name, passed))
    print('[recovery] ' + ('pass: ' if passed else 'FAIL: ') + name, flush=True)


def count(pattern):
    return len(re.findall(pattern, log()))


def find_disk(label):
    for number in range(12):
        text, ok = run('head -c 16 /dev/disk%d' % number, 20)
        if ok and ('RECOVER-' + label) in text:
            return 'disk%d' % number
    return None


def resolved(name):
    for candidate in (name, 'acpi/' + name):
        _, ok = run('devices show ' + candidate)
        if ok:
            return candidate
    text, _ = run('devices tree', 60)
    found = re.search(r'#(\d+)[^\n]*' + re.escape(name), text) or re.search(re.escape(name) + r'[^\n]*#(\d+)', text)
    return found.group(1) if found else name


shell = serial_in is not None and wait_for_pattern(r'fpos:/\$ ', 240)
check('the shell runs', shell)
if shell:
    collect(8)

if shell:
    check('fault injection is armed', 'armed for nvme' in log() and 'armed for usb-storage' in log())

    # --- The health reporter -------------------------------------------------
    check('health: the simulated radio\'s firmware reporter fired',
          wait_for_pattern(r'\[health\][^\n]*firmware: error 1: injected', 60))
    check('health: the reporter recovered the first',
          wait_for_pattern(r'\[health\][^\n]*firmware: recovered', 30))
    check('health: the second, inside the grace period, goes to the device\'s recovery',
          wait_for_pattern(r'firmware: error 2[^\n]*grace period', 30) and
          wait_for_pattern(r'firmware: the device\'s recovery takes over', 10))
    check('health: the ladder restarted the simulated radio',
          wait_for_pattern(r'\[recovery\][^\n]*\(simulated-radio\): recovered', 60))
    radio = resolved('FPOS0003:00')
    text, ok = run('devices show ' + radio)
    check('health: health.firmware counts two errors', ok and re.search(r'health\.firmware[^\n]*2 errors', text))
    check('health: recovery.state says recovered', ok and re.search(r'recovery\.state[^\n]*recovered', text))
    text, ok = run('devices drivers health')
    check('drivers health: lists the radio\'s firmware reporter, healthy, with its two errors',
          ok and re.search(r'firmware\s+healthy[^\n]*\s2\s', text) is not None)
    text, ok = run('devices drivers health %s diagnose firmware' % radio)
    check('drivers health: diagnose runs the reporter\'s diagnose', ok and 'on the medium' in text)
    text, ok = run('devices drivers health %s dump firmware' % radio)
    check('drivers health: dump takes and shows its dump', ok and 'no firmware to dump' in text)
    # The driver service saves a held dump as a file and clears it.
    saved = False
    for _ in range(12):
        text, ok = run('devices drivers health %s dumps firmware' % radio)
        if ok and re.search(r'/var/log/devices/[^\n]*/firmware-\d{6}\.dump', text) and 'no firmware to dump' in text:
            saved = True
            break
        time.sleep(1)
    check('health dumps: the driver service saved the dump in /var/log/devices', saved)
    check('health dumps: the file names its device, driver and reporter',
          saved and 'reporter firmware' in text and re.search(r'^driver \S+', text, re.M) is not None)
    text, ok = run('devices drivers health %s --json' % radio)
    check('health dumps: saved, it is no longer held in the kernel (the next failure is dumped too)',
          ok and re.search(r'"dumpHeld"\s*:\s*false', text) is not None and '.dump"' in text)
    text, ok = run('devices show %s --tab=health' % radio)
    check('health dumps: the Health tab lists them with the newest', ok and 'Dumps saved:' in text and
          'no firmware to dump' in text)
    text, ok = run('log -s driverservice -g "health dump"')
    check('health dumps: the service says where it saved it', ok and '/var/log/devices/' in text)
    text, ok = run('devices drivers health %s clear firmware' % radio)
    check('drivers health: clear lets it go', ok and 'clear: done' in text)
    text, ok = run('devices drivers health %s recover firmware' % radio)
    check('drivers health: recover by hand is refused when healthy (devlink\'s rule)',
          not ok and 'not done' in text)

    # --- USB: three transfers timed out, the port reset -------------------
    check('usb: three transfers timed out', count(r'\[inject\][^\n]*usb-storage: bus-timeout') >= 3)
    check('usb: the device went to the ladder',
          wait_for_pattern(r'its transfers timed out 3 times in a row', 30))
    check('usb: reset on its port', wait_for_pattern(r'reset on its port and set up again', 60))
    check('usb: the device recovered', wait_for_pattern(r'\[recovery\][^\n]*\(usb\): recovered', 60))
    collect(5)
    stick = find_disk('stick')
    check('usb: the stick\'s disk is there and reads', stick is not None)

    # --- A fault in module code --------------------------------------------
    check('separated allocations: the test module\'s blocks are in its own heap arena',
          wait_for_pattern(r'\[recovery-test\][^\n]*its blocks are in its own heap arena', 60))
    if PROTECTION_KEYS:
        check('protection keys: on, the kernel\'s data pages tagged',
              re.search(r'\[pks\] on: \d+ kernel data pages carry key 1', log()) is not None)
        found = re.search(r'\[pks\] a switch of IA32_PKRS takes[^\n]*', log())
        check('protection keys: the switch measured', found is not None)
        if found:
            print('[recovery] ' + found.group(0), flush=True)
        check('protection keys: the test module writes into the kernel\'s data',
              wait_for_pattern(r'recoverypks: its start writes into the kernel\'s data', 30))
    else:
        check('separated allocations: its write past its block faulted on the guard page',
              wait_for_pattern(r'recoveryfault: its start writes past its heap block', 30))
    check('module fault: the start faulted and was unwound at its recovery point',
          wait_for_pattern(r'recovered from a fault in its driver', 60))
    check('module fault: the ladder started it again',
          wait_for_pattern(r'\[recovery\][^\n]*\(recovery-test\): recovered', 60))
    check('module fault: its register mapping switched to the fence page',
          wait_for_pattern(r'register mappings switched to the fence page', 30))
    check('module fault: the faulted start\'s mapping reads all ones',
          wait_for_pattern(r"faulted start's mapping reads 0x(?i:ffffffff)", 30))
    check('module fault: the test driver runs', wait_for_pattern(r'\[recovery-test\][^\n]*running', 30))
    if PROTECTION_KEYS:
        check('protection keys: the kernel\'s data kept its value (the write faulted on its key)',
              wait_for_pattern(r'the kernel\'s data kept its value: the write faulted on its protection key', 30))
        found = re.search(r'kernel code given the kernel\'s rights by a fault so far: \d+', log())
        if found:
            print('[recovery] ' + found.group(0), flush=True)
        check('protection keys: the fault was a protection key fault',
              re.search(r'recovered from a fault in its driver\'s start[^\n]*address 0x', log()) is not None)

    # --- The rest of driver.inject= ------------------------------------------
    check('thread: the test driver\'s thread faulted on purpose and was unwound',
          wait_for_pattern(r"recovered from a fault in its driver's thread", 60))
    check('deferred: its deferred call faulted on purpose (it did not run)',
          wait_for_pattern(r'\[recovery-test\][^\n]*its deferred call did not run', 60) and
          wait_for_pattern(r'a fault in its deferred call', 30))
    check('thread and deferred: restarted, both run',
          wait_for_pattern(r'\[recovery-test\][^\n]*its deferred call ran', 90))
    # Its thread returns 400 ms after it says it is done (what the stop
    # waits for): the check after the removal waits for it.
    check('a thread returning after its driver heard it end: nothing left after the removal',
          wait_for_pattern(r"\(recovery-test\): nothing left after its driver's removal", 30) and
          re.search(r"\(recovery-test\): left after[^\n]*thread", log()) is None)
    check('fault-in=start: virtio-rng\'s start faulted and was unwound',
          wait_for_pattern(r"inject\][^\n]*virtio-rng: fault-in: start", 30) and
          wait_for_pattern(r"recovered from a fault in its driver's start", 30))
    check('fault-in=start: the ladder started virtio-rng again',
          wait_for_pattern(r'\[recovery\][^\n]*\(virtio-rng\): recovered', 60))
    check('fault-after: virtio-blk\'s 4th request faulted and was unwound',
          wait_for_pattern(r'inject\][^\n]*virtio-blk: fault-after', 60) and
          wait_for_pattern(r"recovered from a fault in its driver's request start", 30))
    check('fault-after: the ladder restarted virtio-blk',
          wait_for_pattern(r'\[recovery\][^\n]*\(virtio-blk\): recovered', 60))
    collect(3)
    check('fault-after: its disk reads again', find_disk('vblk') is not None)
    check('alloc-fail: virtio-net\'s first allocation failed',
          wait_for_pattern(r'inject\][^\n]*virtio-net: alloc-fail', 30))
    text, ok = run('devices show pci/0000:00:13.0')
    check('alloc-fail: its start failed', ok and re.search(r'[Ff]ailed', text) is not None)
    text, ok = run('devices bind pci/0000:00:13.0 --yes', 60)
    collect(3)
    text, ok = run('devices show pci/0000:00:13.0')
    check('alloc-fail: started by hand afterwards', ok and re.search(r'Status:[^\n]*Started', text) is not None)
    text, ok = run('devices restart pci/0000:00:11.0 --yes', 90)
    check('fault-in=stop: e1000\'s stop faulted and was unwound',
          wait_for_pattern(r"recovered from a fault in its driver's stop", 30))
    check('fenced: e1000\'s ports read all ones and its bus calls fail while its driver may run',
          wait_for_pattern(r'0000:00:11\.0: fenced: its bus calls fail, 1 port ranges read all ones', 30))
    check('fault-in=stop: the ladder started e1000 again',
          wait_for_pattern(r'\[recovery\][^\n]*\(e1000\): recovered', 60))
    text, ok = run('devices reset pci/0000:00:11.0 --kind=none --yes', 90)
    check('devices reset: e1000 restarted around a reset by hand (--kind=none)',
          ok and 'reset: done, restarted without a reset' in text and
          wait_for_pattern(r'\[recovery\][^\n]*\(e1000\): a reset by hand: none', 10))
    text, ok = run('devices reset pci/0000:00:11.0 --kind=power --yes', 30)
    check('devices reset: --kind=power is refused (not in the ladder yet)', not ok and 'power cycle' in text)
    text, ok = run('devices show pci/0000:00:11.0')
    check('devices reset: e1000 runs afterwards', ok and re.search(r'Status:[^\n]*Started', text) is not None)
    text, ok = run('devices unbind pci/0000:00:10.0 --yes', 90)
    check('hang-in=stop: virtio-rng\'s stop hung',
          wait_for_pattern(r'inject\][^\n]*virtio-rng: hang-in', 30))
    check('hang-in=stop: disabled until reboot (a call that never returned)',
          wait_for_pattern(r'\[recovery\][^\n]*\(virtio-rng\)[^\n]*disabled until reboot', 60))
    text, ok = run('devices show pci/0000:00:10.0')
    check('hang-in=stop: its status code is DEVICE-DISABLED/DRIVER-HUNG', ok and 'DEVICE-DISABLED/DRIVER-HUNG' in text)

    # --- The hung NVMe request -----------------------------------------------
    disk = None
    for attempt in range(10):
        disk = find_disk('nvme')
        if disk is not None:
            break
        collect(5)
    check('nvme: its disk is there', disk is not None)
    offset = 0
    end = time.time() + 600
    while disk is not None and time.time() < end and 'disabled until reboot' not in ''.join(
            line for line in log().splitlines() if '(nvme)' in line or 'nvme' in line):
        run('dd if=/dev/%s of=/dev/null bs=4096 count=16 skip=%d' % (disk, offset % 8000), 60)
        offset += 16
        if re.search(r'\[recovery\][^\n]*\(nvme\)[^\n]*disabled until reboot', log()):
            break
    check('nvme: the watchdog found the hung request', count(r'\[watchdog\][^\n]*no request completed') >= 1)
    check('nvme: a function level reset', re.search(r'\[pci\][^\n]*reset via flr', log()) is not None)
    check('nvme: recovered three times', count(r'\[recovery\][^\n]*\(nvme\): recovered') >= 3)
    check('nvme: nothing left after its driver\'s removals',
          "(nvme): nothing left after its driver's removal" in log() and
          re.search(r"\(nvme\)[^\n]*left after its driver's removal:", log()) is None)
    check('nvme: the fourth failure disables it until reboot',
          re.search(r'\[recovery\][^\n]*disabled until reboot: it failed 4 times', log()) is not None)
    text, ok = run('devices show 1b36:0010')
    check('nvme: devices shows it failed, with why', ok and 'disabled until reboot' in text)
    check('nvme: its status code is DEVICE-DISABLED/RECOVERY-LIMIT', ok and 'DEVICE-DISABLED/RECOVERY-LIMIT' in text)
    if disk is not None:
        text, ok = run('head -c 16 /dev/' + disk, 30)
        check('nvme: its disk fails now', not (ok and 'RECOVER-' in text))
    # A recovery's swap unloads the old copy: freed, not kept by what it
    # left registered (its driver object's dispatch table, in the
    # kernel's heap, named its transfer routine until Io.Manager deleted
    # a going module's driver objects).
    for name in ('nvme', 'virtio-blk', 'usb-storage'):
        kept = re.search(r'\[modules\] %s: unloaded, but its memory is kept: ([^\n]*)' % re.escape(name), log())
        check('%s: its old copies freed at the recovery swaps, not kept%s' %
              (name, ' (%s)' % kept.group(1) if kept else ''), kept is None)

if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = not checks or any(not passed for _, passed in checks)
passed_count = sum(1 for _, passed in checks if passed)
print('[recovery] %d of %d checks passed' % (passed_count, len(checks)))
if failed:
    print('[recovery] serial log in ' + os.path.join(work, 'serial.log'))
    print('RECOVERY TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('RECOVERY TEST PASSED')
