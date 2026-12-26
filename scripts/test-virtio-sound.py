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
virtio-snd in QEMU (docs/architecture/driver-framework-status.md,
"virtio-sound"). Two machines:

  - q35 with three virtio-sound-pci cards: one on QEMU's wav backend
    (what it plays is checked by check-audio.py: 1000 Hz for a second,
    then 440 Hz for half a second), one on the none backend (recorded
    from: a second of 16-bit stereo at 48 kHz, again after a restart of
    its node) and one with jacks=1, which QEMU answers JACK_INFO with
    NOT_SUPP for: refused as Linux's probe refuses it;
  - microvm with virtio-sound-device behind virtio-mmio version 2
    (virtsnd_validate refuses a legacy transport): a tone plays to its
    end.

    test-virtio-sound.py <esp-directory> <system-disk-image>

Prints "VIRTIO SOUND TEST PASSED" and exits with 0 when every check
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
work_root = os.path.abspath(os.path.join(build_directory, 'virtio-sound-test'))
shutil.rmtree(work_root, ignore_errors=True)
os.makedirs(work_root)
all_checks = []
failed_logs = []
RECORDING_BYTES = 48000 * 4 + 44


def prepare(name):
    work = os.path.join(work_root, name)
    os.makedirs(work)
    esp = os.path.join(work, 'esp')
    shutil.copytree(esp_directory, esp)
    write_options(esp, 'mode=text autologin=root\n')
    esp_image = os.path.join(work, 'esp.img')
    subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
                   stdout=subprocess.DEVNULL)
    system_image = os.path.join(work, 'system.img')
    shutil.copy(system_disk, system_image)
    return work, esp_image, system_image


def finish(machine, images):
    machine.power_off()
    machine.save_log()
    all_checks.extend(machine.checks)
    if not all(passed for _, passed in machine.checks):
        failed_logs.append(machine.serial_log)
    for image in images:
        os.remove(image)


def log_of(machine):
    return bytes(machine.received).decode(errors='replace').replace('\r', '')


# --- q35: three cards ------------------------------------------------------------------
work, esp_image, system_image = prepare('pci')
recording = os.path.join(work, 'played.wav')
machine = SerialMachine(work, 'VIRTIO SOUND', [
    '-drive', 'format=raw,file=' + esp_image, '-drive', 'format=raw,file=' + system_image,
    '-audiodev', 'wav,id=played,path=' + os.path.relpath(recording),
    '-device', 'virtio-sound-pci,audiodev=played,addr=0a.0',
    '-audiodev', 'none,id=silent', '-device', 'virtio-sound-pci,audiodev=silent,addr=0b.0',
    '-audiodev', 'none,id=jacks', '-device', 'virtio-sound-pci,audiodev=jacks,jacks=1,addr=0c.0'], memory='1G')


def check(what, condition, detail=''):
    machine.check('pci: ' + what, condition, detail)


machine.wait_for_shell()
log = log_of(machine)
check('both cards started by virtio-snd', '0000:00:0A.0 1AF4:1059 Audio device: started, virtio-snd' in log and
      '0000:00:0B.0 1AF4:1059 Audio device: started, virtio-snd' in log, log[-4000:])
check('the streams were queried (PCM_INFO)',
      re.search(r'SID 0: output, formats 0x[0-9A-F]+, rates 0x[0-9A-F]+, channels 1-2 \(used: 16-bit stereo, 48 kHz\)',
                log) and 'SID 1: input' in log, log[-4000:])
check('playback and capture on each', log.count(': 2 streams, 0 jacks, 0 channel maps, 0 controls, playback, '
                                                 'capture') >= 2, log[-4000:])
check('JACK_INFO refused (NOT_SUPP) fails the card, as Linux',
      '0000:00:0C.0: request 0x0001 refused, status 0x8002' in log and
      '0000:00:0C.0 1AF4:1059 Audio device: failed, virtio-snd' in log, log[-4000:])
listing = machine.shell('ls /dev', 'LISTED')
check('/dev/audio0, audio1, audioin and audioin1', all(name in listing.split() for name in
                                                       ('audio0', 'audio1', 'audioin', 'audioin1')), listing)
machine.shell('tone -d /dev/audio0 1000 1', 'TONE1')
machine.shell('tone -d /dev/audio0 440 0.5', 'TONE2')
recorded = machine.shell('record -d /dev/audioin1 /recorded.wav 1; ls -l /recorded.wav', 'RECORDED')
check('a second recorded from the second card', 'RECORDED DONE 0' in recorded and
      (' %d ' % RECORDING_BYTES) in recorded, recorded)
restarted = machine.shell('devices restart pci/0000:00:0b.0 --yes', 'RESTARTED', seconds=60)
machine.collect(2)
recorded = machine.shell('rm /recorded.wav; record -d /dev/audioin1 /recorded.wav 1; ls -l /recorded.wav',
                         'RERECORDED')
check('after a restart of its node the card records again', 'RESTARTED DONE 0' in restarted and
      'RERECORDED DONE 0' in recorded and (' %d ' % RECORDING_BYTES) in recorded, restarted + recorded)
check('nothing panicked', 'KERNEL PANIC' not in log_of(machine))
finish(machine, (esp_image, system_image))
result = subprocess.run([sys.executable, '-I', os.path.join(scripts, 'check-audio.py'), recording, '1000:1.0,440:0.5'],
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
all_checks.append(('pci: QEMU heard 1000 Hz for a second, then 440 Hz for half a second (' +
                   result.stdout.strip().replace('\n', '; ') + ')', result.returncode == 0))

# --- microvm: virtio-sound-device ------------------------------------------------------
work, esp_image, system_image = prepare('mmio')
machine = SerialMachine(work, 'VIRTIO SOUND', [
    '-drive', 'id=esp,if=none,format=raw,file=' + esp_image, '-device', 'virtio-blk-device,drive=esp',
    '-drive', 'id=system,if=none,format=raw,file=' + system_image, '-device', 'virtio-blk-device,drive=system',
    '-audiodev', 'none,id=silent', '-device', 'virtio-sound-device,audiodev=silent',
    '-global', 'virtio-mmio.force-legacy=false'],
    memory='1G', machine='microvm,acpi=on,rtc=on', firmware='/usr/share/edk2/x64/MICROVM.4m.fd')


def check(what, condition, detail=''):
    machine.check('mmio: ' + what, condition, detail)


machine.wait_for_shell()
log = log_of(machine)
devices = machine.shell('devices', 'DEVICES')
check('virtio-mmio.sound started by virtio-snd-mmio',
      re.search(r'virtio-mmio\.sound[^\n]*virtio-snd-mmio', devices), devices)
played = machine.shell('tone 600 0.5', 'PLAYED', seconds=30)
check('a tone plays to its end', 'PLAYED DONE 0' in played, played)
check('nothing panicked', 'KERNEL PANIC' not in log_of(machine))
finish(machine, (esp_image, system_image))

failed = [what for what, passed in all_checks if not passed]
for what, passed in all_checks:
    print(('PASS ' if passed else 'FAIL ') + what)
if failed:
    print('VIRTIO SOUND TEST FAILED: %d of %d checks (serial logs: %s)' % (len(failed), len(all_checks),
                                                                          ', '.join(failed_logs)))
    sys.exit(1)
print('VIRTIO SOUND TEST PASSED: %d checks' % len(all_checks))
