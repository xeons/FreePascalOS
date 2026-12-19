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
UEFI variables in the system: boots on OVMF with a writable copy of its
variable store, from a GPT disk image whose EFI system partition holds
the loader twice (\\EFI\\BOOT\\BOOTX64.EFI and \\EFI\\FPOSTEST\\LOADER.EFI),
in text mode with root on the serial console, and checks that

  - the kernel calls the firmware's runtime services (its log line);
  - bootentries lists BootCurrent, BootOrder and the firmware's own
    entries; an ordinary user is refused;
  - bootentries create makes an entry for \\EFI\\FPOSTEST\\LOADER.EFI on
    the ESP (HD(1,GPT,...)/\\EFI\\FPOSTEST\\LOADER.EFI), first in
    BootOrder;
  - after `reboot` the firmware still has it and booted it: BootCurrent
    is the new entry;
  - order, deactivate and delete change the variables as asked, and
    the entry is gone after the next reboot.

    test-firmware-variables.py <esp-directory> <system-disk-image>

Prints "FIRMWARE VARIABLES TEST PASSED" and exits with 0 when every
check passed.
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
work = os.path.abspath(os.path.join(build_directory, 'firmware-variables-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root\n')
os.makedirs(os.path.join(esp, 'EFI', 'FPOSTEST'))
shutil.copy(os.path.join(esp, 'EFI', 'BOOT', 'BOOTX64.EFI'), os.path.join(esp, 'EFI', 'FPOSTEST', 'LOADER.EFI'))
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))

machine = SerialMachine(work, 'FIRMWARE VARIABLES', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')])
machine.wait_for_shell()
check = machine.check
shell = machine.shell


def entry_numbers(listing):
    return re.findall(r'^Boot([0-9A-F]{4})[* ] ', listing, re.MULTILINE)


def value_of(listing, name):
    match = re.search(r'^' + name + r': ([0-9A-F,]*)', listing, re.MULTILINE)
    return match.group(1) if match else None


check('the kernel calls the runtime services', b'[uefi] runtime services at' in machine.received)
listing = shell('bootentries', 'LIST')
check('bootentries lists BootCurrent, BootOrder and the firmware\'s entries',
      value_of(listing, 'BootCurrent') and value_of(listing, 'BootOrder') and entry_numbers(listing), listing)
before = entry_numbers(listing)
refused = shell('su user -c bootentries', 'REFUSED')
check('an ordinary user is refused', 'DONE 0' not in refused and 'not permitted' in refused.lower(), refused)

volumes = shell('volumes', 'VOLUMES')
partition = None
for line in volumes.splitlines():
    match = re.match(r'\s*(disk\d+p1)\b.*FPOS\b', line)
    if match:
        partition = match.group(1)
if partition is None:
    machine.give_up('the ESP is not among the volumes:\n' + volumes)
created = shell('bootentries create -d "FPOS test entry" -p %s -f /EFI/FPOSTEST/LOADER.EFI' % partition,
                'CREATE')
match = re.search(r'Boot([0-9A-F]{4}) created', created)
check('bootentries create makes an entry', 'DONE 0' in created and match, created)
number = match.group(1) if match else 'FFFF'
listing = shell('bootentries', 'LIST2')
check('the new entry is first in BootOrder', (value_of(listing, 'BootOrder') or '').startswith(number), listing)
check('it points at the file on the ESP',
      re.search(r'^Boot' + number + r'\* FPOS test entry\s+HD\(1,GPT,[0-9A-F-]{36},0x800,0x[0-9A-F]+\)'
                r'/\\EFI\\FPOSTEST\\LOADER\.EFI', listing, re.MULTILINE), listing)

machine.reboot()
listing = shell('bootentries', 'AFTER')
check('the firmware kept the entry across the reboot', number in entry_numbers(listing), listing)
check('the firmware booted it (BootCurrent %s)' % number, value_of(listing, 'BootCurrent') == number, listing)

ordered = shell('bootentries order %s && bootentries deactivate %s && bootentries' % (
    ','.join(before + [number]), number), 'ORDER')
check('order puts it last', (value_of(ordered, 'BootOrder') or '').endswith(number) and
      value_of(ordered, 'BootOrder') == ','.join(before + [number]), ordered)
check('deactivate clears its active flag', re.search(r'^Boot' + number + r'  FPOS test entry', ordered,
                                                     re.MULTILINE), ordered)
deleted = shell('bootentries delete %s && bootentries' % number, 'DELETE')
check('delete removes it from the variables and BootOrder', 'DONE 0' in deleted and
      number not in entry_numbers(deleted.split('deleted', 1)[-1]) and
      number not in (value_of(deleted, 'BootOrder') or '').split(','), deleted)
machine.reboot()
listing = shell('bootentries', 'GONE')
check('it is gone after the next reboot', number not in entry_numbers(listing) and entry_numbers(listing), listing)
machine.power_off()
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
