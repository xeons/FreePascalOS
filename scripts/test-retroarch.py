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
RetroArch test: boots the system in its graphical mode (KVM, the session
of user logged in automatically) and runs RetroArch (the port
ports/emulators/retroarch) from the serial console, the display the
firmware's framebuffer alone at 2560x1600:

- A first start as on a new system: a home with no configuration, no
  content, the default drivers; still running after its first frames,
  the joypad driver started, the menu drawn.
- The same with a GPU that starts and draws nothing (Mesa's test GPU,
  FPOS_EGL_TEST_GPU_DROPS_DRAWS=1): EGL refuses it and falls back to
  llvmpipe, the software video driver chosen and the menu drawn; the gl
  driver's window shows the test core's colour bars.
- Its menus: ozone, xmb, rgui and glui each drawn on the OpenGL core
  driver (Mesa through EGL on a display server window), the screen dumped
  and checked to hold the menu (many colours where the desktop was), the
  keyboard moving through it.
- The port's test core (/usr/local/lib/retroarch/testcore_libretro.so,
  files/testcore): content loaded and its frames run on the glcore,
  gl and vulkan video drivers, its colour bars on the screen; on the
  default driver with Mesa in software, "freepascalos" (the display
  server scaling the core's frame), at the display's rate and under a
  bound of processor time a frame; its 440 Hz
  tone played through /dev/audio, recorded from the output's monitor and
  measured by soundinfo; keys (QEMU's sendkey) reaching the core both as
  joypad buttons and through its keyboard callback; a virtual Xbox 360
  controller (gamepads inject, through su as root) configured by the
  FreePascalOS joypad driver's profile, its buttons and stick reaching the
  core, the core's rumble reaching the controller as a rumble report.
- A libretro core of the system disk (ports/emulators, installed in
  /usr/local/lib/libretro): DOSBox Pure running the DOS program of
  tools/LibretroRunner/content/make-test-content.py (VGA mode 13h, all
  256 colours), its picture on the screen.
- gamepadtest, and SDL 3's and GLFW's controller drivers: sdltest
  gamepad and glfwtest gamepad (as root, through su: virtual controllers
  are root's).

Screen dumps are kept in build/<arch>/retroarch-test.

    test-retroarch.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed, or when the system disk has no
RetroArch (the ports need the C toolchain). RETROARCH_TESTS picks parts
(fresh, broken_gpu, menus, content, drivers, software, audio, keyboard, gamepad, cores,
libraries;
all by default).
"""
import importlib.util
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
work = os.path.abspath(os.path.join(build_directory, 'retroarch-test'))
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

TEST_CORE = '/usr/local/lib/retroarch/testcore_libretro.so'
LOG = '/tmp/retroarch.log'
# The software driver's frame rate and cost are measured over this long,
# RetroArch's processor time a frame (the test core's 320x240 frame taken,
# paced, events read; under KVM about 1 ms) bounded by this
SOFTWARE_SECONDS = 20
SOFTWARE_FRAME_MILLISECONDS = 6

# The display's size (the firmware takes it from the VGA device's EDID)
DISPLAY_SIZE = (2560, 1600)
# A first start's home: no retroarch.cfg yet
FRESH_HOME = '/tmp/retroarch-fresh'

failures = []


def check(condition, what):
    print(('ok   ' if condition else 'FAIL ') + what)
    sys.stdout.flush()
    if not condition:
        failures.append(what)


for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))
qemu = subprocess.Popen(
    ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'kvm', '-cpu', 'host', '-m', '3G', '-smp', '4',
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img',
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0,id=tablet',
     '-audiodev', 'none,id=sound', '-device', 'intel-hda', '-device', 'hda-duplex,audiodev=sound',
     '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
     # The firmware's framebuffer only (no display driver of the kernel's
     # takes QEMU's VGA), at a laptop's size: as on the Framework 16
     '-vga', 'none', '-device', 'VGA,xres=%d,yres=%d,vgamem_mb=64' % DISPLAY_SIZE,
     '-serial', 'pipe:serial', '-display', 'none', '-no-reboot',
     '-monitor', 'unix:monitor.sock,server,nowait'],
    cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu.log'), 'wb'))
serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
time.sleep(1)
serial_in = os.fdopen(os.open(os.path.join(work, 'serial.in'), os.O_WRONLY), 'wb', buffering=0)
received = bytearray()
monitor_connection = None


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


def monitor(command):
    global monitor_connection
    if monitor_connection is None:
        monitor_connection = socket.socket(socket.AF_UNIX)
        # A relative name: the full path may be too long for a socket's
        previous = os.getcwd()
        os.chdir(work)
        try:
            monitor_connection.connect('monitor.sock')
        finally:
            os.chdir(previous)
        time.sleep(0.3)
    monitor_connection.sendall((command + '\n').encode())
    time.sleep(0.05)


def key(name, hold=None):
    if hold is None:
        monitor('sendkey ' + name)
    else:
        monitor('sendkey %s %d' % (name, hold))
    time.sleep(0.3)


def screenshot(name):
    """The screen as (width, height, pixels): pixels a bytes of RGB."""
    path = os.path.join(work, name + '.ppm')
    monitor('screendump ' + path)
    deadline = time.time() + 10
    while time.time() < deadline:
        time.sleep(0.5)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            time.sleep(0.5)
            break
    with open(path, 'rb') as picture:
        data = picture.read()
    fields = data.split(maxsplit=4)
    width, height = int(fields[1]), int(fields[2])
    return width, height, fields[4][-width * height * 3:]


def colours_in(picture, step=4):
    """The distinct colours on a grid of every step-th pixel."""
    width, height, pixels = picture
    seen = set()
    for y in range(0, height, step):
        row = y * width * 3
        for x in range(0, width, step):
            offset = row + x * 3
            seen.add(pixels[offset:offset + 3])
    return seen


def differing_share(first, second, step=4):
    """The share of grid pixels that differ between two screens."""
    width, height, a = first
    _, _, b = second
    differing = total = 0
    for y in range(0, height, step):
        row = y * width * 3
        for x in range(0, width, step):
            offset = row + x * 3
            total += 1
            if a[offset:offset + 3] != b[offset:offset + 3]:
                differing += 1
    return differing / max(total, 1)


def colour_bars_shown(picture):
    """Whether the test core's yellow, cyan and magenta bars are on the
    screen (in blocks of several pixels, as scaled)."""
    found = {'yellow': 0, 'cyan': 0, 'magenta': 0}
    width, height, pixels = picture
    for y in range(0, height, 2):
        row = y * width * 3
        for x in range(0, width, 2):
            r, g, b = pixels[row + x * 3:row + x * 3 + 3]
            if r > 230 and g > 230 and b < 25:
                found['yellow'] += 1
            elif r < 25 and g > 230 and b > 230:
                found['cyan'] += 1
            elif r > 230 and g < 25 and b > 230:
                found['magenta'] += 1
    return all(count > 200 for count in found.values()), found


def log_text():
    return run('cat ' + LOG)


def wait_in_log(pattern, seconds=15):
    deadline = time.time() + seconds
    while time.time() < deadline:
        text = log_text()
        if re.search(pattern, text, re.MULTILINE):
            return text
        time.sleep(0.7)
    return None


def expect_in_log(pattern, what, seconds=15):
    text = wait_in_log(pattern, seconds)
    check(text is not None, '%s (/%s/)' % (what, pattern))
    return text


def write_config(path, settings):
    lines = ''.join('%s = "%s"\\n' % (name, value) for name, value in settings.items())
    run("printf '%s' > %s" % (lines, path))


def start_retroarch(settings, content=True, core=TEST_CORE, content_path='/tmp/test.fptest', environment=''):
    """Starts RetroArch with settings added to its configuration, the
    core and its content (the test core's by default) when content is
    True; environment is put before the command (NAME=value ...)."""
    base = {
        'pause_nonactive': 'false',
        'config_save_on_exit': 'false',
        'libretro_log_level': '0',
        'frontend_log_level': '0',
        'video_fullscreen': 'false',
        'video_vsync': 'true',
        'menu_show_load_content_animation': 'false',
        'input_autodetect_enable': 'true',
        'notification_show_autoconfig': 'true',
        'video_window_custom_size_enable': 'true',
        'video_windowed_position_width': '960',
        'video_windowed_position_height': '720',
        'audio_enable': 'true',
    }
    base.update(settings)
    write_config('/tmp/retroarch-test.cfg', base)
    arguments = '--verbose --appendconfig /tmp/retroarch-test.cfg'
    if content:
        arguments += ' -L %s %s' % (core, content_path)
    run('rm -f %s; %s retroarch %s > %s 2>&1 &' % (LOG, environment, arguments, LOG))


def stop_retroarch():
    run('kill $!; wait', 30)
    text = log_text()
    crashed = re.search(r'(segmentation|SIGSEGV|fault at|page fault|terminated by signal)', text, re.IGNORECASE)
    if crashed:
        print('\n'.join(text.splitlines()[-30:]))
    return text


def test_fresh():
    """A first start as the desktop's icon makes it on a new system: a
    home with no configuration, no content, every driver the default (the
    video driver "freepascalos", Mesa being in software): the menu runs
    and reads the joypad driver (the software video driver once handed
    over its input driver with none, and the menu's input read through a
    NULL joypad driver on its first frame)."""
    desktop = screenshot('fresh-desktop')
    run('rm -rf %s %s; mkdir -p %s; HOME=%s XDG_CONFIG_HOME=%s/.config retroarch --verbose > %s 2>&1 &' %
        (FRESH_HOME, LOG, FRESH_HOME, FRESH_HOME, FRESH_HOME, LOG))
    expect_in_log(r'\[FreePascalOS\] Software video: the display server scales the frames',
                  'fresh: the default video driver is "freepascalos"', 40)
    expect_in_log(r'\[Input\] Found joypad driver: "freepascalos"', 'fresh: the joypad driver started', 20)
    time.sleep(8)
    alive = run('kill -0 $! && echo RUNNING-$((40+2))')
    check('RUNNING-42' in alive, 'fresh: RetroArch still runs after its first frames')
    menu = screenshot('fresh-menu')
    check(menu[0] == DISPLAY_SIZE[0] and menu[1] == DISPLAY_SIZE[1],
          'fresh: the display is %dx%d' % DISPLAY_SIZE)
    changed = differing_share(desktop, menu)
    check(len(colours_in(menu)) > 12 and changed > 0.05,
          'fresh: the menu is drawn (%.0f%% of the screen changed)' % (changed * 100))
    text = stop_retroarch()
    check(not re.search(r'SIGSEGV|segmentation', text, re.IGNORECASE), 'fresh: no fault in the log')
    run('rm -rf ' + FRESH_HOME)


# A GPU that starts and draws nothing (Mesa's FreePascalOS EGL platform
# tries a test one before the render nodes): as on an Apollo Lake laptop
# whose Gen9 GT the kernel starts while iris drew nothing, every OpenGL
# window blank
BROKEN_GPU = 'FPOS_EGL_TEST_GPU_DROPS_DRAWS=1'
BROKEN_GPU_REFUSED = (r'MESA-EGL: warning: freepascalos: the test GPU \(FPOS_EGL_TEST_GPU_DROPS_DRAWS\) does not draw: '
                      r'a clear to 0x3399CC read back 0x123456 at \(0, 0\), the image\'s earlier contents: '
                      r'nothing was drawn; a linear image: a clear to 0x3399CC read back 0x123456 at \(0, 0\), '
                      r'the image\'s earlier contents: nothing was drawn; falling back to software')


def test_broken_gpu():
    """EGL with a GPU that starts but draws nothing: Mesa's check of each
    hardware screen (a clear read back through the swaps' map) refuses it
    and falls back to llvmpipe, so a first start picks the software video
    driver and draws its menu, and an OpenGL window (the gl driver, the
    test core) shows its picture rather than staying blank."""
    desktop = screenshot('broken-gpu-desktop')
    run('rm -rf %s %s; mkdir -p %s; HOME=%s XDG_CONFIG_HOME=%s/.config %s retroarch --verbose > %s 2>&1 &' %
        (FRESH_HOME, LOG, FRESH_HOME, FRESH_HOME, FRESH_HOME, BROKEN_GPU, LOG))
    expect_in_log(BROKEN_GPU_REFUSED, 'broken GPU: EGL refuses the GPU that does not draw', 40)
    expect_in_log(r'\[FreePascalOS\] Mesa\'s driver: swrast; video driver "freepascalos" by default',
                  'broken GPU: Mesa falls back to software, so "freepascalos" is the default video driver', 40)
    expect_in_log(r'retroarch: Mesa\'s driver swrast, video driver "freepascalos" by default',
                  'broken GPU: the choice on the standard error (the session\'s log keeps it)', 20)
    expect_in_log(r'\[FreePascalOS\] Software video: the display server scales the frames',
                  'broken GPU: the freepascalos video driver runs', 20)
    time.sleep(8)
    alive = run('kill -0 $! && echo RUNNING-$((40+2))')
    check('RUNNING-42' in alive, 'broken GPU: RetroArch still runs after its first frames')
    menu = screenshot('broken-gpu-menu')
    changed = differing_share(desktop, menu)
    check(len(colours_in(menu)) > 12 and changed > 0.05,
          'broken GPU: the menu is drawn, not a blank window (%.0f%% of the screen changed)' % (changed * 100))
    text = stop_retroarch()
    check(not re.search(r'SIGSEGV|segmentation', text or '', re.IGNORECASE), 'broken GPU: no fault in the log')
    run('rm -rf ' + FRESH_HOME)

    start_retroarch({'video_driver': 'gl', 'menu_driver': 'ozone'}, environment=BROKEN_GPU)
    expect_in_log(BROKEN_GPU_REFUSED, 'broken GPU, gl: EGL refuses the GPU that does not draw', 40)
    expect_in_log(r'\[GL\] Found GL context: "freepascalos"', 'broken GPU, gl: its context driver', 40)
    expect_in_log(r'retroarch: OpenGL through EGL on Mesa\'s swrast, \d+x\d+',
                  'broken GPU, gl: Mesa\'s driver drawing on the standard error', 20)
    expect_in_log(r'\[testcore\] frame 120', 'broken GPU, gl: the core runs frames', 40)
    time.sleep(1)
    shown, counts = colour_bars_shown(screenshot('broken-gpu-gl'))
    check(shown, 'broken GPU, gl: the colour bars are on the screen, drawn by llvmpipe (%s)' % counts)
    stop_retroarch()


def test_menus():
    desktop = screenshot('desktop')
    for driver in ('ozone', 'xmb', 'rgui', 'glui'):
        start_retroarch({'video_driver': 'glcore', 'menu_driver': driver}, content=False)
        text = expect_in_log(r'\[GLCore\] Found GL context: "freepascalos"',
                             '%s: the glcore video driver on the freepascalos context' % driver, 40)
        time.sleep(6)
        menu = screenshot('menu-' + driver)
        colours = len(colours_in(menu))
        changed = differing_share(desktop, menu)
        check(colours > 12 and changed > 0.05,
              '%s: the menu is drawn (%d colours, %.0f%% of the screen changed)' % (driver, colours, changed * 100))
        if driver == 'ozone':
            for name in ('down', 'down', 'down', 'up', 'ret'):
                key(name)
            time.sleep(2)
            moved = screenshot('menu-ozone-moved')
            check(differing_share(menu, moved) > 0.002, 'ozone: the keyboard moves through the menu')
        text = stop_retroarch()
        if text is not None:
            check(re.search(r'\[ERROR\].*(video|context|EGL)', text, re.IGNORECASE) is None,
                  '%s: no video errors in the log' % driver)


def test_content():
    start_retroarch({'video_driver': 'glcore', 'menu_driver': 'ozone'})
    expect_in_log(r'\[testcore\] content loaded: /tmp/test\.fptest, 4096 bytes, checksum [0-9a-f]{8}, rumble yes',
                  'the test core loads the content, a rumble interface offered', 40)
    expect_in_log(r'\[testcore\] frame 180', 'the core runs frames (180 of them)', 30)
    time.sleep(1)
    picture = screenshot('content-glcore')
    shown, counts = colour_bars_shown(picture)
    check(shown, 'the core\'s colour bars are on the screen (%s)' % counts)
    stop_retroarch()


def test_drivers():
    for driver, pattern in (('gl', r'\[GL\] Found GL context: "freepascalos"'),
                            ('vulkan', r'\[Vulkan\] Found vulkan context: "vk_freepascalos"')):
        start_retroarch({'video_driver': driver, 'menu_driver': 'ozone'})
        expect_in_log(pattern, '%s: its context driver' % driver, 40)
        expect_in_log(r'\[testcore\] frame 120', '%s: the core runs frames' % driver, 40)
        time.sleep(1)
        shown, counts = colour_bars_shown(screenshot('content-' + driver))
        check(shown, '%s: the colour bars are on the screen (%s)' % (driver, counts))
        stop_retroarch()


def frame_and_processor_time():
    """The test core's last logged frame and RetroArch's and the display
    server's processor time (ms), read at one moment in the guest."""
    text = run("f=$(grep -o 'testcore\\] frame [0-9]*' %s | tail -n 1 | grep -o '[0-9]*$'); "
               "echo FRAME $f; ps -e -o cputimems,comm | grep -E 'retroarch|displayserver'" % LOG)
    frame = re.search(r'FRAME (\d+)', text)
    times = {name: int(ms) for ms, name in re.findall(r'^\s*(\d+)\s+(retroarch|displayserver)\s*$', text, re.MULTILINE)}
    return (int(frame.group(1)) if frame else None), times


def test_software():
    """The default video driver with Mesa in software: "freepascalos",
    the core's frame scaled by the display server; frames at the
    display's rate and a bound on what each costs."""
    start_retroarch({'menu_driver': 'ozone'})
    expect_in_log(r'\[FreePascalOS\] Mesa\'s driver: swrast; video driver "freepascalos" by default',
                  'software: Mesa draws in software, so "freepascalos" is the default video driver', 40)
    expect_in_log(r'\[FreePascalOS\] Software video: the display server scales the frames',
                  'software: the freepascalos video driver runs', 10)
    if expect_in_log(r'\[testcore\] frame 180', 'software: the core runs frames', 40) is None:
        stop_retroarch()
        return
    shown, counts = colour_bars_shown(screenshot('content-freepascalos'))
    check(shown, 'software: the colour bars are on the screen, stretched over the window (%s)' % counts)
    first_frame, first_times = frame_and_processor_time()
    first_moment = time.time()
    time.sleep(SOFTWARE_SECONDS)
    last_frame, last_times = frame_and_processor_time()
    # Each look takes about as long over the serial console: the time
    # between their ends is the time between the guest's two readings
    seconds = time.time() - first_moment
    if first_frame is None or last_frame is None or 'retroarch' not in first_times or 'retroarch' not in last_times:
        check(False, 'software: frames and processor time read (%s %s)' % (first_frame, last_frame))
        stop_retroarch()
        return
    frames = last_frame - first_frame
    # Logged every 60 frames: up to 3 a second either way over 20 s
    rate = frames / seconds
    check(50 <= rate <= 66, 'software: frames at the display\'s rate (%.1f a second)' % rate)
    per_frame = (last_times['retroarch'] - first_times['retroarch']) / max(frames, 1)
    check(per_frame < SOFTWARE_FRAME_MILLISECONDS,
          'software: RetroArch spends %.2f ms of processor time a frame (under %d)' %
          (per_frame, SOFTWARE_FRAME_MILLISECONDS))
    if 'displayserver' in first_times and 'displayserver' in last_times:
        print('software: the display server spends %.2f ms a frame' %
              ((last_times['displayserver'] - first_times['displayserver']) / max(frames, 1)))
    stop_retroarch()


def test_audio():
    start_retroarch({'video_driver': 'glcore', 'menu_driver': 'ozone', 'audio_driver': 'freepascalos'})
    if expect_in_log(r'\[testcore\] frame 120', 'audio: the core runs', 40) is None:
        stop_retroarch()
        return
    output = run('record -d /dev/audiomonitor -r 16000 -c 1 /tmp/retroarch.wav 1; soundinfo /tmp/retroarch.wav', 60)
    check(re.search(r'/tmp/retroarch.wav: 16000 Hz, 1 channel, s16, 1.00 s, peak \d+%, 440 Hz', output) is not None,
          'the core\'s 440 Hz tone is heard on the monitor')
    if '440 Hz' not in output:
        print(output)
    stop_retroarch()


def test_keyboard():
    start_retroarch({'video_driver': 'glcore', 'menu_driver': 'ozone'})
    if expect_in_log(r'\[testcore\] frame 60', 'keyboard: the core runs', 40) is None:
        stop_retroarch()
        return
    time.sleep(1)
    # x is player 1's A, z its B, the arrows its pad (RetroArch's defaults)
    key('x', 300)
    expect_in_log(r'\[testcore\] joypad 0 button a pressed', 'X held: the core\'s joypad A pressed')
    expect_in_log(r'\[testcore\] joypad 0 button a released', 'X let go: A released')
    key('left', 300)
    expect_in_log(r'\[testcore\] joypad 0 button left pressed', 'Left: the pad\'s left')
    # Keys bound to the RetroPad do not reach the keyboard callback
    # outside game focus (RetroArch's rule): G is bound to nothing
    key('g')
    # (Num Lock, RETROKMOD_NUMLOCK 16, may be on)
    if expect_in_log(r'\[testcore\] key down code 103 character 103 modifiers (0|16)$',
                     'G through the keyboard callback (RETROK_g, the character g)') is None:
        print('\n'.join(line for line in log_text().splitlines() if '[testcore] key' in line))
    key('shift-b')
    expect_in_log(r'\[testcore\] key down code 98 character 66 modifiers (1|17)$',
                  'Shift+B: RETROK_b, the character B, the Shift modifier')
    stop_retroarch()


def test_cores():
    core = '/usr/local/lib/libretro/dosbox_pure_libretro.so'
    if 'yes' not in run('test -f %s && echo yes' % core):
        print('test-retroarch: no DOSBox Pure core on the system disk, the cores part skipped')
        return
    maker = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools', 'LibretroRunner',
                         'content', 'make-test-content.py')
    specification = importlib.util.spec_from_file_location('make_test_content', maker)
    content = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(content)
    program = content.dos_program()
    run("printf '%s' > /tmp/dos.com; ls -l /tmp/dos.com" % ''.join('\\%03o' % byte for byte in program))
    before = screenshot('core-before')
    start_retroarch({'video_driver': 'glcore', 'menu_driver': 'ozone'}, core=core, content_path='/tmp/dos.com')
    expect_in_log(r'(?i)dosbox[- ]pure', 'DOSBox Pure: the core loads', 40)
    time.sleep(12)
    picture = screenshot('core-dosbox-pure')
    colours = len(colours_in(picture))
    changed = differing_share(before, picture)
    # Half of what the 960x720 window covers changed (19% of the screen
    # at 2560x1600)
    window_share = 960 * 720 / (DISPLAY_SIZE[0] * DISPLAY_SIZE[1])
    check(colours > 150 and changed > window_share / 2,
          'DOSBox Pure: the DOS program\'s 256 colours are on the screen (%d colours, %.0f%% changed)'
          % (colours, changed * 100))
    stop_retroarch()


def run_as_root(command, output, seconds=60):
    """Runs command as root through su (root's password typed), its
    standard output and errors in the file output; that file's text."""
    start = len(received)
    type_on_serial(('su -c "%s > %s 2>&1" root; m=42; echo STEP-$m\r' % (command, output)).encode())
    if wait_for('Password: ', 10, start):
        type_on_serial(b'root\r')
    wait_for('STEP-42', seconds, start)
    return run('cat ' + output)


def test_libraries():
    # The controller device itself (coretest runs it on the test disk),
    # then SDL 3's and GLFW's controller drivers on virtual controllers
    # (the injector is root's)
    output = run_as_root('gamepadtest', '/tmp/gamepadtest.out', 60)
    passed = re.search(r'^gamepadtest: \d+ checks passed', output, re.MULTILINE) is not None
    check(passed, 'gamepadtest: /dev/gamepads with virtual pads of every protocol')
    if not passed:
        print(output)
    for program in ('sdltest', 'glfwtest'):
        output = run_as_root(program + ' gamepad', '/tmp/%s-gamepad.out' % program, 90)
        passed = re.search(r'%s: all \d+ checks passed' % program, output) is not None
        check(passed, '%s gamepad: virtual Xbox 360, DualSense and HID pads as the library\'s gamepads' % program)
        if not passed:
            print(output)


def test_gamepad():
    start_retroarch({'video_driver': 'glcore', 'menu_driver': 'ozone', 'input_joypad_driver': 'freepascalos'})
    if expect_in_log(r'\[testcore\] frame 60', 'gamepad: the core runs', 40) is None:
        stop_retroarch()
        return
    script = ['sleep 3000', 'press south', 'sleep 700', 'outputs', 'release south', 'sleep 500',
              'axis leftx 32767', 'sleep 500', 'axis leftx 0', 'sleep 500', 'press start', 'sleep 400',
              'release start', 'sleep 500', 'quit']
    run("printf '%s\\n' > /tmp/pad.txt" % '\\n'.join(script))
    pad = run_as_root('gamepads inject xbox360 < /tmp/pad.txt', '/tmp/pad.out', 30)
    check(re.search(r'slot \d+', pad) is not None, 'a virtual Xbox 360 controller connected (as root, through su)')
    expect_in_log(r'\[Autoconf\].*(FreePascalOS Gamepad|Xbox 360).*configured',
                  'RetroArch configures it with the FreePascalOS profile', 5)
    expect_in_log(r'\[testcore\] joypad 0 button b pressed', 'its south button is the core\'s B', 5)
    expect_in_log(r'\[testcore\] joypad 0 button b released', 'B released', 5)
    expect_in_log(r'\[testcore\] joypad 0 left stick x 32767', 'its left stick reaches the core', 5)
    expect_in_log(r'\[testcore\] joypad 0 button start pressed', 'Start reaches the core', 5)
    expect_in_log(r'\[testcore\] rumble on', 'the core rumbles while B is held', 5)
    check(re.search(r'^output \d+ \d+ 000800FF', pad, re.MULTILINE) is not None,
          'the rumble reaches the controller (a rumble report with the strong motor at full)')
    if 'output' not in pad:
        print(pad)
    stop_retroarch()


try:
    if not wait_for('fpos login: ', 180):
        check(False, 'a login prompt on the serial console')
        raise SystemExit(1)
    type_on_serial(b'user\r')
    wait_for('Password: ', 10)
    type_on_serial(b'user\r')
    time.sleep(8)
    if 'yes' not in run('test -x /usr/local/bin/retroarch && echo yes'):
        print('test-retroarch: no RetroArch on the system disk (the ports need the C toolchain), skipped')
        raise SystemExit(0)
    run('cd /tmp')
    # Content for the test core: 4096 bytes of a known pattern
    run("i=0; : > /tmp/test.fptest; while [ $i -lt 256 ]; do printf '0123456789abcdef' >> /tmp/test.fptest; "
        "i=$((i+1)); done; ls -l /tmp/test.fptest")
    for test in (test_fresh, test_broken_gpu, test_menus, test_content, test_drivers, test_software, test_audio, test_keyboard, test_gamepad, test_cores,
                 test_libraries):
        chosen = os.environ.get('RETROARCH_TESTS', 'all').split(',')
        if 'all' in chosen or test.__name__[5:] in chosen:
            test()
finally:
    qemu.kill()
    qemu.wait()

if failures:
    print('%d check(s) failed' % len(failures))
    sys.exit(1)
print('test-retroarch: every check passed')
