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
Runtime power test (docs/architecture/driver-framework-runtime-power.md):
boots a q35 machine with a PCI Express root port without hotplug at
00:1c.0 and QEMU's virtio balloon behind it, which the runtime power
test driver binds (driver.test=runtimepower, kernel/drivers/devices/
Drivers.RuntimePowerTest.pas); a BIOS date of 2024 (pci_bridge_d3_possible
lets ports of 2015 and later go to D3) and the test SSDT
(tools/RuntimePowerTest/runtime-power.asl: the port's companion with a
power resource, an LPS0 device with one constraint).

Checks:
  1. the driver's own checks (idle device to D3hot after its delay, the
     port down after its only child and in D3hot through its companion
     (no power management capability: no D3cold, as Linux), a hold
     bringing both back with the configuration restored, the delay after a release, a failed resume reported and
     the driver restarted): every [rtpm-test] line PASS;
  2. Device Manager's view: devices show gives power.runtime for both;
  3. a restart of the device: no runtime power hold left over (leak);
  4. suspend to idle: the suspended device and port stay down (direct
     complete), the standby constraint check finds the port's constraint
     met, the machine wakes and the shell answers;
  5. nothing panicked.

    test-runtime-power.py <esp-directory> <system-disk-image>

Environment: ACCEL=kvm to use KVM (the default is TCG). Exits with 0 when
every check passed.
"""
import os
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
build_directory = os.path.dirname(esp_directory)
work = os.path.join(build_directory, 'runtime-power-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('test-exit mode=text autologin=root driver.test=runtimepower driver.disable=virtio-balloon power.runtime.auto=usb,xhci\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

if shutil.which('iasl') is None:
    print('RUNTIME POWER TEST FAILED: iasl (acpica) is needed for the test SSDT')
    sys.exit(1)
table = os.path.join(work, 'runtime-power')
subprocess.run(['iasl', '-p', table, os.path.join(ROOT, 'tools', 'RuntimePowerTest', 'runtime-power.asl')],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

kvm = os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK)
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if kvm else ['-cpu', 'max']),
    '-m', '1G', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
    '-smbios', 'type=0,date=01/01/2024',
    '-acpitable', 'file=' + table + '.aml',
    '-device', 'pcie-root-port,id=rtpmport,bus=pcie.0,addr=0x1c.0,chassis=9,slot=9,hotplug=off',
    '-device', 'virtio-balloon-pci,bus=rtpmport,disable-legacy=on',
    '-device', 'qemu-xhci,id=rtpmxhci,bus=pcie.0,addr=0x10.0',
    '-device', 'usb-tablet,id=rtpmtablet,bus=rtpmxhci.0',
    '-qmp', 'unix:' + os.path.join(work, 'qmp.socket') + ',server=on,wait=off',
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
if serial_in is None:
    print('RUNTIME POWER TEST FAILED: QEMU did not start')
    sys.exit(1)
received = bytearray()
failures = []
passes = []


def collect(seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.02)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.1)
        if received.find(text.encode(), start) >= 0:
            return True
        if qemu.poll() is not None:
            return False
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.02)


counter = [0]


def run(command, seconds=60):
    """Runs command in the shell; its output and whether it finished."""
    counter[0] += 1
    marker = 'RTPM%d' % counter[0]
    start = len(received)
    try:
        type_on_serial(('%s; echo %s" done"\r' % (command, marker)).encode())
    except OSError:
        return '', False
    ok = wait_for(marker + ' done', seconds, start)
    return bytes(received[start:]).decode(errors='replace'), ok


def check(ok, what):
    (passes if ok else failures).append(what)
    print(('PASS ' if ok else 'FAIL ') + what, flush=True)


def finish():
    with open(serial_log, 'wb') as log:
        log.write(received)
    if qemu.poll() is None:
        qemu.kill()
    qemu.wait()
    for name in ('system.img', 'vars.fd'):
        try:
            os.remove(os.path.join(work, name))
        except OSError:
            pass
    shutil.rmtree(os.path.join(work, 'esp'), ignore_errors=True)
    if failures:
        print('RUNTIME POWER TEST FAILED: %d of %d checks (serial log in %s)'
              % (len(failures), len(failures) + len(passes), serial_log))
        sys.exit(1)
    print('RUNTIME POWER TEST PASSED: %d checks (serial log in %s)' % (len(passes), serial_log))
    sys.exit(0)


def move_tablet():
    """Moves QEMU's usb-tablet (QMP input-send-event): its remote wakeup."""
    import json
    import socket
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.settimeout(5)
    try:
        connection.connect(os.path.join(work, 'qmp.socket'))
        reader = connection.makefile('r')
        reader.readline()
        connection.sendall(b'{"execute": "qmp_capabilities"}\n')
        reader.readline()
        for value in (8000, 16000, 24000):
            # No device named: that is a display's; the tablet is the
            # only absolute pointer, so it takes the events.
            event = {'execute': 'input-send-event',
                     'arguments': {'events': [{'type': 'abs', 'data': {'axis': 'x', 'value': value}},
                                              {'type': 'abs', 'data': {'axis': 'y', 'value': value}}]}}
            connection.sendall((json.dumps(event) + '\n').encode())
            reader.readline()
            time.sleep(0.3)
        return True
    except OSError as error:
        print('     QMP: %s' % error, flush=True)
        return False
    finally:
        connection.close()


def property_line(text, name):
    for line in text.splitlines():
        if name + ':' in line:
            return line.strip()
    return ''


if not wait_for('fpos:/$ ', 240):
    check(False, 'the shell started')
    finish()

# 1. The driver's own checks (the tablet moved when it waits for a
# remote wakeup).
if wait_for('[rtpm-test] usb: waiting for a remote wakeup', 180):
    time.sleep(0.5)
    check(move_tablet(), 'QMP: the tablet moved for its remote wakeup')
if not wait_for('[rtpm-test] done:', 120):
    check(False, 'the test driver finished its checks')
log = bytes(received).decode(errors='replace')
driver_lines = [line.strip() for line in log.splitlines() if '[rtpm-test]' in line]
for line in driver_lines:
    if ' PASS ' in line + ' ' or ' FAIL ' in line + ' ':
        what = line.split('PASS ', 1)[-1] if 'PASS ' in line else line.split('FAIL ', 1)[-1]
        check('PASS ' in line, 'driver: ' + what)
    else:
        print('     ' + line, flush=True)
check(any('done:' in line and ' 0 failed' in line for line in driver_lines), 'driver: none of its checks failed')

device = 'pci/0000:01:00.0'
port = 'pci/0000:00:1c.0'

# 2. Device Manager's view.
text, ok = run('devices show ' + device)
line = property_line(text, 'power.runtime')
print('     ' + device + ': ' + line, flush=True)
# D3cold below a port in D3cold (pci_bus_set_current_state).
check(ok and 'suspended' in line and ('D3hot' in line or 'D3cold' in line), 'devices show: the device suspended in D3')
text, ok = run('devices show ' + port)
line = property_line(text, 'power.runtime')
print('     ' + port + ': ' + line, flush=True)
# QEMU's root port has no power management capability: D3hot through
# its companion (Linux's d3cold_allowed is off without one).
check(ok and 'suspended D3hot' in line, 'devices show: the root port suspended in D3hot')

# 3. A restart: no hold left over.
start = len(received)
text, ok = run('devices restart %s --yes' % device, 120)
collect(3)
after = bytes(received[start:]).decode(errors='replace')
check(ok, 'restart of the test device ran')
check('runtime power hold' not in after, 'restart: no runtime power hold left over')
time.sleep(2)
text, ok = run('devices show ' + device)
check('suspended' in property_line(text, 'power.runtime'), 'restarted device suspended again')

# 4. Suspend to idle with the device and port down.
start = len(received)
text, ok = run('suspend --idle --wake-after-ms 1500', 120)
collect(3)
after = bytes(received[start:]).decode(errors='replace')
for line in after.splitlines():
    if '[standby]' in line or 'system sleep:' in line:
        print('     ' + line.strip(), flush=True)
check('woke from suspend to idle after' in after, 'suspend to idle woke')
check('devices stay suspended (runtime)' in after and
      any('system sleep:' in line and not ' 0 devices stay' in line for line in after.splitlines()),
      'suspend to idle: runtime suspended devices stayed down')
check('2 device constraints for the deepest idle state' in log + after,
      'standby: the LPS0 constraint read')
check('1 of 2 device constraints not met going in' in after, 'standby: the port\'s constraint met, one not')
check('constraint not met: \\_SB_.RPDZ needs D3hot, is D0' in after,
      'standby: the constraint of a device kept in D0 said not met')
text, ok = run('echo still here')
check(ok and 'still here' in text, 'the shell answers after the wake')

# 5. Nothing panicked.
check(b'KERNEL PANIC' not in received, 'no kernel panic')
finish()
