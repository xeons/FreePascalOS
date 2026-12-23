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
HD Audio codec sub-nodes (docs/architecture/device-nodes.md, function
sub-nodes): boots q35 with an Intel HD Audio controller and three QEMU
codecs (hda-duplex, hda-output, hda-micro) and checks through the serial
shell and the devices command that

- the controller makes a sub-node for each codec (codec0-codec2, the
  function hd-audio.codec with the codec's ids: hdaudio:v1af4...) and
  the generic codec driver binds each; the codecs' jacks are properties
  of their nodes;
- the outputs and inputs are there (/dev/audio0-2, /dev/audioin and
  /dev/audioin1);
- the controller restarted while a codec plays: its codecs' drivers stop
  first and come back on the same nodes (the same node numbers), the
  ledger finds nothing left after any removal, sound plays on;
- one codec restarted while it plays: the others stay, nothing left;
- the controller unbound: its codecs' nodes wait for it
  (DEVICE-WAITING/BUS-DEVICE); bound again, they start.

    test-hdaudio-codecs.py <esp-directory> <system-disk-image>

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

work = os.path.join(build_directory, 'hdaudio-codecs-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(('mode=text autologin=root ' + os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

CONTROLLER = '8086:2668'
accelerator = ['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK) else []
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '2G', '-smp', '2'] + accelerator + [
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-audiodev', 'none,id=snd', '-device', 'intel-hda,id=hda',
    '-device', 'hda-duplex,bus=hda.0,cad=0,audiodev=snd',
    '-device', 'hda-output,bus=hda.0,cad=1,audiodev=snd',
    '-device', 'hda-micro,bus=hda.0,cad=2,audiodev=snd',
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
received = bytearray()
live_log = open(os.path.join(work, 'serial-live.log'), 'wb', buffering=0)


def collect(seconds):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                live_log.write(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for_pattern(pattern, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end and qemu.poll() is None:
        collect(0.2)
        if re.search(pattern, received[start:]):
            return True
    return re.search(pattern, received[start:]) is not None


def wait_for(text, seconds, start=0):
    return wait_for_pattern(re.escape(text.encode()), seconds, start)


def type_line(text):
    for byte in text.encode() + b'\r':
        try:
            serial_in.write(bytes([byte]))
        except BrokenPipeError:
            return
        time.sleep(0.01)


counter = [0]


def run(command, seconds=60):
    """Runs command in the shell: the text after it and whether it
    exited with 0."""
    counter[0] += 1
    marker = 'DONE%d' % counter[0]
    start = len(received)
    type_line(command + '; echo ' + marker + '-$?')
    wait_for_pattern(re.escape(marker).encode() + rb'-\d', seconds, start)
    collect(0.3)
    text = received[start:].decode('utf-8', 'replace')
    found = re.search(re.escape(marker) + r'-(\d+)', text[len(command):])
    return text, found is not None and found.group(1) == '0'


checks = []


def check(name, passed):
    checks.append((name, passed))
    print('[hdaudio-codecs] ' + ('pass: ' if passed else 'FAIL: ') + name, flush=True)


def nothing_left(text):
    return ("nothing left after its driver's removal" in text and
            "left after its driver's removal:" not in text)


def action(command, device, what):
    text, ok = run('devices %s %s --yes' % (command, device), 120)
    collect(2)
    check('%s: devices %s done' % (what, command), ok and ': done' in text)
    return text


def started(device):
    text, ok = run('devices show ' + device)
    return ok and re.search(r'Status:\s+\[ok\]', text) is not None


def codec_nodes():
    """{codecN: (node number, driver)} from devices tree."""
    text, ok = run('devices tree', 60)
    return dict((name, (int(number), driver)) for name, number, driver in
                re.findall(r'\[sub/[^\]]*/(codec\d+)\] #(\d+)\s+driver (\S+)', text))


def plays():
    """Writing to /dev/audio0 finishes (the output takes the samples)."""
    _, ok = run('head -c 96000 /dev/zero > /dev/audio0', 30)
    return ok


shell = serial_in is not None and wait_for('fpos:/$ ', 180)
check('the shell runs', shell)
if shell:
    collect(8)

if shell:
    log = received.decode('utf-8', 'replace')
    check('the controller found three codecs', re.search(r'\[audio\] HD Audio 8086:2668, codecs at 0007', log)
          is not None)
    nodes = codec_nodes()
    check('a sub-node for each codec', sorted(nodes) == ['codec0', 'codec1', 'codec2'])
    check('the generic codec driver bound each',
          len(nodes) == 3 and all(driver == 'hda-codec-generic' for _, driver in nodes.values()))
    if 'codec0' in nodes:
        text, ok = run('devices show %d' % nodes['codec0'][0], 30)
        check('codec0: the function hd-audio.codec, made by the controller',
              ok and 'function hd-audio.codec' in text)
        check('codec0: its codec ids are identifiers', 'hdaudio:v1af4' in text.lower())
        check('codec0: its jacks are properties', 'jack.' in text)
    text, ok = run('devices show ' + CONTROLLER, 30)
    check('the controller: its driver made 3 sub-nodes', ok and '3 sub-node(s)' in text)
    text, ok = run('ls /dev/audio0 /dev/audio1 /dev/audio2 /dev/audioin /dev/audioin1', 20)
    check('three outputs and two inputs', ok)
    check('the first output plays', plays())

    # The controller restarted while codec0 plays.
    before = codec_nodes()
    type_line('head -c 800000 /dev/zero > /dev/audio0 &')
    collect(0.5)
    start = len(received)
    action('restart', CONTROLLER, 'controller')
    collect(2)
    log = received[start:].decode('utf-8', 'replace')
    check('controller restart: nothing left after any removal', nothing_left(log))
    check('controller restart: its codecs stopped first (4 removals checked)',
          log.count("nothing left after its driver's removal") >= 4)
    check('controller restart: started again', started(CONTROLLER))
    after = codec_nodes()
    check('controller restart: the same codec nodes came back, started',
          before == after and len(after) == 3)
    check('controller restart: sound plays after it', plays())

    # One codec restarted while it plays.
    if 'codec1' in after:
        number = after['codec1'][0]
        type_line('head -c 800000 /dev/zero > /dev/audio1 &')
        collect(0.5)
        start = len(received)
        action('restart', '%d' % number, 'codec1')
        log = received[start:].decode('utf-8', 'replace')
        check('codec1 restart: nothing left', nothing_left(log))
        check('codec1 restart: only codec1 stopped', log.count("nothing left after its driver's removal") == 1)
        check('codec1 restart: started again', started('%d' % number))

    # Unbound, the codecs wait for their controller.
    start = len(received)
    action('unbind', CONTROLLER, 'controller')
    log = received[start:].decode('utf-8', 'replace')
    check('controller unbind: nothing left', nothing_left(log))
    if 'codec0' in after:
        text, ok = run('devices show %d' % after['codec0'][0], 30)
        check('controller unbind: codec0 waits for it', 'DEVICE-WAITING/BUS-DEVICE' in text)
    action('bind', CONTROLLER, 'controller')
    check('controller bind: started', started(CONTROLLER))
    check('controller bind: the codecs started again', codec_nodes() == after)
    check('controller bind: sound plays', plays())

if qemu.poll() is None:
    qemu.kill()
qemu.wait()
with open(os.path.join(work, 'serial.log'), 'wb') as output:
    output.write(received)
failed = not checks or any(not passed for _, passed in checks)
if failed:
    print('[hdaudio-codecs] serial log in ' + os.path.join(work, 'serial.log'))
    print('HD AUDIO CODECS TEST FAILED')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('HD AUDIO CODECS TEST PASSED')
