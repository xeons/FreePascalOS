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
USB network devices test (docs/architecture/driver-framework-usb-class-
drivers.md, "USB Ethernet"): boots q35 with QEMU's usb-net on user
networking twice and checks through the serial shell:

- CDC Ethernet on xHCI: the configuration chosen is the CDC one (QEMU
  lists RNDIS first: usb_choose_configuration takes the class one),
  cdc_ether registers eth0, which DHCP configures and which pings the
  gateway, a bulk transfer each way per frame;
- RNDIS on xHCI: usbconfig=0525:A4A2:2 (writing bConfigurationValue in
  Linux's sysfs) takes the RNDIS configuration, rndis_host's INIT,
  queries and filter, then the same DHCP and pings.

QEMU's usb-net is a full speed device: EHCI (high speed only, its full
speed devices handed to companions) cannot have it.

    test-usb-net.py <esp-directory> <system-disk-image>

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

def collect(seconds):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for(text, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return text.encode() in received[start:]


def type_line(text):
    for byte in text.encode() + b'\r':
        serial_in.write(bytes([byte]))
        time.sleep(0.01)


def run(command, marker, seconds=30):
    """Runs command in the shell; the text it printed and whether it
    exited with 0 (the marker with its status: the echoed command line
    has $? there)."""
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    pattern = re.compile(re.escape(marker).encode() + rb'-\d')
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None and not pattern.search(received, start):
        collect(0.2)
    collect(0.3)
    text = received[start:].decode('utf-8', 'replace')
    found = re.search(re.escape(marker) + r'-(\d+)', text)
    return text, found is not None and found.group(1) == '0'


checks = []
received = bytearray()
qemu = None
serial_out = None
serial_in = None


def check(name, passed):
    checks.append((name, passed))


def boot(name, controller, options):
    global qemu, serial_out, serial_in, received
    work = os.path.join(build_directory, 'usb-net-qemu-test', name)
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    shutil.copytree(esp_directory, os.path.join(work, 'esp'))
    with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as handle:
        handle.write(('mode=text autologin=root ' + options + ' ' +
                      os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
    shutil.copy(system_disk, os.path.join(work, 'system.img'))
    shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
    for suffix in ('.in', '.out'):
        os.mkfifo(os.path.join(work, 'serial' + suffix))
    accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
    qemu = subprocess.Popen([
        'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '2'] + accelerator + [
        '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
        '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
        '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
        '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
        '-device', controller + ',id=usb',
        '-netdev', 'user,id=net0',
        '-device', 'usb-net,bus=usb.0,netdev=net0,mac=52:54:00:12:34:57',
        '-serial', 'pipe:' + os.path.join(work, 'serial'),
        '-display', 'none', '-no-reboot'],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))
    received = bytearray()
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
    return work


def finish(work):
    if qemu.poll() is None:
        qemu.kill()
    qemu.wait()
    os.close(serial_out)
    with open(os.path.join(work, 'serial.log'), 'wb') as output:
        output.write(received)


def test_run(name, controller, options, driver, description):
    work = boot(name, controller, options)
    shell = serial_in is not None and wait_for('fpos:/$ ', 150)
    check(name + ': the shell runs', shell)
    registered = wait_for("register '%s', %s" % (driver, description), 30)
    check(name + ': %s registered the device' % driver, registered)
    log = received.decode('utf-8', 'replace')
    check(name + ': with QEMU\'s address', re.search(r"register '%s'.*52:54:00:12:34:57" % driver, log) is not None)
    check(name + ': the card is eth0', re.search(r'\[net\] eth0: ' + re.escape(description), log) is not None)
    configured = wait_for('configured, address 10.0.2.', 60)
    check(name + ': DHCP configured it', configured)
    if shell and configured:
        _, ok = run('ping -c 3 -W 5 10.0.2.2', 'PINGED', 60)
        check(name + ': it pings the gateway', ok)
        _, ok = run('ping -c 2 -s 1472 -W 5 10.0.2.2', 'PINGBIG', 60)
        check(name + ': with full size frames', ok)
    log = received.decode('utf-8', 'replace')
    check(name + ': no kernel panic', '*** KERNEL PANIC ***' not in log)
    finish(work)
    return all(passed for check_name, passed in checks if check_name.startswith(name + ':'))


passed_runs = []
passed_runs.append(test_run('cdc-ether-xhci', 'qemu-xhci', '', 'cdc_ether', 'CDC Ethernet Device'))
passed_runs.append(test_run('rndis-xhci', 'qemu-xhci', 'usbconfig=0525:A4A2:2', 'rndis_host', 'RNDIS device'))
failed = False
for name, passed in checks:
    print('[usb-net] ' + ('pass: ' if passed else 'FAIL: ') + name)
    failed = failed or not passed
if failed:
    print('[usb-net] serial logs in ' + os.path.join(build_directory, 'usb-net-qemu-test'))
    print('USB NET TEST FAILED')
    sys.exit(1)
shutil.rmtree(os.path.join(build_directory, 'usb-net-qemu-test'), ignore_errors=True)
print('USB NET TEST PASSED')
