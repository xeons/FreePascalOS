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
Presentation test: boots the system in text mode with root logged in on
the serial port and the standard VGA at 2560x1600 (its EDID's preferred
mode, which the firmware takes), and checks that what the display server
puts on the screen is never a picture half drawn. The server runs with
--check-presents (Server.PresentChecks): it counts and times every pass
that writes the framebuffer, and compares each surface a program shows
(a pair of surfaces, Windowing.SurfacePairs) with the copy it took when
it was shown, so a program that drew in the surface on the screen would
be reported. Shardfield plays (a frame every sixtieth of a second: the
whole field painted again each time) while its window is dragged across
the screen and back and the pointer moves over it: the window must show
many surfaces, none drawn in while shown, the server must have presented
the screen in passes (and say how long a whole screen took), and the
game must be in a screen dump. Then a burst of pointer motion for twelve
seconds: the server's statistics (Server.FrameStatistics) must say it
moved the pointer more than 30 times a second, none shown more than
100 ms after its input. Also prints displaybench's frames a
second at 2560x1600 (the cost of presenting a whole frame there).

    test-presentation.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.join(build_directory, 'presentation-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('test-exit mode=text autologin=root\n')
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

monitor_path = os.path.relpath(os.path.join(work, 'monitor.sock'))
control_path = os.path.relpath(os.path.join(work, 'control.sock'))
screen_path = os.path.abspath(os.path.join(work, 'screen.ppm'))
serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

width, height = 2560, 1600
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if os.environ.get('ACCEL') == 'kvm' else ['-cpu', 'max']),
    '-m', '1G', '-smp', os.environ.get('PROCESSORS', '4'),
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
    # The firmware's picture at 2560x1600, as on a laptop with a large
    # screen and no driver for its graphics (the firmware's framebuffer).
    '-vga', 'none', '-device', 'VGA,vgamem_mb=64,edid=on,xres=%d,yres=%d' % (width, height),
    '-device', 'qemu-xhci,id=xhci', '-device', 'usb-kbd,bus=xhci.0', '-device', 'usb-tablet,bus=xhci.0',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none', '-no-reboot',
    '-monitor', 'unix:' + monitor_path + ',server,nowait',
    '-qmp', 'unix:' + control_path + ',server,nowait'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)


def open_serial_input():
    deadline = time.time() + 60
    while time.time() < deadline:
        if qemu.poll() is not None:
            break
        try:
            descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(descriptor, True)
            return os.fdopen(descriptor, 'wb', buffering=0)
        except OSError:
            time.sleep(0.1)
    print('PRESENTATION TEST FAILED: QEMU did not start (errors in ' + os.path.join(work, 'qemu-errors.log') + ')')
    qemu.kill()
    sys.exit(1)


serial_in = open_serial_input()
received = bytearray()


def collect(seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
    return False


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.02)
    except BrokenPipeError:
        pass


def finish(checks):
    try:
        qemu.kill()
        qemu.wait(timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        pass
    collect(0.2)
    with open(serial_log, 'wb') as log:
        log.write(received)
    failed = False
    for name, passed in checks:
        print(('[presentation] pass: ' if passed else '[presentation] FAIL: ') + name)
        failed = failed or not passed
    if failed:
        print('PRESENTATION TEST FAILED (serial log in ' + serial_log + ')')
        sys.exit(1)
    print('PRESENTATION TEST PASSED')
    sys.exit(0)


checks = []
if not wait_for('fpos:/$ ', 120):
    checks.append(('the shell started', False))
    finish(checks)

monitor = socket.socket(socket.AF_UNIX)
control = socket.socket(socket.AF_UNIX)
for attempt in range(50):
    try:
        monitor.connect(monitor_path)
        control.connect(control_path)
        break
    except OSError:
        time.sleep(0.1)
control.settimeout(2)
try:
    control.recv(65536)
    control.sendall(b'{"execute": "qmp_capabilities"}\n')
    control.recv(65536)
except OSError:
    pass


def send_input(events):
    try:
        control.sendall(json.dumps({'execute': 'input-send-event', 'arguments': {'events': events}}).encode() + b'\n')
        control.recv(65536)
    except OSError:
        pass


def point_at(x, y):
    # The tablet at screen pixel (x, y): QEMU's range is 0-32767.
    send_input([{'type': 'abs', 'data': {'axis': 'x', 'value': x * 32767 // (width - 1)}},
                {'type': 'abs', 'data': {'axis': 'y', 'value': y * 32767 // (height - 1)}}])
    time.sleep(0.03)


def press_button(down):
    send_input([{'type': 'btn', 'data': {'down': down, 'button': 'left'}}])
    time.sleep(0.1)


def press_key(name):
    send_input([{'type': 'key', 'data': {'down': True, 'key': {'type': 'qcode', 'data': name}}}])
    send_input([{'type': 'key', 'data': {'down': False, 'key': {'type': 'qcode', 'data': name}}}])


def drag(from_x, from_y, to_x, to_y, steps=40):
    point_at(from_x, from_y)
    time.sleep(0.2)
    press_button(True)
    for step in range(1, steps + 1):
        point_at(from_x + (to_x - from_x) * step // steps, from_y + (to_y - from_y) * step // steps)
    press_button(False)
    time.sleep(0.5)


def take_screen():
    try:
        os.remove(screen_path)
    except OSError:
        pass
    try:
        monitor.sendall(('screendump ' + screen_path + '\n').encode())
    except OSError:
        pass
    time.sleep(1.5)
    try:
        data = open(screen_path, 'rb').read()
        header = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', data)
        dump_width, dump_height = int(header.group(1)), int(header.group(2))
        start = header.end()
    except (OSError, AttributeError):
        return None

    def pixel(x, y):
        if not (0 <= x < dump_width and 0 <= y < dump_height):
            return ''
        offset = start + (y * dump_width + x) * 3
        return data[offset:offset + 3].hex()
    pixel.size = (dump_width, dump_height)
    return pixel


# The cost of putting a whole frame on this screen, as the server does it.
start = len(received)
type_on_serial(b'displaybench -s 2; m=DONE; echo BENCH $m\r')
benched = wait_for('BENCH DONE', 60, start)
bench = re.search(rb'full screen: (\d+) frames in (\d+) ms', bytes(received[start:]))
if bench:
    print('[presentation] displaybench at %dx%d: %.2f ms a full frame' %
          (width, height, int(bench.group(2)) / max(1, int(bench.group(1)))))
checks.append(('displaybench presents whole frames at 2560x1600', benched and bench is not None))

start = len(received)
type_on_serial(b'displayserver --check-presents --statistics &\r')
ready = wait_for('displayserver: ready (%dx%d' % (width, height), 30, start)
checks.append(('the display server started at 2560x1600', ready))

# Shardfield, its game started (F2); dragged by its title bar while it
# plays, and the pointer moved over it.
type_on_serial(b'shardfield > /tmp/shardfield.log 2>&1 &\r')
collect(6)
press_key('f2')
collect(4)
drag(400, 34, 1400, 700)
drag(1400, 700, 400, 34)
for step in range(60):
    point_at(400 + (step % 20) * 15, 400 + (step % 7) * 10)
collect(4)
screen = take_screen()
collect(2)

reports = re.findall(rb'presents: (\d+) passes, (\d+) pixels; full screen: (\d+) at (\d+)-(\d+) us; '
                     rb'surfaces shown: (\d+), drawn in while shown: (\d+)', bytes(received))
last = [int(value) for value in reports[-1]] if reports else None
if last:
    print('[presentation] %d passes, %d pixels; whole screen presented %d times in %d to %d us; '
          '%d surfaces shown, %d drawn in while shown' % tuple(last))
checks.append(('the server presented the screen in passes, a whole screen timed',
               last is not None and last[0] > 100 and last[2] >= 1 and last[4] > 0))
checks.append(('Shardfield showed its frames as surfaces of a pair', last is not None and last[5] > 100))
checks.append(('no surface was drawn in while it was shown',
               last is not None and last[6] == 0 and b'drew in the surface shown' not in received))
# The field is dark navy: the window's middle is mostly dark, while the
# desktop beside it is its light blue (the console's black would not do).
dark = 0
desktop_shown = False
if screen:
    desktop = screen(2200, 1300)
    desktop_shown = desktop != '' and int(desktop[4:6], 16) >= 0x80
    for x in range(200, 900, 25):
        for y in range(150, 650, 25):
            colour = screen(x, y)
            if colour and int(colour[4:6], 16) < 0x60 and int(colour[0:2], 16) < 0x40:
                dark += 1
checks.append(('the game is on the screen', screen is not None and screen.size == (width, height) and dark > 50 and
               desktop_shown))

# A burst of pointer motion over the playing game, for longer than the
# server's statistics window (Server.FrameStatistics, ten seconds): the
# pointer must follow promptly, many moves a second, each on the screen
# soon after its input.
burst_start = len(received)
burst_end = time.time() + 12
step = 0
while time.time() < burst_end:
    send_input([{'type': 'abs', 'data': {'axis': 'x', 'value': (300 + (step * 7) % 1600) * 32767 // (width - 1)}},
                {'type': 'abs', 'data': {'axis': 'y', 'value': (300 + (step * 3) % 900) * 32767 // (height - 1)}}])
    step += 1
    time.sleep(0.005)
collect(3)
pointer_lines = re.findall(rb'displayserver: pointer (\d+) s: (\d+) touchpad frames/s, (\d+) mouse motions/s, '
                           rb'(\d+) moves/s; input to screen (\d+) ms last, (\d+) ms worst', bytes(received[burst_start:]))
frame_lines = re.findall(rb'displayserver: (\d+) s: (\d+) frames/s, compose (\d+) us average, present (\d+) us average, '
                         rb'(\d+) us slowest, '
                         rb'(\d+) pixels a frame; loop (\d+)% waiting, longest turn (\d+) ms', bytes(received))
busiest = max(pointer_lines, key=lambda line: int(line[3])) if pointer_lines else None
if busiest:
    print('[presentation] pointer burst: %d inputs sent; %s mouse motions/s, %s moves/s, input to screen %s ms worst' %
          (step, busiest[2].decode(), busiest[3].decode(), busiest[5].decode()))
for line in frame_lines[-2:]:
    print('[presentation] server: %s frames/s, compose %s us average, present %s us average, %s us slowest, '
          '%s pixels a frame, '
          '%s%% waiting, longest turn %s ms' % tuple(value.decode() for value in line[1:]))
checks.append(('the server says how it keeps up every ten seconds (frames, presents, the loop)', len(frame_lines) > 0))
checks.append(('a burst of pointer motion is presented promptly (over 30 moves a second, none shown more than '
               '100 ms after its input)', busiest is not None and int(busiest[3]) > 30 and int(busiest[5]) <= 100 and
               b'the pointer was shown' not in received[burst_start:]))

type_on_serial(b'kill %2; kill %1; wait; m=DONE; echo ENDED $m\r')
checks.append(('the display server ended', wait_for('ENDED DONE', 15)))
finish(checks)
