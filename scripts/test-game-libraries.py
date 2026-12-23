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
Game libraries test: boots the system in its graphical mode (KVM, the
session of user logged in automatically) and checks the ports games
build on, as LWJGL uses them, from the serial console:

- GLFW (glfwtest, ports/graphics/glfwdemos): the platform, displays and
  key names; an OpenGL 3.2 core and an OpenGL ES 3.0 context drawing a
  triangle read back, swap intervals paced and not; then a window driven
  with the keyboard (QEMU's sendkey) and the pointer (a USB tablet, and
  a USB mouse for relative motion, through QMP): keys with their scan
  codes and names, typed characters, buttons, motion, the wheel, the
  disabled cursor (the server's pointer lock) turning relative motion
  into cursor motion, the clipboard, full screen and back, an icon and a
  cursor picture, and Escape closing it.
- OpenAL Soft (altest, ports/audio/aldemos) on QEMU's HD Audio device:
  the devices; a tone played through a looping source, recorded from
  the output's monitor (/dev/audiomonitor) and measured by soundinfo; a
  tone played by the system's tone program captured through OpenAL.
- SDL 3 (sdltest, ports/devel/sdldemos), as LWJGL 3.4.3 uses it: the
  drivers, displays and audio devices; OpenGL and OpenGL ES contexts and
  SDL's renderer read back; a window driven as GLFW's is, with relative
  mouse mode in place of the disabled cursor; a tone played through an
  audio stream heard on the monitor, and the monitor recorded.
- LWJGL's native libraries (lwjgltest, ports/devel/lwjgldemos), called
  as its Java side calls them: libffi calls and closures (static
  trampolines, the system having no writable and executable pages), stb
  and tinyfd; OpenGL through LWJGL's per-thread function table; and 3.4.3's
  (Minecraft 26.3 and later): SDL 3 through LWJGL's JNI.invoke calls,
  shaderc and SPIRV-Cross, the Vulkan Memory Allocator on the Vulkan
  loader.
- The Minecraft launcher (mclauncher): its window lists the versions
  from Mojang's server (or, without a network, says why not).
- LWJGL 2 on Java 8 (lwjgl2), as Minecraft 1.12.2 and older use them:
  the openjdk8 and lwjgl2 ports' stages go on a second disk (ext4,
  mke2fs -d) with tools/OpenJdkTest/java8/Lwjgl2Check.java compiled by
  the build machine's Java 8 (the lwjgl2 port's Temurin); a Display with
  an OpenGL context drawing a frame read back and seen on the screen,
  keys and buttons through Keyboard and Mouse, and an OpenAL tone heard
  on the monitor. LEGACY_JDK, LWJGL2_STAGE and LEGACY_JAVAC name others;
  without them the check is skipped.
- LWJGL 3.2 on Java 8 (lwjgl322), as Minecraft 1.14 to 1.18 use them:
  the lwjgl322 port's natives and LWJGL 3.2.2's jars (LWJGL322_JARS, a
  folder with lwjgl, lwjgl-glfw, lwjgl-opengl and lwjgl-openal 3.2.2
  from Maven Central; default ~/Downloads/sources) on the same disk with
  Lwjgl3Check.java: a GLFW window's OpenGL 3.2 core context through
  LWJGL's function provider, a frame read back, a key through a dyncall
  closure, OpenAL's device.

Screen dumps of the GLFW window and the launcher are kept in
build/<arch>/game-libraries-test.

    test-game-libraries.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed, or when the system disk has no
glfwtest (the ports need the C toolchain).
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
work = os.path.join(build_directory, 'game-libraries-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('autologin=user\n')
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

# Java 8 and LWJGL 2 on a disk of their own, when they are built.
ports_directory = os.path.join(build_directory, 'ports')
legacy_jdk = os.environ.get('LEGACY_JDK', os.path.join(ports_directory, 'openjdk8', 'stage', 'usr', 'local', 'lib',
                                                       'jvm', 'openjdk-8'))
lwjgl2_stage = os.environ.get('LWJGL2_STAGE', os.path.join(ports_directory, 'lwjgl2', 'stage', 'usr', 'local', 'lib',
                                                           'lwjgl', '2.9.4'))
legacy_javac = os.environ.get('LEGACY_JAVAC', os.path.join(ports_directory, 'lwjgl2', 'work', 'bootjdk',
                                                           'jdk8u514-b01', 'bin', 'javac'))
lwjgl322_stage = os.environ.get('LWJGL322_STAGE', os.path.join(ports_directory, 'lwjgl322', 'stage', 'usr', 'local',
                                                               'lib', 'lwjgl', '3.2.2'))
lwjgl322_jar_folder = os.environ.get('LWJGL322_JARS', os.path.expanduser('~/Downloads/sources'))
lwjgl322_jars = [os.path.join(lwjgl322_jar_folder, 'lwjgl%s-3.2.2.jar' % part)
                 for part in ('', '-glfw', '-opengl', '-openal')]
has_lwjgl322 = os.path.isdir(lwjgl322_stage) and all(os.path.exists(jar) for jar in lwjgl322_jars)
legacy_drive = []
if all(os.path.exists(path) for path in (os.path.join(legacy_jdk, 'bin', 'java'), lwjgl2_stage, legacy_javac)):
    content = os.path.join(work, 'legacy')
    shutil.copytree(legacy_jdk, os.path.join(content, 'jdk'), symlinks=True)
    shutil.copytree(lwjgl2_stage, os.path.join(content, 'lwjgl2'), symlinks=True)
    source_directory = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    os.makedirs(os.path.join(content, 'check'))
    subprocess.run([legacy_javac, '-nowarn', '-cp', os.path.join(lwjgl2_stage, 'lwjgl.jar'), '-d',
                    os.path.join(content, 'check'),
                    os.path.join(source_directory, 'tools', 'OpenJdkTest', 'java8', 'Lwjgl2Check.java')], check=True)
    if has_lwjgl322:
        shutil.copytree(lwjgl322_stage, os.path.join(content, 'lwjgl322'), symlinks=True)
        os.makedirs(os.path.join(content, 'check3'))
        for jar in lwjgl322_jars:
            shutil.copy(jar, os.path.join(content, 'lwjgl322'))
        subprocess.run([legacy_javac, '-nowarn', '-cp', ':'.join(lwjgl322_jars), '-d', os.path.join(content, 'check3'),
                        os.path.join(source_directory, 'tools', 'OpenJdkTest', 'java8', 'Lwjgl3Check.java')],
                       check=True)
    content_mib = int(subprocess.run(['du', '-sm', content], capture_output=True, text=True).stdout.split()[0])
    subprocess.run(['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'LEGACYJAVA', '-d', content, '-E', 'root_owner=0:0',
                    os.path.join(work, 'legacy.img'), str(content_mib + content_mib // 4 + 64) + 'M'], check=True)
    shutil.rmtree(content)
    legacy_drive = ['-drive', 'if=none,id=legacy,format=raw,cache=unsafe,file=legacy.img',
                    '-device', 'virtio-blk-pci,drive=legacy']

SCREEN_WIDTH, SCREEN_HEIGHT = 1280, 800

failures = []


def check(condition, what):
    print(('ok   ' if condition else 'FAIL ') + what)
    sys.stdout.flush()
    if not condition:
        failures.append(what)


for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
qemu = subprocess.Popen(
    ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'kvm', '-cpu', 'host', '-m', '2G', '-smp', '2',
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img', *legacy_drive,
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0,id=tablet',
     '-device', 'usb-mouse,bus=xhci.0,id=mouse',
     '-audiodev', 'none,id=sound', '-device', 'intel-hda', '-device', 'hda-duplex,audiodev=sound',
     '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
     '-serial', 'pipe:serial', '-display', 'none', '-no-reboot',
     '-monitor', 'unix:monitor.sock,server,nowait', '-qmp', 'unix:control.sock,server,nowait'],
    cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu.log'), 'wb'))
serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
time.sleep(1)
serial_in = os.fdopen(os.open(os.path.join(work, 'serial.in'), os.O_WRONLY), 'wb', buffering=0)
received = bytearray()
connections = {}


def read_serial():
    while True:
        try:
            chunk = os.read(serial_out, 4096)
        except BlockingIOError:
            return
        if not chunk:
            return
        received.extend(chunk)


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
    time.sleep(0.15)


def pointer_to(x, y):
    qmp('input-send-event', {'events': [
        {'type': 'abs', 'data': {'axis': 'x', 'value': int(x * 32767 / (SCREEN_WIDTH - 1))}},
        {'type': 'abs', 'data': {'axis': 'y', 'value': int(y * 32767 / (SCREEN_HEIGHT - 1))}}]})


def pointer_by(dx, dy):
    """Relative motion, from the USB mouse."""
    qmp('input-send-event', {'events': [
        {'type': 'rel', 'data': {'axis': 'x', 'value': dx}},
        {'type': 'rel', 'data': {'axis': 'y', 'value': dy}}]})


def button(down, which='left'):
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': down, 'button': which}}]})


def click(x, y, which='left'):
    pointer_to(x, y)
    time.sleep(0.2)
    button(True, which)
    time.sleep(0.15)
    button(False, which)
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


def log_of(path):
    return run('cat ' + path)


def wait_in_log(path, pattern, seconds=10):
    """The log's lines once one matches pattern (a regular expression),
    or None."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        text = log_of(path)
        if re.search(pattern, text, re.MULTILINE):
            return text
        time.sleep(0.5)
    return None


def expect_in_log(path, pattern, what, seconds=10):
    text = wait_in_log(path, pattern, seconds)
    check(text is not None, '%s (/%s/)' % (what, pattern))
    return text


def checks_passed(output, program, what):
    passed = re.search(r'%s: all \d+ checks passed' % program, output) is not None
    check(passed, what)
    if not passed:
        print(output)


def test_glfw_contexts():
    checks_passed(run('glfwtest info', 30), 'glfwtest', 'glfwtest info: the platform, monitors and key names')
    checks_passed(run('glfwtest triangle', 60), 'glfwtest',
                  'glfwtest triangle: an OpenGL 3.2 core context draws, intervals 1 and 0 timed, resized')
    checks_passed(run('glfwtest es', 60), 'glfwtest', 'glfwtest es: an OpenGL ES 3.0 context draws')


def test_glfw_input():
    log = '/tmp/glfwinput.log'
    run('glfwtest input > %s 2>&1 &' % log)
    text = expect_in_log(log, r'^glfwtest: place ', 'glfwtest input: its window shown', 20)
    if text is None:
        return
    match = re.search(r'^glfwtest: place (-?\d+) (-?\d+) (\d+) (\d+)', text, re.MULTILINE)
    left, top, width, height = (int(value) for value in match.groups())
    middle_x, middle_y = left + width // 2, top + height // 2
    time.sleep(1)

    click(middle_x, middle_y)
    expect_in_log(log, r'^glfwtest: focus 1', 'the window has the keyboard')
    expect_in_log(log, r'^glfwtest: button 0 press mods 0x0 at %d %d' % (width // 2, height // 2),
                  'a left click at the middle, in window pixels')
    expect_in_log(log, r'^glfwtest: enter', 'the pointer entered')
    pointer_to(middle_x + 30, middle_y + 20)
    expect_in_log(log, r'^glfwtest: cursor %d %d' % (width // 2 + 30, height // 2 + 20), 'pointer motion')
    click(middle_x, middle_y, 'right')
    expect_in_log(log, r'^glfwtest: button 1 press', 'a right click is button 1')
    wheel(middle_x, middle_y, 2)
    expect_in_log(log, r'^glfwtest: scroll 0 1', 'the wheel away from the user scrolls up')

    key('a')
    expect_in_log(log, r'^glfwtest: key 65 scancode 0x1e press mods 0x0 name a', 'A: GLFW_KEY_A, scan code 0x1E, named a')
    expect_in_log(log, r'^glfwtest: char U\+0061', 'A types a')
    expect_in_log(log, r'^glfwtest: key 65 scancode 0x1e release', 'A released')
    key('shift-b')
    expect_in_log(log, r'^glfwtest: key 66 scancode 0x30 press mods 0x1', 'Shift+B with the Shift modifier')
    expect_in_log(log, r'^glfwtest: char U\+0042', 'Shift+B types B')
    key('right')
    expect_in_log(log, r'^glfwtest: key 262 scancode 0x14d press', 'Right: an extended key (E0 4D)')
    key('ctrl-x')
    expect_in_log(log, r'^glfwtest: key 88 scancode 0x2d press mods 0x2', 'Ctrl+X with the Control modifier')
    check(not re.search(r'^glfwtest: char U\+0018', log_of(log), re.MULTILINE), 'Ctrl+X types nothing')

    key('c')
    expect_in_log(log, r'^glfwtest: clipboard set', 'C puts text on the clipboard')
    key('v')
    expect_in_log(log, r'^glfwtest: clipboard "glfwtest clipboard"', 'V reads it back')

    key('i')
    expect_in_log(log, r'^glfwtest: pictures set', 'an icon picture and a cursor picture')
    screenshot('glfwtest-window')

    # The disabled cursor: the pointer locked to the window, relative
    # motion moving the cursor GLFW reports.
    key('d')
    expect_in_log(log, r'^glfwtest: cursor disabled', 'D disables the cursor')
    time.sleep(1)
    before = len(re.findall(r'^glfwtest: cursor -?\d+ -?\d+', log_of(log), re.MULTILINE))
    for _ in range(5):
        pointer_by(20, 10)
        time.sleep(0.2)
    time.sleep(1)
    moves = re.findall(r'^glfwtest: cursor (-?\d+) (-?\d+)', log_of(log), re.MULTILINE)
    check(len(moves) > before, 'relative motion moves the disabled cursor (%d reports)' % (len(moves) - before))
    key('d')
    expect_in_log(log, r'^glfwtest: cursor normal', 'D gives the pointer back')

    key('f')
    expect_in_log(log, r'^glfwtest: full screen 1280x800', 'F: full screen on the primary display')
    expect_in_log(log, r'^glfwtest: size 1280 800', 'the window takes the display\'s size')
    screenshot('glfwtest-full-screen')
    key('f')
    expect_in_log(log, r'^glfwtest: windowed', 'F again: windowed')
    expect_in_log(log, r'^glfwtest: size %d %d' % (width, height), 'back to its size')

    key('esc')
    expect_in_log(log, r'^glfwtest: closing', 'Escape closes it')
    expect_in_log(log, r'^glfwtest: ended 0', 'glfwtest input ended cleanly')
    run('wait')


def test_openal():
    output = run('altest info', 30)
    check('altest: output System Audio' in output, 'altest info: the system\'s output listed')
    check('altest: input System Audio Input' in output and '/dev/audiomonitor' in output,
          'altest info: its inputs listed, the monitor among them')
    check(re.search(r'altest: opened "System Audio" at \d+ Hz', output) is not None, 'the default device opens')
    if 'opened' not in output:
        print(output)

    output = run('record -d /dev/audiomonitor -r 16000 -c 1 /tmp/al.wav 1 & altest play 660 1.5; wait; '
                 'soundinfo /tmp/al.wav', 60)
    check(re.search(r'altest: played 660 Hz for 1.5 s, the offset advanced \d+ of 30 times, playing', output)
          is not None, 'altest play: the source played, its offset advancing')
    check(re.search(r'/tmp/al.wav: 16000 Hz, 1 channel, s16, 1.00 s, peak \d+%, 660 Hz', output) is not None,
          'what OpenAL played is heard at 660 Hz on the monitor')
    if '660 Hz' not in output:
        print(output)

    output = run('tone 900 1.5 & altest capture /dev/audiomonitor 0.5; wait', 60)
    check(re.search(r'altest: captured 8000 frames from /dev/audiomonitor, peak \d+%, about 900 Hz', output)
          is not None, 'altest capture: OpenAL records the monitor at 900 Hz')
    if 'about 900 Hz' not in output:
        print(output)

    output = run('altest move 440 1; echo status $?', 60)
    check('status 0' in output, 'altest move: a source moving across the listener')


def test_sdl_contexts():
    checks_passed(run('sdltest info', 30), 'sdltest', 'sdltest info: the drivers, displays, modes and audio devices')
    checks_passed(run('sdltest gl', 60), 'sdltest',
                  'sdltest gl: an OpenGL 3.2 core context draws, intervals 1 and 0 timed, resized')
    checks_passed(run('sdltest es', 60), 'sdltest', 'sdltest es: an OpenGL ES 3.0 context draws')
    checks_passed(run('sdltest render', 60), 'sdltest', 'sdltest render: SDL\'s renderer in the window\'s surface')
    checks_passed(run('sdltest vulkan', 90), 'sdltest',
                  'sdltest vulkan: the Vulkan loader, an instance with VK_FPOS_window_surface, a window\'s surface')


def test_sdl_input():
    log = '/tmp/sdlinput.log'
    run('sdltest input > %s 2>&1 &' % log)
    text = expect_in_log(log, r'^sdltest: place ', 'sdltest input: its window shown', 20)
    if text is None:
        return
    match = re.search(r'^sdltest: place (-?\d+) (-?\d+) (\d+) (\d+)', text, re.MULTILINE)
    left, top, width, height = (int(value) for value in match.groups())
    middle_x, middle_y = left + width // 2, top + height // 2
    time.sleep(1)

    click(middle_x, middle_y)
    expect_in_log(log, r'^sdltest: focus 1', 'the window has the keyboard')
    expect_in_log(log, r'^sdltest: button 1 down at %d %d' % (width // 2, height // 2),
                  'a left click at the middle is button 1')
    expect_in_log(log, r'^sdltest: enter', 'the pointer entered')
    pointer_to(middle_x + 30, middle_y + 20)
    expect_in_log(log, r'^sdltest: motion %d %d' % (width // 2 + 30, height // 2 + 20), 'pointer motion')
    click(middle_x, middle_y, 'right')
    expect_in_log(log, r'^sdltest: button 3 down', 'a right click is button 3')
    wheel(middle_x, middle_y, 2)
    expect_in_log(log, r'^sdltest: wheel 0 1', 'the wheel away from the user scrolls up')

    key('a')
    expect_in_log(log, r'^sdltest: key down scancode 4 \(A\) raw 0x1e mod 0x0 name A', 'A: scancode A, raw 0x1E')
    expect_in_log(log, r'^sdltest: text "a"', 'A types a')
    expect_in_log(log, r'^sdltest: key up scancode 4', 'A released')
    key('shift-b')
    expect_in_log(log, r'^sdltest: key down scancode 5 \(B\) raw 0x30 mod 0x1', 'Shift+B with left Shift')
    expect_in_log(log, r'^sdltest: text "B"', 'Shift+B types B')
    key('right')
    expect_in_log(log, r'^sdltest: key down scancode 79 \(Right\) raw 0x14d', 'Right: an extended key (E0 4D)')
    key('ctrl-x')
    expect_in_log(log, r'^sdltest: key down scancode 27 \(X\) raw 0x2d mod 0x40', 'Ctrl+X with left Control')
    check(not re.search(r'^sdltest: text "x"', log_of(log), re.MULTILINE), 'Ctrl+X types nothing')

    key('c')
    expect_in_log(log, r'^sdltest: clipboard set', 'C puts text on the clipboard')
    key('v')
    expect_in_log(log, r'^sdltest: clipboard "sdltest clipboard"', 'V reads it back')

    key('i')
    expect_in_log(log, r'^sdltest: pictures set', 'an icon and a cursor picture')
    screenshot('sdltest-window')

    # Relative mouse mode: the pointer locked to the window, relative
    # motion reported as such.
    key('r')
    expect_in_log(log, r'^sdltest: relative 1', 'R: relative mouse mode')
    time.sleep(1)
    for _ in range(5):
        pointer_by(20, 10)
        time.sleep(0.2)
    expect_in_log(log, r'^sdltest: relative motion -?[1-9]\d* -?\d+', 'relative motion while the pointer is locked')
    key('r')
    expect_in_log(log, r'^sdltest: relative 0', 'R again gives the pointer back')

    key('f')
    expect_in_log(log, r'^sdltest: full screen', 'F: full screen')
    expect_in_log(log, r'^sdltest: size %d %d' % (SCREEN_WIDTH, SCREEN_HEIGHT), 'the window takes the display\'s size')
    screenshot('sdltest-full-screen')
    key('f')
    expect_in_log(log, r'^sdltest: windowed', 'F again: windowed')
    expect_in_log(log, r'^sdltest: size %d %d' % (width, height), 'back to its size')

    key('esc')
    expect_in_log(log, r'^sdltest: closing', 'Escape closes it')
    expect_in_log(log, r'^sdltest: ended 0', 'sdltest input ended cleanly')
    run('wait')


def test_sdl_audio():
    output = run('record -d /dev/audiomonitor -r 16000 -c 1 /tmp/sdl.wav 1 & sdltest play 660 1.5; wait; '
                 'soundinfo /tmp/sdl.wav', 60)
    check('sdltest: played 660 Hz' in output, 'sdltest play: a tone through an SDL audio stream')
    check(re.search(r'/tmp/sdl.wav: 16000 Hz, 1 channel, s16, 1.00 s, peak \d+%, 660 Hz', output) is not None,
          'what SDL played is heard at 660 Hz on the monitor')
    if '660 Hz,' not in output:
        print(output)

    output = run('tone 900 1.5 & sdltest capture /dev/audiomonitor 0.5; wait', 60)
    check(re.search(r'sdltest: captured 8000 frames from /dev/audiomonitor, peak \d+%, about 900 Hz', output)
          is not None, 'sdltest capture: SDL records the monitor at 900 Hz')
    if 'about 900 Hz' not in output:
        print(output)


def test_lwjgl():
    checks_passed(run('lwjgltest core', 60), 'lwjgltest',
                  'lwjgltest core: libffi calls and closures, the dynamic linker, memory, stb and tinyfd')
    checks_passed(run('lwjgltest gl', 60), 'lwjgltest', 'lwjgltest gl: OpenGL through liblwjgl_opengl.so')
    # LWJGL 3.4.3's natives (Minecraft 26.3 and later)
    checks_passed(run('lwjgltest -v 3.4.3 core', 60), 'lwjgltest',
                  'lwjgltest -v 3.4.3 core: 3.4.3\'s liblwjgl.so on libffi 3.8, stb and tinyfd')
    checks_passed(run('lwjgltest -v 3.4.3 sdl', 60), 'lwjgltest',
                  'lwjgltest -v 3.4.3 sdl: SDL 3 through JNI.invoke, its OpenGL context drawn through LWJGL')
    checks_passed(run('lwjgltest -v 3.4.3 shaderc', 60), 'lwjgltest',
                  'lwjgltest -v 3.4.3 shaderc: GLSL to SPIR-V (shaderc) and back (SPIRV-Cross)')
    checks_passed(run('lwjgltest -v 3.4.3 vma', 90), 'lwjgltest',
                  'lwjgltest -v 3.4.3 vma: the Vulkan Memory Allocator on the Vulkan loader\'s device')


def test_launcher():
    # The Minecraft launcher's window lists the versions from Mojang's
    # server at once (no account needed for that). Without a network
    # it says why it could not, and that is all that is checked.
    run('mclauncher > /tmp/mclauncher.log 2>&1 &')
    text = wait_in_log('/tmp/mclauncher.log', r'^(versions \d+, latest release|failed: )', 90)
    check(text is not None, 'mclauncher: its window lists the versions or says why not')
    if text is not None and 'failed: ' in text:
        print('test-game-libraries: mclauncher could not list the versions (no network?): ' +
              text.strip().splitlines()[-1])
    elif text is not None:
        check(re.search(r'^versions [1-9]\d*, latest release \S+', text, re.MULTILINE) is not None,
              'mclauncher: Mojang\'s version list read over HTTPS')
    screenshot('launcher')
    run('kill $!; wait')


legacy_volume = []


def find_legacy_volume():
    """Where the Java 8 disk is mounted ('' when it is not)."""
    if legacy_volume:
        return legacy_volume[0]
    for _ in range(30):
        match = re.search(r'LEGACY-AT=(/[^\s$]+)', run('for d in /volumes/*; do if test -e $d/jdk/bin/java; '
                                                        'then echo LEGACY-AT=$d; fi; done'))
        if match:
            legacy_volume.append(match.group(1))
            break
        time.sleep(1)
    check(legacy_volume != [], 'the Java 8 disk is mounted')
    return legacy_volume[0] if legacy_volume else ''


def test_lwjgl322():
    if not legacy_drive or not has_lwjgl322:
        print('test-game-libraries: no lwjgl322 stage or LWJGL 3.2.2 jars, LWJGL 3.2 skipped')
        return
    volume = find_legacy_volume()
    if not volume:
        return
    # The natives' links to the system's GLFW and OpenAL are relative to
    # /usr/local/lib/lwjgl/3.2.2: a folder of their own in /tmp.
    run('rm -rf /tmp/lwjgl322; mkdir /tmp/lwjgl322; cp %s/lwjgl322/liblwjgl*.so /tmp/lwjgl322/; '
        'ln -s /usr/local/lib/libglfw.so.3 /tmp/lwjgl322/libglfw.so; '
        'ln -s /usr/local/lib/libopenal.so.1 /tmp/lwjgl322/libopenal.so' % volume)
    jars = ':'.join('%s/lwjgl322/%s' % (volume, os.path.basename(jar)) for jar in lwjgl322_jars)
    log = '/tmp/lwjgl3.log'
    run('%s/jdk/bin/java -Dos.name=Linux -Dorg.lwjgl.librarypath=/tmp/lwjgl322 -Dorg.lwjgl.system.allocator=system '
        '-cp %s:%s/check3 Lwjgl3Check 8 > %s 2>&1 &' % (volume, jars, volume, log))
    text = expect_in_log(log, r'^lwjgl3: (ready|done)', 'Lwjgl3Check: its window made', 60)
    if text is None or 'lwjgl3: ready' not in text:
        print(log_of(log))
        return
    check(re.search(r'^CHECK lwjgl3-window ok LWJGL 3\.2\.2', text, re.MULTILINE) is not None,
          'glfwCreateWindow through LWJGL 3.2.2 on dyncall')
    check(re.search(r'^CHECK lwjgl3-capabilities ok', text, re.MULTILINE) is not None,
          'GL.createCapabilities: OpenGL 3.2 through LWJGL 3.2\'s function provider')
    check(re.search(r'^CHECK lwjgl3-frame ok', text, re.MULTILINE) is not None, 'the cleared frame read back')
    time.sleep(1)
    key('a')
    expect_in_log(log, r'^lwjgl3: key 65 scancode', 'A through the key callback (a dyncall closure)')
    text = expect_in_log(log, r'^lwjgl3: done', 'Lwjgl3Check finished', 30)
    if text is not None:
        check(re.search(r'^CHECK lwjgl3-frames ok', text, re.MULTILINE) is not None, 'frames swapped and polled')
        check(re.search(r'^CHECK lwjgl3-openal ok', text, re.MULTILINE) is not None, 'OpenAL\'s device opened')
        if 'FAILED' in text:
            print(text)


def test_lwjgl2():
    if not legacy_drive:
        print('test-game-libraries: no openjdk8 or lwjgl2 stage (or no Java 8 javac), LWJGL 2 skipped')
        return
    volume = find_legacy_volume()
    if not volume:
        return
    log = '/tmp/lwjgl2.log'
    run('%s/jdk/bin/java -Dorg.lwjgl.librarypath=%s/lwjgl2 -cp %s/lwjgl2/lwjgl.jar:%s/check Lwjgl2Check 12 '
        '> %s 2>&1 &' % (volume, volume, volume, volume, log))
    text = expect_in_log(log, r'^(lwjgl2: ready at|lwjgl2: done)', 'Lwjgl2Check: its Display made', 60)
    if text is None or 'lwjgl2: ready at' not in text:
        print(log_of(log))
        return
    check(re.search(r'^CHECK lwjgl2-display ok platform freepascalos', text, re.MULTILINE) is not None,
          'Display.create: an OpenGL context on the freepascalos platform')
    check(re.search(r'^CHECK lwjgl2-frame ok', text, re.MULTILINE) is not None,
          'the frame read back: red with a green triangle')
    left, top = (int(value) for value in re.search(r'^lwjgl2: ready at (-?\d+) (-?\d+)', text, re.MULTILINE).groups())
    time.sleep(1)
    screenshot('lwjgl2')
    picture = open(os.path.join(work, 'lwjgl2.ppm'), 'rb').read()
    header = picture.split(b'\n', 3)
    picture_width = int(header[1].split()[0])
    pixels = header[3]

    def pixel(x, y):
        offset = (y * picture_width + x) * 3
        return tuple(pixels[offset:offset + 3])
    def near(colour, wanted):
        return all(abs(a - b) <= 32 for a, b in zip(colour, wanted))
    # Near: the screen's pixels are the composited window's.
    check(near(pixel(left + 4, top + 4), (255, 0, 0)) and near(pixel(left + 160, top + 140), (0, 255, 0)),
          'the window shows the frame on the screen (corner %s, triangle %s)' %
          (pixel(left + 4, top + 4), pixel(left + 160, top + 140)))
    click(left + 100, top + 60)
    expect_in_log(log, r'^lwjgl2: button 0 down at 100 179', 'a left click: button 0, y up from the bottom')
    expect_in_log(log, r'^lwjgl2: button 0 up', 'the button released')
    key('a')
    expect_in_log(log, r'^lwjgl2: key 30 A down char 97', 'A: KEY_A (30) with its character')
    key('ctrl_r')
    expect_in_log(log, r'^lwjgl2: key 157 RCONTROL down', 'right Control: an extended key (157)')
    key('up')
    expect_in_log(log, r'^lwjgl2: key 200 UP down', 'Up: KEY_UP (200)')
    text = expect_in_log(log, r'^lwjgl2: playing', 'OpenAL: the tone started', 30)
    if text is not None:
        output = run('record -d /dev/audiomonitor -r 16000 -c 1 /tmp/lwjgl2.wav 1; soundinfo /tmp/lwjgl2.wav', 30)
        check(re.search(r'/tmp/lwjgl2.wav: 16000 Hz, 1 channel, s16, 1.00 s, peak \d+%, 440 Hz', output) is not None,
              'what LWJGL 2\'s OpenAL played is heard at 440 Hz on the monitor')
        if '440 Hz' not in output:
            print(output)
    text = expect_in_log(log, r'^lwjgl2: done', 'Lwjgl2Check finished', 30)
    if text is not None:
        check(re.search(r'^CHECK lwjgl2-frames ok', text, re.MULTILINE) is not None, 'frames drawn and swapped')
        check(re.search(r'^CHECK lwjgl2-openal ok', text, re.MULTILINE) is not None, 'AL.create and a source played')
        if 'FAILED' in text:
            print(text)


try:
    if not wait_for('fpos login: ', 180):
        check(False, 'a login prompt on the serial console')
        raise SystemExit(1)
    type_on_serial(b'user\r')
    wait_for('Password: ', 10)
    type_on_serial(b'user\r')
    time.sleep(8)
    if 'yes' not in run('test -x /usr/local/bin/glfwtest && echo yes'):
        print('test-game-libraries: no glfwtest on the system disk (the ports need the C toolchain), skipped')
        raise SystemExit(0)
    run('cd /tmp')
    for test in (test_glfw_contexts, test_glfw_input, test_openal, test_sdl_contexts, test_sdl_input, test_sdl_audio,
                 test_lwjgl, test_launcher, test_lwjgl2, test_lwjgl322):
        chosen = os.environ.get('GAME_TESTS', 'all').split(',')
        if 'all' in chosen or test.__name__[5:] in chosen:
            test()
finally:
    qemu.kill()
    qemu.wait()

if failures:
    print('%d check(s) failed' % len(failures))
    sys.exit(1)
print('test-game-libraries: every check passed')
