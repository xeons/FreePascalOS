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
Intel's TCO watchdog in QEMU (docs/architecture/driver-framework-status.md,
"Watchdogs"): q35's ICH9 LPC bridge (8086:2918) has QEMU's TCO, whose
second run out resets the machine. The machine boots with watchdog=4,
so the itco-wdt driver, loaded on demand for lpc-ich's sub-function
after the watchdog policy ran, is armed when it registers. Checks that

  - lpc-ich found the TCO ports and itco-wdt the version 2 device;
  - the watchdog was armed for 4 s when it registered;
  - the machine is still up 25 s later, the shell answering, and it
    started once (a pet that failed would have let QEMU reset it);
  - devices tree shows the sub-function bound by itco-wdt.

Then again with a WDAT table (QEMU's -acpitable) whose actions drive the
same TCO, as Intel's firmware writes them (TCO_RLD, TCOv2_TMR, TCO1_CNT's
halt bit, TCO2_STS, and GCS's NO_REBOOT in the RCBA for SET_REBOOT):
wdat-wdt drives it, lpc-ich leaves the TCO to it (acpi_has_watchdog),
it is armed for 4 s and the machine is up, started once, 25 s later.

    test-tco-watchdog.py <esp-directory> <system-disk-image>

Prints "TCO WATCHDOG TEST PASSED" and exits with 0 when every check
passed.
"""
import os
import shutil
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'tco-watchdog-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root watchdog=4\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))


def wdat_table():
    """A WDAT for q35's TCO at ports 660h (ACPI base 600h + 60h)."""
    def entry(action, instruction, space, width, offset, address, value, mask):
        # action, instruction, reserved; generic address (space, bit
        # width, bit offset, access width, address); value, mask.
        return struct.pack('<BBHBBBBQII', action, instruction, 0, space, width * 8, offset,
                           {1: 1, 2: 2, 4: 3}[width], address, value, mask)
    io, memory, preserve = 1, 0, 0x80
    entries = [
        entry(1, 2, io, 2, 0, 0x660, 1, 0x3FF),                       # RESET: TCO_RLD
        entry(6, 3 | preserve, io, 2, 0, 0x672, 0, 0x3FF),            # SET_COUNTDOWN: TCOv2_TMR
        entry(4, 1, io, 2, 0, 0x660, 0, 0x3FF),                       # GET_CURRENT_COUNTDOWN
        entry(8, 0, io, 2, 11, 0x668, 0, 1),                          # GET_RUNNING_STATE
        entry(9, 2 | preserve, io, 2, 11, 0x668, 0, 1),               # SET_RUNNING_STATE
        entry(11, 2 | preserve, io, 2, 11, 0x668, 1, 1),              # SET_STOPPED_STATE
        entry(17, 2 | preserve, memory, 4, 5, 0xFED1F410, 0, 1),      # SET_REBOOT: GCS NO_REBOOT
        entry(32, 0, io, 2, 1, 0x666, 1, 1),                          # GET_STATUS: SECOND_TO_STS
        entry(33, 2, io, 2, 1, 0x666, 1, 1),                          # SET_STATUS
    ]
    body = struct.pack('<IHBBB3sIIIB3sI', 32, 0xFFFF, 0xFF, 0xFF, 0xFF, b'\0' * 3, 600, 0x3FF, 4, 1, b'\0' * 3,
                       len(entries)) + b''.join(entries)
    length = 36 + len(body)
    header = struct.pack('<4sIBB6s8sI4sI', b'WDAT', length, 1, 0, b'FPOS  ', b'TESTWDAT', 1, b'FPOS', 1)
    table = bytearray(header + body)
    table[9] = (-sum(table)) & 0xFF
    return bytes(table)


machine = SerialMachine(work, 'TCO WATCHDOG', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')], memory='1G')
machine.wait_for_shell()
machine.collect(25)
log = bytes(machine.received).decode(errors='replace').replace('\r', '')
check = machine.check
lines = '\n'.join(line for line in log.split('\n') if 'watchdog' in line or 'lpc-ich' in line)
check('lpc-ich found the ICH9 LPC bridge\'s TCO ports', '[lpc-ich] ICH9 LPC bridge: TCO watchdog at ports 0x' in log,
      lines)
check('itco-wdt found the version 2 TCO device', 'Found a ICH9 TCO device (Version=2, TCOBASE=0x' in log, lines)
check('it was armed for 4 s when it registered', 'Intel TCO watchdog armed for 4 s' in log, lines)
text = machine.shell('devices tree', 'TREE')
check('the shell answers 25 s later', 'TREE DONE 0' in text, text[-800:])
check('the machine started once (no reset by the TCO)', log.count(' - kernel starting') == 1)
check('devices tree has the TCO sub-function', 'Intel TCO watchdog' in text, text[-1500:])
check('nothing panicked', 'KERNEL PANIC' not in log)

machine.power_off()
machine.save_log()

# The same TCO through the firmware's WDAT table.
wdat = os.path.join(work, 'wdat.dat')
with open(wdat, 'wb') as output:
    output.write(wdat_table())
machine2 = SerialMachine(work, 'TCO WATCHDOG', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-acpitable', 'file=' + wdat], memory='1G', log_name='serial-wdat.log')
machine2.checks = machine.checks
machine2.wait_for_shell()
machine2.collect(25)
log = bytes(machine2.received).decode(errors='replace').replace('\r', '')
lines = '\n'.join(line for line in log.split('\n') if 'watchdog' in line or 'wdat' in line or 'lpc-ich' in line)
check = machine2.check
check('wdat: wdat-wdt read the table\'s 9 actions', '[wdat] ACPI watchdog: 9 actions, period 600 ms, 3 to 613 s' in log,
      lines)
check('wdat: lpc-ich left the TCO to it', 'Found a ICH9 TCO device' not in log and
      '[lpc-ich] ICH9 LPC bridge: TCO watchdog at' not in log, lines)
check('wdat: armed for 4 s', 'ACPI watchdog (WDAT) armed for 4 s' in log, lines)
text = machine2.shell('echo up', 'UP')
check('wdat: the shell answers 25 s later', 'UP DONE 0' in text, text[-400:])
check('wdat: the machine started once', log.count(' - kernel starting') == 1)
check('wdat: nothing panicked', 'KERNEL PANIC' not in log)
machine2.power_off()
machine2.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
