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
Hardware error records in QEMU (docs/architecture/hardware-errors.md).
Boots q35 (one Intel processor, TCG) with a virtio network adapter
behind a PCI Express root port and QEMU's error record store (acpi-erst,
backed by a file), and checks:

- the log: machine checks set up (Intel, 10 banks, software recovery),
  AER on the root ports (the host bridge's _OSC granted it), the error
  record store in use;
- AER: a correctable error (bad TLP) injected at the adapter with the
  monitor's pcie_aer_inject_error becomes a corrected PCIe record of
  that function; an uncorrectable non-fatal one (unsupported request)
  a recoverable record with its recovery;
- machine checks: a corrected error put in bank 2 with the monitor's
  mce is found by the poll (mce.interval=2); an action required data
  load error while a program runs (a shell loop) ends that program and leaves a
  recoverable record that says so; hwreport --errors lists them;
- a fatal machine check (processor context corrupt) panics, writing the
  record, which the error record store keeps: after system_reset the
  next boot reads it back as a previous boot's record (hwreport --errors).

    test-hardware-errors.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import time

# The adapter is virtio-net with aer=on: QEMU's e1000e keeps its Device
# Control error reporting bits read-only zero (no pcie_cap_deverr_init),
# so it never sends an error message.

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

work = os.path.join(build_directory, 'hardware-errors-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root mce.interval=2 ' + os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() +
                  '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
with open(os.path.join(work, 'erst.bin'), 'wb') as store:
    store.truncate(64 * 1024)
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
monitor_path = os.path.join(work, 'monitor.sock')

qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max,vendor=GenuineIntel', '-m', '1G', '-smp', '1',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-object', 'memory-backend-file,id=erstnvram,mem-path=' + os.path.join(work, 'erst.bin') +
    ',size=0x10000,share=on',
    '-device', 'acpi-erst,memdev=erstnvram',
    '-device', 'pcie-root-port,id=errport,chassis=2,slot=2',
    '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0,bus=errport,id=errnic,aer=on',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-display', 'none'],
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
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    wait_for(marker + '-', seconds, start)
    collect(0.3)
    text = plain(received[start:])
    found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
    return text, found is not None and found.group(1) == '0'


def monitor(command):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.connect(monitor_path)
        connection.settimeout(5)
        time.sleep(0.3)
        try:
            connection.recv(65536)
        except socket.timeout:
            pass
        connection.sendall(command.encode() + b'\n')
        time.sleep(1)
        try:
            reply = connection.recv(65536).decode('utf-8', 'replace')
        except socket.timeout:
            reply = ''
        # What the monitor said, for the log of a failed run.
        reply = re.sub(r'\x1b\[[0-9;]*[A-Za-z]|\(qemu\) ?', '', reply)
        # The monitor echoes the command as it is typed: keep what follows.
        reply = reply.split(command)[-1].strip()
        print('monitor: ' + command + (' -> ' + reply.replace('\n', ' | ') if reply else ''))
        return reply


def plain(data):
    # The log's tags are colored: drop the escape sequences.
    return re.sub(r'\x1b\[[0-9;]*m', '', data.decode('utf-8', 'replace'))


def log_since(start):
    return plain(received[start:])


checks = []
shell = serial_in is not None and wait_for('fpos:/$ ', 150)
checks.append(('the shell runs', shell))
log = plain(received)
checks.append(('machine checks set up: Intel, 10 banks, software recovery',
               re.search(r'\[hardware\] machine checks: Intel, 10 banks[^\n]*software recovery', log) is not None))
checks.append(("the host bridge's _OSC granted AER", re.search(r'_OSC granted:[^\n]* AER', log) is not None))
checks.append(('the root port reports errors (AER)',
               re.search(r'\[pci\] [0-9a-fA-F:.]+ error reporting \(AER\)', log) is not None))
checks.append(('the error record store is used', '[hardware] error record store: 0 records read' in log))

if shell:
    # AER: correctable, then uncorrectable non-fatal.
    start = len(received)
    monitor('pcie_aer_inject_error -c errnic 0x40')
    seen = wait_for('PCIe correctable error', 15, start)
    checks.append(('an injected correctable AER error is logged', seen))
    text = log_since(start)
    checks.append(("as the adapter's corrected record, attributed to its device node",
                   re.search(r'corrected PCI Express error #\d+ at 0000:01:00\.0 \(device #\d+\): '
                             r'PCIe correctable error, 1AF4:', text) is not None))
    start = len(received)
    monitor('pcie_aer_inject_error errnic 0x100000')
    seen = wait_for('PCIe uncorrectable error (non-fatal)', 15, start)
    checks.append(('an injected non-fatal AER error is logged', seen))
    text = log_since(start)
    checks.append(('with its decoded status and its recovery',
                   'unsupported request' in text and 'Recovery:' in text))

    # A corrected machine check, found by the poll.
    start = len(received)
    monitor('mce 0 2 0x9c0000000000009f 0 0x7654321000 0x8c')
    checks.append(('a corrected machine check in bank 2 is found by the poll',
                   wait_for('bank 2', 20, start) and 'corrected' in log_since(start)))

    # An action required data load while a program runs: it ends.
    # A shell loop runs in user mode nearly all the time, where the
    # machine check must land (in the kernel it would panic, rightly).
    start = len(received)
    type_line('sh -c "while :; do :; done" &')
    wait_for('fpos:/$ ', 10, start)
    time.sleep(2)
    start = len(received)
    monitor('mce 0 1 0xbd80000000000134 0x6 0x123456000 0x8c')
    ended = wait_for('ended', 20, start)
    text = log_since(start)
    checks.append(('an action required error in a program is recorded as recoverable',
                   'recoverable' in text and 'bank 1' in text))
    checks.append(('and the program is ended', ended))

    text, ok = run('hwreport --errors', 'ERRORS', 60)
    checks.append(('hwreport --errors lists the PCIe and machine check records',
                   ok and 'PCIe AER' in text and 'machine check' in text))
    checks.append(("with the corrected record's decoded status (bad TLP)", 'bad TLP' in text))
    checks.append(('with the summary (AER ports, ERST in use)',
                   'ERST (in use)' in text and re.search(r'PCIe error reporting: [1-9]', text) is not None))

    # A fatal machine check: panic, the record kept in the ERST.
    start = len(received)
    monitor('mce 0 3 0xb200000000000150 0x5 0 0')
    panicked = wait_for('fatal hardware error', 30, start)
    checks.append(('a processor context corrupt machine check panics', panicked))
    checks.append(('and the record is kept in the error record store',
                   wait_for("kept in the firmware's error record store", 10, start)))
    start = len(received)
    monitor('system_reset')
    shell2 = wait_for('fpos:/$ ', 180, start)
    checks.append(('the machine boots again', shell2))
    text = log_since(start)
    checks.append(('the store gives the record back at start',
                   re.search(r"error record store: 1 records read, 1 of the kernel's cleared", text) is not None))
    if shell2:
        text, ok = run('hwreport --errors', 'ERRORS2', 60)
        checks.append(("hwreport --errors shows it as the previous boot's",
                       ok and 'previous boot' in text and 'error record store (ERST)' in text and 'fatal' in text))

qemu.terminate()
try:
    qemu.wait(10)
except subprocess.TimeoutExpired:
    qemu.kill()
with open(os.path.join(work, 'serial.log'), 'wb') as saved:
    saved.write(received)

failed = 0
for name, passed in checks:
    print(('ok    ' if passed else 'FAIL  ') + name)
    if not passed:
        failed += 1
print(f'{len(checks)} checks, {failed} failed (serial log: {os.path.join(work, "serial.log")})')
sys.exit(1 if failed else 0)
