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

    test-tco-watchdog.py <esp-directory> <system-disk-image>

Prints "TCO WATCHDOG TEST PASSED" and exits with 0 when every check
passed.
"""
import os
import shutil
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
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
