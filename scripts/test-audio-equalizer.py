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
Output equalizer test: boots the system in its graphical mode (KVM, the
session of user logged in, an HD Audio output recorded to a 48 kHz WAV
file, so QEMU converts nothing) and plays a WAV file of six tones
(100 Hz to 12 kHz, each at -22 dBFS) with the equalizer set by the
equalizer command:

  1. Flat (the default here): what is recorded is the file, bit for bit;
  2. "Bass boost", 3. bands set by hand: each tone's level, against the
     Flat recording, is the response designed for it (the Audio EQ
     Cookbook's biquads, worked out here again) within 0.1 dB;
  4. Flat again: bit for bit once more.

Then the Control Panel's Sound page with the Framework 16 speakers
preset: a screen dump, a band dragged up (the page says so, the curve
follows), Apply (the equalizer command then shows it kept), and a
screen dump of the volume pop-up's Equalizer button. Screen dumps are
kept in build/<arch>/audio-equalizer-test.

    test-audio-equalizer.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import cmath
import json
import math
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.environ.get('EQUALIZER_TEST_WORK') or os.path.join(build_directory, 'audio-equalizer-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
os.makedirs(os.path.join(work, 'esp', 'eq'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('autologin=user\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

RATE = 48000
TONES = [100, 250, 1000, 2500, 6000, 12000]
TONE_AMPLITUDE = 0.08 * 32767
TONE_SECONDS = 3


def make_tones():
    frames = RATE * TONE_SECONDS
    data = bytearray()
    for frame in range(frames):
        left = right = 0.0
        for index, frequency in enumerate(TONES):
            phase = 2 * math.pi * frequency * frame / RATE
            left += TONE_AMPLITUDE * math.sin(phase + index)
            right += TONE_AMPLITUDE * math.sin(phase + 2 * index)
        # A short fade at both ends.
        fade = min(1.0, frame / 480.0, (frames - 1 - frame) / 480.0)
        data += struct.pack('<hh', int(round(left * fade)), int(round(right * fade)))
    header = struct.pack('<4sI4s4sIHHIIHH4sI', b'RIFF', 36 + len(data), b'WAVE', b'fmt ', 16, 1, 2, RATE,
                         RATE * 4, 4, 16, b'data', len(data))
    with open(os.path.join(work, 'esp', 'eq', 'tones.wav'), 'wb') as wav:
        wav.write(header + data)
    return struct.unpack('<%dh' % (len(data) // 2), bytes(data))


source = make_tones()

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

SCREEN_WIDTH, SCREEN_HEIGHT = 1280, 800
recording = os.path.abspath(os.path.join(work, 'sound.wav'))
failures = []


def check(condition, what):
    print(('ok   ' if condition else 'FAIL ') + what)
    sys.stdout.flush()
    if not condition:
        failures.append(what)


for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
qemu = subprocess.Popen(
    ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'kvm', '-cpu', 'host', '-m', '2G', '-smp', '4',
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img',
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
     '-audiodev', 'wav,id=sound0,out.frequency=48000,out.channels=2,out.format=s16,path=' + recording,
     '-device', 'intel-hda', '-device', 'hda-output,audiodev=sound0',
     '-serial', 'pipe:serial', '-display', 'none', '-no-reboot',
     '-monitor', 'unix:monitor.sock,server,nowait', '-qmp', 'unix:control.sock,server,nowait'],
    cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu.log'), 'wb'))
serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
time.sleep(1)
serial_in = os.fdopen(os.open(os.path.join(work, 'serial.in'), os.O_WRONLY), 'wb', buffering=0)
received = bytearray()
connections = {}
serial_log = open(os.path.join(work, 'serial.log'), 'wb')


def read_serial():
    while True:
        try:
            chunk = os.read(serial_out, 4096)
        except BlockingIOError:
            return
        if not chunk:
            return
        received.extend(chunk)
        serial_log.write(chunk)
        serial_log.flush()


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        read_serial()
        if text.encode() in received[start:]:
            return True
        time.sleep(0.05)
    return False


def type_on_serial(data):
    for byte in data:
        serial_in.write(bytes([byte]))
        time.sleep(0.01)


def run(command, seconds=60):
    """Runs command on the serial shell; its output."""
    start = len(received)
    joiner = b' ' if command.rstrip().endswith('&') else b'; '
    type_on_serial(command.encode() + joiner + b'm=42; echo STEP-$m\r')
    wait_for('STEP-42', seconds, start)
    text = received[start:].decode('utf-8', 'replace').replace('\r', '')
    lines = text.split('\n')
    return '\n'.join(line for line in lines[1:] if 'STEP-' not in line and not line.endswith('$ '))


def connect(name):
    if name not in connections:
        connection = socket.socket(socket.AF_UNIX)
        previous = os.getcwd()
        os.chdir(work)
        try:
            connection.connect(name)
        finally:
            os.chdir(previous)
        if name == 'control.sock':
            connection.recv(4096)
            connection.sendall(b'{"execute": "qmp_capabilities"}')
            time.sleep(0.2)
            connection.recv(4096)
        else:
            time.sleep(0.3)
        connections[name] = connection
    return connections[name]


def monitor(command):
    connect('monitor.sock').sendall((command + '\n').encode())
    time.sleep(0.05)


def qmp(command, arguments):
    connection = connect('control.sock')
    connection.sendall(json.dumps({'execute': command, 'arguments': arguments}).encode())
    time.sleep(0.05)
    connection.recv(65536)


def pointer_to(x, y):
    qmp('input-send-event', {'events': [
        {'type': 'abs', 'data': {'axis': 'x', 'value': int(x * 32767 / (SCREEN_WIDTH - 1))}},
        {'type': 'abs', 'data': {'axis': 'y', 'value': int(y * 32767 / (SCREEN_HEIGHT - 1))}}]})


def button(down):
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': down, 'button': 'left'}}]})


def click(x, y):
    pointer_to(x, y)
    time.sleep(0.2)
    button(True)
    time.sleep(0.06)
    button(False)
    time.sleep(0.6)


def drag(x, y, to_x, to_y):
    pointer_to(x, y)
    time.sleep(0.2)
    button(True)
    time.sleep(0.1)
    for step in range(1, 9):
        pointer_to(x + (to_x - x) * step // 8, y + (to_y - y) * step // 8)
        time.sleep(0.08)
    button(False)
    time.sleep(0.6)


def screenshot(name):
    monitor('screendump ' + name + '.ppm')
    time.sleep(1.5)


def places(log_file):
    found = {}
    for line in run('cat ' + log_file).splitlines():
        match = re.match(r'.*place (\S+) (-?\d+) (-?\d+)$', line)
        if match:
            found[match.group(1)] = (int(match.group(2)), int(match.group(3)))
    return found


# --- The designed response (the Audio EQ Cookbook, as Audio.EqualizerDesign) ---

def biquad(kind, frequency, gain, q):
    a = 10 ** (gain / 40)
    w = 2 * math.pi * frequency / RATE
    cosine, alpha = math.cos(w), math.sin(w) / (2 * q)
    root = math.sqrt(a)
    if kind == 'pk':
        b = (1 + alpha * a, -2 * cosine, 1 - alpha * a)
        d = (1 + alpha / a, -2 * cosine, 1 - alpha / a)
    elif kind == 'ls':
        b = (a * ((a + 1) - (a - 1) * cosine + 2 * root * alpha), 2 * a * ((a - 1) - (a + 1) * cosine),
             a * ((a + 1) - (a - 1) * cosine - 2 * root * alpha))
        d = ((a + 1) + (a - 1) * cosine + 2 * root * alpha, -2 * ((a - 1) + (a + 1) * cosine),
             (a + 1) + (a - 1) * cosine - 2 * root * alpha)
    elif kind == 'hs':
        b = (a * ((a + 1) + (a - 1) * cosine + 2 * root * alpha), -2 * a * ((a - 1) + (a + 1) * cosine),
             a * ((a + 1) + (a - 1) * cosine - 2 * root * alpha))
        d = ((a + 1) - (a - 1) * cosine + 2 * root * alpha, 2 * ((a - 1) - (a + 1) * cosine),
             (a + 1) - (a - 1) * cosine - 2 * root * alpha)
    elif kind == 'lp':
        b = ((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2)
        d = (1 + alpha, -2 * cosine, 1 - alpha)
    else:
        b = ((1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2)
        d = (1 + alpha, -2 * cosine, 1 - alpha)
    return b, d


def response(text, frequency):
    words = text.split()
    if words[0] == 'off':
        return 0.0
    total = float(words[1])
    for word in words[2:]:
        if word == 'limit':
            continue
        kind, hz, gain, q = word.split(':')
        b, d = biquad(kind, float(hz), float(gain), float(q))
        z = cmath.exp(-1j * 2 * math.pi * frequency / RATE)
        value = (b[0] + b[1] * z + b[2] * z * z) / (d[0] + d[1] * z + d[2] * z * z)
        total += 20 * math.log10(abs(value))
    return total


# --- The recording ---------------------------------------------------------------

def recorded_samples():
    with open(recording, 'rb') as wav:
        data = wav.read()
    position = data.find(b'data')
    samples = data[position + 8:]
    samples = samples[:len(samples) - len(samples) % 4]
    return struct.unpack('<%dh' % (len(samples) // 2), samples)


def segments(samples):
    """(start, end) frame ranges of sound, apart by at least 0.3 s of silence."""
    found = []
    frames = len(samples) // 2
    start = None
    quiet = 0
    for frame in range(frames):
        loud = samples[2 * frame] != 0 or samples[2 * frame + 1] != 0
        if loud:
            if start is None:
                start = frame
            quiet = 0
            last = frame
        elif start is not None:
            quiet += 1
            if quiet > RATE * 3 // 10:
                found.append((start, last + 1))
                start = None
    if start is not None:
        found.append((start, last + 1))
    return [part for part in found if part[1] - part[0] > RATE]


def level(samples, start, frequency):
    """The tone's amplitude on the left channel over the middle two seconds."""
    first = start + RATE // 2
    count = 2 * RATE
    sine = cosine = 0.0
    for frame in range(first, first + count):
        value = samples[2 * frame]
        phase = 2 * math.pi * frequency * frame / RATE
        sine += value * math.sin(phase)
        cosine += value * math.cos(phase)
    return 2 * math.hypot(sine, cosine) / count


def exact(samples, start):
    """Whether the recording from start is the file, bit for bit (the
    first loud frame lined up with the file's)."""
    first = next(index for index in range(len(source) // 2) if source[2 * index] or source[2 * index + 1])
    recorded = samples[2 * start:2 * (start + len(source) // 2 - first)]
    expected = source[2 * first:]
    different = sum(1 for a, b in zip(recorded, expected) if a != b)
    print('  %d of %d samples differ' % (different, len(expected)))
    return different == 0 and len(recorded) == len(expected)


PLAYS = [('Flat', None), ('Bass boost', 'on -6 limit ls:100:6:0.71'),
         ('by hand', 'on 0 pk:1000:6:1 hs:8000:-6:0.71 hp:150:0:0.71'), ('Flat again', None)]


def play_each():
    shown = run('equalizer show')
    print(shown)
    check('Flat' in shown, 'the output starts flat (%s)' % shown.strip().replace('\n', ' / '))
    for name, text in PLAYS:
        if name == 'Bass boost':
            answer = run('equalizer preset "Bass boost"; echo set $?')
            check('set 0' in answer, 'the Bass boost preset is given (%s)' % answer.strip())
            check(text in run('equalizer show'), 'equalizer show has it')
        elif text is not None:
            answer = run('equalizer set ' + ' '.join(text.split()) + '; echo set $?')
            check('set 0' in answer, 'bands by hand are given (%s)' % answer.strip())
        elif name == 'Flat again':
            run('equalizer preset Flat')
        answer = run('play /volumes/disk0p1/eq/tones.wav; echo played $?', 30)
        check('played 0' in answer, 'played with %s' % name)
        time.sleep(1.5)


def control_panel():
    run('equalizer preset "Framework 16 speakers"')
    run('controlpanel sound > /tmp/cp.log 2>&1 &')
    time.sleep(6)
    found = places('/tmp/cp.log')
    screenshot('sound-page')
    check('equalizer-graph' in found, 'the Sound page shows the equalizer graph')
    band = found.get('equalizer-band-3')
    if band and 'apply' in found:
        drag(band[0], band[1], band[0], band[1] - 40)
        screenshot('band-dragged')
        log = run('cat /tmp/cp.log')
        changed = [line for line in log.splitlines() if 'equalizer on' in line]
        check(changed != [], 'dragging the band changes the equalizer (%s)' % (changed[-1] if changed else 'nothing'))
        click(*found['apply'])
        time.sleep(1)
        shown = run('equalizer show')
        check('made by hand' in shown, 'Apply keeps it (%s)' % shown.strip().replace('\n', ' / '))
    else:
        check(False, 'the band and Apply have places (%s)' % sorted(found))
    run('kill %1')


try:
    if not wait_for('fpos login: ', 180):
        check(False, 'a login prompt on the serial console')
        raise SystemExit(1)
    type_on_serial(b'user\r')
    wait_for('Password: ', 10)
    type_on_serial(b'user\r')
    time.sleep(8)
    play_each()
    control_panel()
finally:
    qemu.kill()
    qemu.wait()
    serial_log.close()

samples = recorded_samples()
parts = segments(samples)
print('recording: %d frames, sound at %s' % (len(samples) // 2, parts))
check(len(parts) >= len(PLAYS), 'every play is in the recording (%d parts)' % len(parts))
if len(parts) >= len(PLAYS):
    check(exact(samples, parts[0][0]), 'Flat is bit for bit')
    check(exact(samples, parts[3][0]), 'Flat after the others is bit for bit')
    flat = [level(samples, parts[0][0], frequency) for frequency in TONES]
    for index in (1, 2):
        name, text = PLAYS[index]
        for tone, frequency in enumerate(TONES):
            measured = 20 * math.log10(level(samples, parts[index][0], frequency) / flat[tone])
            designed = response(text, frequency)
            check(abs(measured - designed) <= 0.1, '%s at %d Hz: %.3f dB, designed %.3f' % (name, frequency,
                                                                                         measured, designed))
for name in ('sound-page', 'band-dragged'):
    path = os.path.join(work, name + '.ppm')
    if os.path.exists(path):
        try:
            from PIL import Image
            Image.open(path).save(os.path.join(work, name + '.png'))
            os.remove(path)
        except ImportError:
            pass
if failures:
    print('%d check(s) failed' % len(failures))
    sys.exit(1)
print('test-audio-equalizer: every check passed')
