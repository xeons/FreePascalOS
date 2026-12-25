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
Sound registrations at once in QEMU (docs/architecture/sound.md,
"Registering and its lock"): a machine with no sound device of its own
boots with the audioregistrationtest option, which has three kernel
threads register together, round after round, released at the same
moment on both processors: a codec's input, a headset's input and an
output (kernel/Kernel.AudioRegistrationTest.pas, whose checks stop the
system if one fails). Checks that

  - the test passed (and nothing panicked);
  - /dev has audioin, audioin1 ... audioin5 once each, audio0 ... audio2,
    audio, audiomonitor and audiomonitor0 ... audiomonitor2, and no more;
  - the headsets' inputs that moved along for the codecs' said so, each
    to a higher number.

    test-audio-registration.py <esp-directory> <system-disk-image>

Prints "AUDIO REGISTRATION TEST PASSED" and exits with 0 when every
check passed.
"""
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

ROUNDS = 3
esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'audio-registration-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root audioregistrationtest\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))

machine = SerialMachine(work, 'AUDIO REGISTRATION', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img')], memory='1G')
started = machine.wait_for(machine.prompt, 180)
log = bytes(machine.received).decode(errors='replace').replace('\r', '')
if not started:
    # A failed check of the kernel's test stops the system: say which.
    panic = log[log.find('KERNEL PANIC'):].split('\n')[:4] if 'KERNEL PANIC' in log else []
    machine.give_up('the shell did not start' + (': ' + ' / '.join(line.strip() for line in panic)
                                                  if panic else ''))
check = machine.check
check('the kernel\'s test of registrations at once passed',
      'audio inputs and outputs registered at once, from three threads: passed' in log,
      '\n'.join(line for line in log.split('\n') if 'audio' in line or 'panic' in line.lower()))
check('nothing panicked', 'panic' not in log.lower())

text = machine.shell('ls /dev', 'DEVICES')
names = set(re.findall(r'\b(audio\w*)\b', text))
wanted = {'audio', 'audiomonitor'}
wanted |= {'audioin'} | {'audioin%d' % number for number in range(1, 2 * ROUNDS)}
wanted |= {'audio%d' % number for number in range(ROUNDS)}
wanted |= {'audiomonitor%d' % number for number in range(ROUNDS)}
check('/dev has every input, output and monitor once, and no more', names == wanted,
      'wanted %s, found %s' % (sorted(wanted), sorted(names)))
moves = re.findall(r'/dev/(audioin\d*) is /dev/(audioin\d*) now', log)
check('the headsets\' inputs moved along for the codecs\' (and said so)',
      len(moves) > 0 and all(int(new[7:] or 0) > int(old[7:] or 0) for old, new in moves), str(moves))

machine.power_off()
machine.finish()
for name in ('system.img', 'esp.img'):
    os.remove(os.path.join(work, name))
