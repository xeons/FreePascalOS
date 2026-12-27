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
virtio-mmio in QEMU (docs/architecture/driver-framework-status.md,
"virtio devices"): QEMU's microvm with OVMF's MICROVM.4m.fd, no PCI, the
ESP and the system disk as virtio-blk-device, a virtio-rng-device and a
virtio-net-device (user networking). Three boots:

  - ACPI (LNRO0005), QEMU's default transports (version 1, legacy);
  - ACPI with virtio-mmio.force-legacy=false (version 2, modern);
  - ACPI off, the transports named by virtio_mmio.device= (eight, at
    microvm's addresses without the second I/O APIC: the empty ones are
    placeholders, declined quietly).

Each checks that the transports' driver took them and made a sub-node
for each device with its driver, the version the transports report,
the disks with interrupts, the system volume (the shell starts), the
entropy source, the network card's address from QEMU's DHCP, a restart
of the entropy source's node, and that nothing panicked.

    test-virtio-mmio.py <esp-directory> <system-disk-image>

Prints "VIRTIO MMIO TEST PASSED" and exits with 0 when every check
passed.
"""
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work_root = os.path.abspath(os.path.join(build_directory, 'virtio-mmio-test'))
shutil.rmtree(work_root, ignore_errors=True)
os.makedirs(work_root)
firmware = '/usr/share/edk2/x64/MICROVM.4m.fd'
if not os.path.exists(firmware):
    print('VIRTIO MMIO TEST FAILED: no %s (edk2-ovmf\'s microvm firmware)' % firmware)
    sys.exit(1)

COMMAND_LINE = ' '.join('virtio_mmio.device=512@0x%x:%d' % (0xfeb00000 + index * 0x200, 5 + index)
                        for index in range(8))
BOOTS = [
    ('acpi-legacy', 'microvm,acpi=on,rtc=on', [], '', 1),
    ('acpi-modern', 'microvm,acpi=on,rtc=on', ['-global', 'virtio-mmio.force-legacy=false'], '', 2),
    ('command-line', 'microvm,acpi=off,ioapic2=off,rtc=on', [], COMMAND_LINE, 1),
]

all_checks = []
failed_logs = []
for name, machine_type, extra, options, version in BOOTS:
    work = os.path.join(work_root, name)
    os.makedirs(work)
    esp = os.path.join(work, 'esp')
    shutil.copytree(esp_directory, esp)
    write_options(esp, 'mode=text autologin=root ' + options + '\n')
    esp_image = os.path.join(work, 'esp.img')
    subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
                   stdout=subprocess.DEVNULL)
    system_image = os.path.join(work, 'system.img')
    shutil.copy(system_disk, system_image)
    machine = SerialMachine(work, 'VIRTIO MMIO', [
        '-drive', 'id=esp,if=none,format=raw,file=' + esp_image, '-device', 'virtio-blk-device,drive=esp',
        '-drive', 'id=system,if=none,format=raw,file=' + system_image, '-device', 'virtio-blk-device,drive=system',
        '-device', 'virtio-rng-device',
        '-netdev', 'user,id=net0', '-device', 'virtio-net-device,netdev=net0', *extra],
        memory='1G', machine=machine_type, firmware=firmware)

    def check(what, condition, detail=''):
        machine.check('%s: %s' % (name, what), condition, detail)

    machine.wait_for_shell()
    devices = machine.shell('devices', 'DEVICES')
    log = bytes(machine.received).decode(errors='replace').replace('\r', '')
    transport_driver = 'virtio-mmio-cmdline' if options else 'virtio-mmio'
    for kind, driver in (('block', 'virtio-blk-mmio'), ('rng', 'virtio-rng-mmio'), ('net', 'virtio-net-mmio')):
        lines = [line for line in devices.splitlines() if ('virtio-mmio.' + kind) in line]
        check('virtio-mmio.%s started by %s' % (kind, driver),
              lines and all(('driver ' + driver) in line for line in lines), devices)
    check('two disks behind the transports',
          len([line for line in devices.splitlines() if 'virtio-mmio.block' in line and '[ok]' in line]) == 2, devices)
    check('the transports are %s\'s' % transport_driver, ('driver ' + transport_driver) in devices, devices)
    if options:
        check('the command line devices were registered as Linux says',
              'Registering device virtio-mmio.0 at 0xFEB00000-0xFEB001FF, IRQ 5.' in log, log[-3000:])
        check('an empty transport is a placeholder, declined quietly',
              'a placeholder transport (device id 0)' in devices, devices)
    block = re.search(r'\[(sub/[^\]]*/virtio)\][^\n]*virtio-blk-mmio', devices)
    rng = re.search(r'virtio-mmio\.rng\s+\[(sub/[^\]]*)\]', devices)
    shown = machine.shell('devices show ' + block.group(1), 'SHOWN') if block else ''
    check('the transport says version %d' % version, ('virtio-mmio.version: %d' % version) in shown, shown)
    check('the disks take interrupts', log.count(': interrupts by its virtio-mmio line') >= 2, log[-3000:])
    check('the network card takes interrupts', 'network card, interrupts by its virtio-mmio line' in log, log[-3000:])
    check('the entropy source virtio_rng.0', 'Entropy source virtio_rng.0' in devices, devices)
    address = ''
    for _ in range(20):
        address = machine.shell('ifconfig eth0', 'ADDRESS')
        if 'inet 10.0.2.15' in address:
            break
        machine.collect(1)
    check('eth0 got 10.0.2.15 from QEMU\'s DHCP', 'inet 10.0.2.15' in address, address)
    if rng:
        restarted = machine.shell('devices restart ' + rng.group(1) + ' --yes', 'RESTARTED', seconds=60)
        after = machine.shell('devices', 'AFTER')
        check('the entropy source\'s node restarts', 'RESTARTED DONE 0' in restarted and
              'Entropy source virtio_rng.' in after, restarted + after)
    else:
        check('the entropy source\'s node restarts', False, devices)
    check('nothing panicked', 'KERNEL PANIC' not in bytes(machine.received).decode(errors='replace'))
    machine.power_off(expect_off='acpi=off' not in machine_type)
    machine.save_log()
    all_checks.extend(machine.checks)
    if not all(passed for _, passed in machine.checks):
        failed_logs.append(machine.serial_log)
    for image in (system_image, esp_image):
        os.remove(image)

failed = [what for what, passed in all_checks if not passed]
for what, passed in all_checks:
    print(('PASS ' if passed else 'FAIL ') + what)
if failed:
    print('VIRTIO MMIO TEST FAILED: %d of %d checks (serial logs: %s)' % (len(failed), len(all_checks),
                                                                         ', '.join(failed_logs)))
    sys.exit(1)
print('VIRTIO MMIO TEST PASSED: %d checks' % len(all_checks))
