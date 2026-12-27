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
The capsule loader in QEMU (docs/architecture/firmware-variables.md,
"Capsules and the ESRT"):
OVMF has the capsule runtime services but takes no capsule (no
platform reset support, no capsule image library), so every capsule
that reaches the firmware is refused. Checks that

  - the loader passed the runtime services' mask and the kernel made
    /dev/efi_capsule_loader, root's alone (crw-------), and /dev/esrt
    only with an ESRT (OVMF has none, and then nothing says "esrt");
  - a capsule closed before its 28-byte header is whole is dropped
    ("capsule upload not complete"), as is one cut off after two
    writes on one open;
  - an image size of 0 is refused before the firmware is asked
    ("invalid capsule size", EINVAL);
  - INITIATE_RESET flags are refused by the kernel and an unknown
    capsule, with and without PERSIST_ACROSS_RESET, by the firmware's
    QueryCapsuleCapabilities ("capsule not supported", EINVAL);
  - nothing was handed to the firmware, so the restart is the ordinary
    one ("EFI capsule is pending" never said), and nothing panicked.

    test-capsule-loader.py <esp-directory> <system-disk-image>

Prints "CAPSULE LOADER TEST PASSED" and exits with 0 when every check
passed.
"""
import os
import shutil
import struct
import subprocess
import sys
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'capsule-loader-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))

machine = SerialMachine(work, 'CAPSULE LOADER', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')], memory='1G')
check = machine.check

UNKNOWN = '11111111-2222-3333-4444-555555555555'
PERSIST_ACROSS_RESET = 0x10000
INITIATE_RESET = 0x40000


def header(guid, flags, size):
    """EFI_CAPSULE_HEADER: the GUID, its own size (28), flags, image size."""
    return uuid.UUID(guid).bytes_le + struct.pack('<III', 28, flags, size)


def octal(data):
    return ''.join('\\%03o' % byte for byte in data)


def write_capsule(data, marker):
    """What the kernel said and the shell's status for one write."""
    output = machine.shell("printf '%s' > /dev/efi_capsule_loader" % octal(data), marker)
    machine.collect(0.5)
    status = output.split(marker + ' DONE')[-1].split()[0] if marker + ' DONE' in output else '?'
    return output, status


def log_text():
    return bytes(machine.received).decode(errors='replace').replace('\r', '')


machine.wait_for_shell()
log = log_text()
uefi_lines = '\n'.join(line for line in log.splitlines() if '[uefi]' in line or 'esrt' in line)
check('the runtime services\' mask came from the loader', 'services supported ' in log, uefi_lines)
listing = machine.shell('ls -l /dev/efi_capsule_loader', 'LOADER')
check('/dev/efi_capsule_loader is root\'s alone', 'crw------- 1 root root' in listing, listing)
esrt = machine.shell('ls /dev/esrt', 'ESRT')
check('no /dev/esrt without an ESRT', 'ESRT DONE 2' in esrt and '[esrt]' not in log, esrt + uefi_lines)

output, status = write_capsule(bytes(10), 'SHORT')
check('a capsule closed before its header is whole is dropped',
      'capsule upload not complete' in output and status == '0', output)
output = machine.shell("{ printf '\\021\\021'; printf '\\021\\021'; } > /dev/efi_capsule_loader", 'TWO')
machine.collect(0.5)
check('as is one cut off after two writes',
      output.count('capsule upload not complete') == 1 and 'TWO DONE 0' in output, output)
output, status = write_capsule(header(UNKNOWN, 0, 0), 'EMPTY')
check('an image size of 0 is refused before the firmware is asked',
      'invalid capsule size' in output and 'capsule not supported' not in output and status != '0', output)
check('with EINVAL', 'Invalid argument' in output, output)
output, status = write_capsule(header(UNKNOWN, INITIATE_RESET, 28), 'INITIATE')
check('INITIATE_RESET is not a flag the kernel passes',
      'capsule not supported' in output and status != '0' and 'Invalid argument' in output, output)
output, status = write_capsule(header(UNKNOWN, 0, 28), 'UNKNOWN')
check('the firmware refuses an unknown capsule',
      'capsule not supported' in output and status != '0', output)
output, status = write_capsule(header(UNKNOWN, PERSIST_ACROSS_RESET, 28), 'PERSIST')
check('and one to keep across the reset',
      'capsule not supported' in output and status != '0', output)
check('no capsule was handed over', 'Successfully' not in log_text() and 'capsule update failed' not in log_text())
check('nothing panicked', 'KERNEL PANIC' not in log_text())
machine.power_off()
check('no capsule pending at the end', 'EFI capsule is pending' not in log_text())
machine.save_log()
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
