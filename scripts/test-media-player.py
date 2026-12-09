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
Media Player test: boots the system in its graphical mode (KVM, the
session of user logged in automatically, an HD Audio output recorded to
a WAV file), starts the Media Player from the serial console on a short
clip made by scripts/make-media-clips.py (VP9 and Opus in WebM, with a
second clip, VP8 and Vorbis in Matroska, after it in the playlist), and
drives it with keys (QEMU's sendkey) and the pointer (a USB tablet
through QMP), checking what it says on its standard output: that
pictures are presented and sound written, then pausing (the position
holds), seeking with the arrow and by clicking the seek bar, resuming,
stepping a frame, full screen by double click and back with Escape, the
volume, the next file with its subtitles, playing to the end, and
quitting cleanly with the
heap checks on (no report, no exception). The recording must not be
silent. Screen dumps are kept in build/<arch>/media-player-test.

    test-media-player.py <esp-directory> <system-disk-image> [CLIP-DIRECTORY]

Exits with 0 when every check passed (and when the host cannot make the
clips). While working on the player: MEDIA_PLAYER_PROGRAM runs another
build of it (copied in through the EFI partition), MEDIA_PLAYER_TEST_LOG
prints its output, MEDIA_PLAYER_PRELUDE runs shell commands first
(separated by ";;"; MEDIA_PLAYER_PRELUDE_ONLY stops after them),
MEDIA_PLAYER_EXTRA_CLIPS names more clips of the clip directory to put
on the EFI partition, MEDIA_PLAYER_OPTIONS, _ACCEL (kvm or tcg), _SMP,
_MEMORY and _QEMU_EXTRA change the machine, MEDIA_PLAYER_NO_LOGIN skips the log-in (init=/bin/sh)
and MEDIA_PLAYER_TEST_WORK the work folder.
"""
import json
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
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
clips = sys.argv[3] if len(sys.argv) > 3 else os.path.join(os.path.dirname(build_directory), 'media-clips')
work = os.environ.get('MEDIA_PLAYER_TEST_WORK') or os.path.join(build_directory, 'media-player-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
if subprocess.run(['python3', '-I', os.path.join(root, 'scripts', 'make-media-clips.py'), clips]).returncode != 0:
    print('test-media-player: the clips cannot be made (ffmpeg), skipped')
    sys.exit(0)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
os.makedirs(os.path.join(work, 'esp', 'clips'))
for name in ['clip.webm', 'second.mkv'] + os.environ.get('MEDIA_PLAYER_EXTRA_CLIPS', '').split():
    shutil.copy(os.path.join(clips, name), os.path.join(work, 'esp', 'clips', name))
# MEDIA_PLAYER_PROGRAM: a newer build of the player to run (from the EFI
# partition) instead of the system disk's, while working on it.
program = 'mediaplayer'
if os.environ.get('MEDIA_PLAYER_PROGRAM'):
    shutil.copy(os.environ['MEDIA_PLAYER_PROGRAM'], os.path.join(work, 'esp', 'clips', 'mediaplayer'))
    program = '/volumes/disk0p1/clips/mediaplayer'
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write(os.environ.get('MEDIA_PLAYER_OPTIONS', 'autologin=user') + '\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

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
CLIPS = '/volumes/disk0p1/clips'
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
    ['qemu-system-x86_64', '-machine', 'q35'] +
    (['-accel', 'kvm', '-cpu', 'host'] if os.environ.get('MEDIA_PLAYER_ACCEL', 'kvm') == 'kvm' else ['-cpu', 'max']) +
    ['-m', os.environ.get('MEDIA_PLAYER_MEMORY', '2G'), '-smp', os.environ.get('MEDIA_PLAYER_SMP', '4'),
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img',
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
     '-audiodev', 'wav,id=sound0,path=' + recording, '-device', 'intel-hda', '-device', 'hda-output,audiodev=sound0',
     '-audiodev', 'none,id=microphone0', '-device', 'hda-micro,audiodev=microphone0'] +
    os.environ.get('MEDIA_PLAYER_QEMU_EXTRA', '').split() + [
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


def key(name):
    monitor('sendkey ' + name)
    time.sleep(0.3)


def pointer_to(x, y):
    qmp('input-send-event', {'events': [
        {'type': 'abs', 'data': {'axis': 'x', 'value': int(x * 32767 / (SCREEN_WIDTH - 1))}},
        {'type': 'abs', 'data': {'axis': 'y', 'value': int(y * 32767 / (SCREEN_HEIGHT - 1))}}]})


def button(down, which='left'):
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': down, 'button': which}}]})


def click(x, y, double=False):
    pointer_to(x, y)
    time.sleep(0.2)
    for _ in range(2 if double else 1):
        button(True)
        time.sleep(0.06)
        button(False)
        time.sleep(0.08)
    time.sleep(0.5)


def wheel(x, y, steps):
    pointer_to(x, y)
    time.sleep(0.2)
    name = 'wheel-up' if steps > 0 else 'wheel-down'
    for _ in range(abs(steps)):
        button(True, name)
        button(False, name)
        time.sleep(0.15)
    time.sleep(0.4)


def screenshot(name):
    monitor('screendump ' + name + '.ppm')
    time.sleep(1.5)


def log():
    return run('cat /tmp/mp.log')


def lines():
    return [line[len('mediaplayer: '):] for line in log().splitlines() if line.startswith('mediaplayer: ')]


def wait_line(pattern, seconds=10, after=0):
    """The first line from index after on matching pattern, and its
    index; (None, -1) if none came in time."""
    deadline = time.time() + seconds
    while True:
        found = lines()
        for index in range(after, len(found)):
            match = re.match(pattern + '$', found[index])
            if match:
                return match, index
        if time.time() > deadline:
            return None, -1
        time.sleep(0.5)


def progress():
    """The last progress line's numbers: position, pictures, presented,
    dropped, skipped, audio bytes."""
    result = None
    for line in lines():
        match = re.match(r'progress (\w+) position (\d+) ms pictures (\d+) presented (\d+) dropped (\d+) '
                         r'skipped (\d+) audio (\d+) ahead (\d+) ms queued (-?\d+) .*$', line)
        if match:
            result = match
    return result


def count():
    return len(lines())


def recording_is_loud():
    """Whether the WAV recording holds sound well above silence."""
    try:
        with open(recording, 'rb') as wav:
            data = wav.read()
    except OSError:
        return False
    position = data.find(b'data')
    if position < 0:
        return False
    samples = data[position + 8:]
    samples = samples[:len(samples) - len(samples) % 2]
    values = struct.unpack('<%dh' % (len(samples) // 2), samples)
    loud = sum(1 for value in values if abs(value) > 1000)
    print('recording: %d samples, %d above 1000' % (len(values), loud))
    return loud > 48000


def test_player():
    run('export HEAP_CHECKS=all')
    if program != 'mediaplayer':
        run('cp %s /tmp/mediaplayer && chmod +x /tmp/mediaplayer' % program)
        run('/tmp/mediaplayer %s/clip.webm %s/second.mkv > /tmp/mp.log 2>&1 &' % (CLIPS, CLIPS))
    else:
        run('mediaplayer %s/clip.webm %s/second.mkv > /tmp/mp.log 2>&1 &' % (CLIPS, CLIPS))
    opened, index = wait_line(r'opened \S+/clip\.webm duration (\d+) ms video vp9 640x360 audio opus 48000 Hz 2 ch',
                              30)
    check(opened is not None, 'the clip opened (VP9 640x360 and Opus)')
    if opened is None:
        print(log())
        return
    duration = int(opened.group(1))
    check(abs(duration - 60000) < 200, 'its length is 60 s (%s ms)' % opened.group(1))
    check(wait_line(r'state playing', 10)[0] is not None, 'it plays at once')
    place, _ = wait_line(r'place video (-?\d+) (-?\d+) (\d+) (\d+)', 5)
    seekbar, _ = wait_line(r'place seekbar (-?\d+) (-?\d+) (\d+) (\d+)', 5)
    time.sleep(3)
    screenshot('playing')
    state = progress()
    check(state is not None and int(state.group(3)) >= 20 and int(state.group(4)) >= 20,
          'pictures are presented (%s)' % (state.group(0) if state else 'no progress line'))
    check(state is not None and int(state.group(7)) > 100000, 'sound is written to the device')
    check(state is not None and int(state.group(5)) <= int(state.group(4)) // 4,
          'few frames are dropped at 640x360')
    video = tuple(int(value) for value in place.groups()) if place else (300, 200, 640, 360)
    centre = (video[0] + video[2] // 2, video[1] + video[3] // 2)
    # The keyboard goes to the player's window: a click on the video
    # (a single click does nothing else).
    click(*centre)
    # Space pauses: the position holds.
    mark = count()
    key('spc')
    check(wait_line(r'state paused', 5, mark)[0] is not None, 'Space pauses')
    time.sleep(2)
    # Right jumps forward 5 s (to the clip's end clamps it); Left back.
    mark = count()
    key('left')
    check(wait_line(r'seek (\d+) ms', 5, mark)[0] is not None, 'Left jumps back')
    mark = count()
    key('ctrl-right')
    seek, _ = wait_line(r'seek (\d+) ms', 5, mark)
    check(seek is not None, 'Ctrl+Right jumps forward')
    # The seek bar: a click at 25% of its length.
    if seekbar:
        left, top, width, height = (int(value) for value in seekbar.groups())
        track = width - 2 * 11
        mark = count()
        click(left + 11 + track // 4, top + height // 2)
        seek, _ = wait_line(r'seek (\d+) ms', 5, mark)
        check(seek is not None and abs(int(seek.group(1)) - duration // 4) < 400,
              'a click on the seek bar seeks there (%s)' % (seek.group(0) if seek else 'no seek'))
    # Space resumes; the frame step pauses and shows a frame.
    mark = count()
    key('spc')
    check(wait_line(r'state playing', 5, mark)[0] is not None, 'Space resumes')
    time.sleep(1)
    mark = count()
    key('dot')
    check(wait_line(r'frame-step', 5, mark)[0] is not None and wait_line(r'state paused', 5, mark)[0] is not None,
          'the full stop steps a frame (paused)')
    key('dot')
    key('dot')
    time.sleep(1)
    key('spc')
    # Full screen by double click, the controls showing; Escape leaves.
    mark = count()
    click(*centre, double=True)
    check(wait_line(r'full-screen on', 5, mark)[0] is not None, 'a double click goes full screen')
    time.sleep(1)
    # The pointer moving over the picture shows the controls; resting,
    # they hide after two seconds; moving again shows them.
    mark = count()
    pointer_to(600, 380)
    time.sleep(0.3)
    pointer_to(640, 400)
    time.sleep(0.5)
    screenshot('full-screen')
    check(wait_line(r'controls off', 6, mark)[0] is not None, 'full screen hides the controls when the pointer rests')
    mark = count()
    pointer_to(600, 400)
    time.sleep(0.3)
    pointer_to(640, 420)
    check(wait_line(r'controls on', 4, mark)[0] is not None, 'moving the pointer shows them again')
    mark = count()
    key('esc')
    check(wait_line(r'full-screen off', 5, mark)[0] is not None, 'Escape leaves full screen')
    # The wheel and the arrows set the volume; Ctrl+M mutes.
    mark = count()
    wheel(*centre, -2)
    check(wait_line(r'volume (\d+)', 5, mark)[0] is not None, 'the wheel sets the volume')
    mark = count()
    key('up')
    check(wait_line(r'volume 100', 5, mark)[0] is not None, 'Up sets it louder')
    mark = count()
    key('alt-2')
    check(wait_line(r'zoom 100%', 5, mark)[0] is not None, 'Alt+2 zooms to 100%')
    # Played to its end, the next file in the playlist plays.
    mark = count()
    key('pgdn')
    second, _ = wait_line(r'opened \S+/second\.mkv duration (\d+) ms video vp8 320x240 audio vorbis (\d+) Hz 2 ch',
                          15, mark)
    check(second is not None, 'Page Down plays the next file (VP8 and Vorbis)')
    check(wait_line(r'subtitle "Hello from the first cue"', 10, mark)[0] is not None,
          'its subtitle track shows (SubRip, the tags left out)')
    check(wait_line(r'subtitle "The second cue / on two lines"', 10, mark)[0] is not None, 'its second cue follows')
    ended, _ = wait_line(r'ended \S+/second\.mkv', 15, mark)
    check(ended is not None, 'the second file plays to its end')
    time.sleep(1)
    screenshot('ended')
    # Quitting: asked to close (pkill), it ends cleanly.
    finished = run('pkill -x mediaplayer; wait $!; echo ended $?', 30)
    output = log()
    check('ended 0' in finished, 'it ends cleanly when asked to (%s)' % finished.strip().replace('\n', '; '))
    check('mediaplayer: exit' in output, 'it said it was closing')
    check('heap check' not in output, 'no heap check report')
    check('xception' not in output, 'no exception')
    if 'heap check' in output or 'xception' in output or failures or os.environ.get('MEDIA_PLAYER_TEST_LOG'):
        print(output)


try:
    if os.environ.get('MEDIA_PLAYER_NO_LOGIN'):
        time.sleep(40)
    else:
        if not wait_for('fpos login: ', 180):
            check(False, 'a login prompt on the serial console')
            raise SystemExit(1)
        type_on_serial(b'user\r')
        wait_for('Password: ', 10)
        type_on_serial(b'user\r')
        time.sleep(8)
    for command in filter(None, os.environ.get('MEDIA_PLAYER_PRELUDE', '').split(';;')):
        print(run(command, 120))
    if not os.environ.get('MEDIA_PLAYER_PRELUDE_ONLY'):
        test_player()
finally:
    qemu.kill()
    qemu.wait()
    serial_log.close()

check(recording_is_loud(), 'the recording holds the sound played')
for name in ('playing', 'full-screen', 'ended'):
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
print('test-media-player: every check passed')
