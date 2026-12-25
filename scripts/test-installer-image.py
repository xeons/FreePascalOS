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

r"""
Installer image test (make installer-image-test): boots the installer
image (make installer-image) as a USB disk on QEMU's xHCI controller,
with an internal disk (virtio, an ext4 volume labelled INTERNAL) beside
it, twice:

  * graphical (the image's own options, live autologin=live): the live
    volume gets its memory overlay, the internal disk is not mounted, the
    live user is logged in by itself, the desktop starts
    /bin/liveinstaller (Desktop/StartupPrograms), which starts the
    installer (installer --live: its welcome page shows); a file
    written on the live system reads back; the package cache and the
    boot files are there;
  * text mode, from a copy of the image whose options.txt adds
    mode=text and firstboot (and without the boot menu): the console's
    liveinstaller --console starts setup, which the test ends with
    Ctrl+D at its first question (nothing is changed), then login runs
    the first-boot setup (Sys.FirstBoot, setup --first-boot: the kernel
    option stands for the marker of a preinstalled image), which asks
    its questions and sets the system up (a user, the time zone,
    keyboard layouts, the computer's name), then the live user's
    shell.

After each, the image and the internal disk must be byte for byte what
they were - the live system writes to memory only - but for the image's
EFI system partition, which keeps the boot logs
(\FreePascalOS\logs\boot-N.log: one a boot, holding the kernel's log,
and user-N.log beside it, what the log service kept: the services' lines,
the display server's among them) and must still be a sound FAT volume.

  * installing, from a text-mode copy of the image with an empty disk
    (no internal one): setup ended at its first question again, the
    live user runs liveinstaller --text --answers FILE (setup --live -a
    FILE -y as root): a guided installation with a user, a root
    password, keyboard layouts and a package from the image's offline
    repository. Then the installed disk boots alone: the user logs in
    and nothing of the live session is left (/etc/live-image,
    /var/cache/installer, the live user, the console's and the
    desktop's installer, live in the boot options).

    test-installer-image.py <installer-image>

Exits with 0 when every check passed.
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time

installer_image = sys.argv[1]
build_directory = os.path.dirname(installer_image)
work = os.path.join(build_directory, 'installer-image-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
stick = os.path.join(work, 'stick.img')
internal = os.path.join(work, 'internal.img')
subprocess.run(['cp', '--sparse=always', installer_image, stick], check=True)
with open(internal, 'wb') as disk:
    disk.truncate(64 * 1024 * 1024)
subprocess.run(['mke2fs', '-q', '-t', 'ext4', '-L', 'INTERNAL', internal], check=True)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate


def first_partition(path):
    """The first GPT partition's byte range: (start, end)."""
    with open(path, 'rb') as image:
        image.seek(512)
        header = image.read(92)
        entries_lba = int.from_bytes(header[72:80], 'little')
        image.seek(entries_lba * 512)
        entry = image.read(128)
    first = int.from_bytes(entry[32:40], 'little')
    last = int.from_bytes(entry[40:48], 'little')
    return first * 512, (last + 1) * 512


def digest(path, skipped=None):
    """The image's SHA-256, the bytes in skipped (start, end) left out."""
    hasher = hashlib.sha256()
    with open(path, 'rb') as image:
        offset = 0
        for block in iter(lambda: image.read(1 << 20), b''):
            if skipped is not None:
                start, end = skipped
                low = max(0, min(len(block), start - offset))
                high = max(0, min(len(block), end - offset))
                block = block[:low] + block[high:]
            offset += 1 << 20
            hasher.update(block)
    return hasher.hexdigest()


def boot_logs(path):
    """The boot and user logs on the image's EFI system partition: name to
    text."""
    esp = path + '@@1M'
    listing = subprocess.run(['mdir', '-b', '-i', esp, '::/FreePascalOS/logs'],
                             capture_output=True, text=True).stdout
    logs = {}
    for line in listing.split():
        name = line.rsplit('/', 1)[-1]
        if name.lower().startswith(('boot-', 'user-')) and name.lower().endswith('.log'):
            logs[name.lower()] = subprocess.run(['mtype', '-i', esp, '::/FreePascalOS/logs/' + name],
                                                capture_output=True).stdout
    return logs


def esp_is_sound(path):
    """fsck.fat finds nothing to mend on the image's EFI system partition
    but FAT32's free cluster count, a hint the boot log (which may stop
    at any moment: that is what it is for) does not keep."""
    start, end = first_partition(path)
    copy = os.path.join(work, 'esp-check.img')
    with open(path, 'rb') as image, open(copy, 'wb') as out:
        image.seek(start)
        out.write(image.read(end - start))
    result = subprocess.run(['fsck.fat', '-n', copy], capture_output=True, text=True)
    os.remove(copy)
    if result.returncode == 0:
        return True
    findings = [line for line in result.stdout.splitlines()
                if line and not line.startswith(('fsck.fat', 'Leaving filesystem', copy))
                and line.strip() != 'Auto-correcting.']
    return all(line.startswith('Free cluster summary wrong') for line in findings)


# The text boot's stick: the same image, mode=text added, no menu.
text_stick = os.path.join(work, 'text-stick.img')
subprocess.run(['cp', '--sparse=always', installer_image, text_stick], check=True)
text_options = os.path.join(work, 'options.txt')
with open(text_options, 'w') as options:
    options.write('live autologin=live mode=text firstboot\n')
esp_in_image = text_stick + '@@1M'
subprocess.run(['mcopy', '-o', '-i', esp_in_image, text_options, '::/FreePascalOS/options.txt'], check=True)
subprocess.run(['mdel', '-i', esp_in_image, '::/FreePascalOS/menu.txt'], check=True)

esp_range = first_partition(stick)
stick_before = digest(stick, esp_range)
text_stick_before = digest(text_stick, esp_range)
internal_before = digest(internal)
checks = []
# Under QEMU's emulator (no ACCEL=kvm) everything takes longer.
slowness = 1 if os.environ.get('ACCEL') == 'kvm' else 4
# TEST_SLOWNESS scales every wait further (CI's hosted runners are
# several times slower than a workstation).
slowness *= float(os.environ.get('TEST_SLOWNESS', '1'))


class Machine:
    """One boot of the stick, its serial line through a FIFO pair."""

    def __init__(self, name, image, disk=internal, image_is_stick=True):
        self.name = name
        self.folder = os.path.join(work, name)
        os.makedirs(self.folder)
        self.received = bytearray()
        shutil.copy(firmware_variables, os.path.join(self.folder, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.folder, 'serial' + suffix))
        kvm = os.environ.get('ACCEL') == 'kvm'
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35',
            *(['-accel', 'kvm', '-cpu', 'host'] if kvm else ['-cpu', 'max']),
            '-m', '1G', '-smp', '2',
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.folder, 'vars.fd'),
            '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
            *(['-drive', 'if=none,id=stick,format=raw,file=' + image,
               '-device', 'usb-storage,bus=xhci.0,drive=stick,bootindex=0'] if image_is_stick else []),
            '-drive', 'if=none,id=internal,format=raw,file=' + disk,
            '-device', 'virtio-blk-pci,drive=internal',
            '-serial', 'pipe:' + os.path.join(self.folder, 'serial'),
            '-monitor', 'unix:' + os.path.relpath(os.path.join(self.folder, 'monitor.sock')) + ',server,nowait',
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.folder, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.folder, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = self.open_input()

    def open_input(self):
        deadline = time.time() + 60
        while time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.folder, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                return os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        print('INSTALLER IMAGE TEST FAILED: QEMU did not start (' + os.path.join(self.folder, 'qemu-errors.log') + ')')
        sys.exit(1)

    def collect(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, seconds, start=0):
        deadline = time.time() + seconds * slowness
        while time.time() < deadline:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return False

    def settle(self, quiet_seconds, most_seconds):
        """Waits until the serial line has been quiet for quiet_seconds
        (the services' start messages are over), at most most_seconds."""
        deadline = time.time() + most_seconds
        while time.time() < deadline:
            before = len(self.received)
            self.collect(quiet_seconds)
            if len(self.received) == before:
                return

    def type(self, text):
        try:
            for byte in text.encode():
                self.serial_in.write(bytes([byte]))
                time.sleep(0.02)
        except BrokenPipeError:
            self.finish()
            print('INSTALLER IMAGE TEST FAILED: QEMU ended during the ' + self.name + ' boot')
            sys.exit(1)

    def run(self, command, expected, seconds=20):
        start = len(self.received)
        self.type(command + '\r')
        return self.wait_for(expected, seconds, start)

    def output_of(self, command, marker, seconds=20):
        start = len(self.received)
        # The marker is put together when it is printed, so the echo of
        # what was typed (redrawn when kernel lines land in it) does not
        # match it.
        self.type(command + '; d=DONE; echo ' + marker + ' $d\r')
        self.wait_for(marker + ' DONE', seconds, start)
        return bytes(self.received[start:])

    def finish(self):
        with open(os.path.join(self.folder, 'serial.log'), 'wb') as log:
            log.write(self.received)
        try:
            self.type('poweroff\r')
        except SystemExit:
            pass
        try:
            self.qemu.wait(timeout=60)
        except subprocess.TimeoutExpired:
            self.qemu.kill()
            self.qemu.wait()


# The system's version names the modules' directory (/lib/modules/VERSION).
SYSTEM_VERSION = re.search(r"SystemVersionText = '([^']+)'",
                           open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'shared',
                                             'SystemVersion.pas')).read()).group(1)


def check(name, passed):
    checks.append((name, passed))


def end_setup(machine):
    """Ends the setup liveinstaller --console started: Ctrl+D at its
    first question. True when it ended changing nothing."""
    if not machine.wait_for('Language [en]: ', 60):
        return False
    machine.settle(0.5, 10)
    start = len(machine.received)
    machine.type('\x04')
    return machine.wait_for('/bin/setup ended with status 1', 30, start) and \
        b'the input ended before the questions did; nothing was changed' in machine.received[start:]


# --- The graphical boot ---------------------------------------------------------

machine = Machine('graphical', stick)
booted = machine.wait_for('fpos login: ', 150)
check('graphical: the live system boots from the USB disk', booted)
log = bytes(machine.received)
check('the live medium writes to memory', b'the live medium; its writes go to memory' in log)
check('the internal disk is not mounted', b'not mounted (a live system leaves the machine' in log and
      b'"INTERNAL"' not in log)
if booted:
    machine.type('live\r')
    logged_in = machine.wait_for('live$ ', 20)
    check('the serial console logs the live user in (no password)', logged_in)
    session = b''
    deadline = time.time() + 60
    while time.time() < deadline:
        session = machine.output_of('cat /var/log/session.log', 'SESSION')
        if b'liveinstaller: ' in session:
            break
        time.sleep(3)
    check('the live user is logged in by itself', b'logging live in automatically' in session and
          b'login window shown' not in session)
    check('the desktop starts the installer (Desktop/StartupPrograms)', b'startup /bin/liveinstaller' in session)
    check('liveinstaller starts the installer as root', b'liveinstaller: starting /app/installer/installer --live'
          in session)
    welcome = session
    deadline = time.time() + 30 * slowness
    while b'\npage language' not in welcome and time.time() < deadline:
        time.sleep(2)
        welcome = machine.output_of('cat /var/log/session.log', 'WELCOME')
    check('the installer shows its welcome page', b'\npage language' in welcome)
    volumes = machine.output_of('volumes', 'VOLUMES')
    check('the system volume is the live one (FPOSLIVE), the internal disk not among the volumes',
          re.search(rb'FPOSLIVE +ext4 .* system', volumes) is not None and b'INTERNAL' not in volumes)
    check('a file written on the live system reads back',
          b'written in memory' in machine.output_of('w=memory; echo written in $w > /home/live/note.txt; '
                                                    'sync; cat /home/live/note.txt', 'NOTE'))
    check('the package cache and its index are there',
          b'INDEX' in machine.output_of('ls /var/cache/installer/packages', 'PACKAGES') or
          b'.pkg.tar.zst' in machine.output_of('ls /var/cache/installer/packages', 'PACKAGES2'))
    check('the boot files for the installed system are there',
          b'kernel.elf' in machine.output_of('ls /var/cache/installer/esp/FreePascalOS', 'ESP'))
    check('with the boot set (the boot-set file and its modules)',
          b'boot-set' in machine.output_of('ls /var/cache/installer/esp/FreePascalOS/boot', 'BOOTSET') and
          b'module ahci' in machine.output_of('cat /var/cache/installer/esp/FreePascalOS/boot/boot-set', 'SETFILE'))
    check('the image says its version', machine.run('cat /etc/live-image', '.'))
    check('the live system has the kernel\'s modules (/lib/modules/VERSION/modules.index) and read the index',
          b'modules.index' in machine.output_of('ls /lib/modules/%s' % SYSTEM_VERSION, 'MODULES') and
          re.search(rb'\[modules\] index: [1-9]\d* modules', machine.received) is not None)
machine.finish()

# --- The text boot ---------------------------------------------------------------

machine = Machine('text', text_stick)
text_booted = machine.wait_for('This is FreePascalOS running from the installer image', 150)
check('text mode: the console says it is the live system', text_booted)
# The offer comes two lines after the banner: wait for it rather than
# reading what has arrived the moment the banner did.
check('text mode: setup is offered', machine.wait_for('Starting setup, the text installer', 30))
check('text mode: Ctrl+D ends setup and nothing is changed', end_setup(machine))
answers = [('Language [en]: ', ''), ('Region (a country code', 'DE'), ('Time zone [Europe/Berlin]: ', ''),
           ('Keyboard layouts', 'de,us'), ('Your full name: ', 'Anna Example'), ('Your user name', 'anna'),
           ('An administrator', ''), ('Password for anna: ', 'secret'), ('Again: ', 'secret'),
           ('Give root a password', ''), ('Computer name [fpos]: ', 'livebox'), ('Network [dhcp]: ', ''),
           ('Set the system up so', '')]
asked = True
# Each question is looked for in what came after the answer before it
# (the first anywhere after setup ended).
asked_from = machine.received.rfind(b'nothing was changed')
for question, answer in answers:
    if not machine.wait_for(question, 60, asked_from):
        asked = False
        break
    machine.settle(0.5, 10)
    asked_from = len(machine.received)
    machine.type(answer + '\r')
check('first boot: the questions are asked on the console', asked)
check('first boot: the system is set up', machine.wait_for('setup: done: the system is set up', 30))
check('text mode: then the live user\'s shell', machine.wait_for('live$ ', 60) and
      machine.run('id -un', '\nlive'))
check('first boot: the user is there, an administrator', b'wheel' in machine.output_of('id anna', 'USER'))
check('first boot: the computer name', b'\nlivebox' in machine.output_of('hostname', 'HOST'))
check('first boot: the time zone', b'Europe/Berlin' in machine.output_of('timezone', 'ZONE'))
check('first boot: the keyboard layouts', b'layout de, layouts de,us' in machine.output_of('keyboard', 'KEYS'))
# The minecraft flavour (IMAGE_FLAVOR=minecraft) carries Java 25 and 8:
# both run on the live system, and the launcher finds both.
if b'JAVA8-HERE' in machine.output_of('test -x /usr/local/lib/jvm/openjdk-8/bin/java && h=HERE; echo JAVA8-$h', 'JDK8'):
    check('minecraft flavour: java -version is Java 25',
          re.search(rb'version "25', machine.output_of('java -version 2>&1', 'JAVA', seconds=90)) is not None)
    check('minecraft flavour: java8 -version is Java 8',
          b'version "1.8.0_' in machine.output_of('java8 -version 2>&1', 'JAVA8', seconds=90))
    runtimes = machine.output_of('mclauncher --runtimes', 'RUNTIMES', seconds=30)
    check('minecraft flavour: the launcher finds Java 8 and Java 25',
          re.search(rb'runtime Java 8 1\.8\.0_\d+ /usr/local/lib/jvm/openjdk-8', runtimes) is not None and
          re.search(rb'runtime Java 25 25\.\S+ /usr/local/lib/jvm/openjdk-25', runtimes) is not None)
    check('minecraft flavour: LWJGL 2 and 3.2 are there', b'LWJGL-BOTH' in machine.output_of(
        'test -f /usr/local/lib/lwjgl/2.9.4/lwjgl.jar && test -f /usr/local/lib/lwjgl/3.2.2/liblwjgl.so && '
        'b=BOTH; echo LWJGL-$b', 'LWJGL'))
machine.finish()

# --- Installing from the image ----------------------------------------------------

MARKER = 'INSTALLERIMAGETARGET'
USER_PASSWORD = 'tester-secret'
ROOT_PASSWORD = 'root-secret'
install_stick = os.path.join(work, 'install-stick.img')
subprocess.run(['cp', '--sparse=always', installer_image, install_stick], check=True)
with open(text_options, 'w') as options:
    options.write('live autologin=live mode=text\n')
esp_in_install_stick = install_stick + '@@1M'
subprocess.run(['mcopy', '-o', '-i', esp_in_install_stick, text_options, '::/FreePascalOS/options.txt'], check=True)
subprocess.run(['mdel', '-i', esp_in_install_stick, '::/FreePascalOS/menu.txt'], check=True)
target = os.path.join(work, 'target.img')
with open(target, 'wb') as disk:
    disk.write(MARKER.encode())
# 3 GiB, or room for a larger image's system (a flavour's) and more.
os.truncate(target, max(3 * 1024 * 1024 * 1024, 2 * os.path.getsize(installer_image)))

machine = Machine('install', install_stick, disk=target)
check('install: the live system boots with the empty disk', machine.wait_for(
    'This is FreePascalOS running from the installer image', 150))
check('install: Ctrl+D ends the setup it offers', end_setup(machine))
installed = False
if machine.wait_for('live$ ', 60):
    devices = machine.output_of('ls /dev', 'DEVICES').decode(errors='replace')
    # The empty disk is the one without partitions (the stick has two).
    disks = [name for name in sorted(set(re.findall(r'\b(disk\d+)\b', devices)))
             if name + 'p1' not in devices]
    check('install: the empty disk is the one disk without partitions', len(disks) == 1)
    disk_name = disks[0] if disks else 'disk0'
    machine.run('rm -f /tmp/answers.txt', 'live$ ')
    for line in ('disk = ' + disk_name, 'partitioning = guided', 'language = de', 'region = DE',
                 'timezone = Europe/Berlin', 'keyboard = de,us', 'hostname = installed-live', 'user = tester',
                 'user-full-name = Test User', 'user-password = ' + USER_PASSWORD, 'user-administrator = yes',
                 'user-autologin = no', 'root-password = ' + ROOT_PASSWORD, 'packages = hello',
                 'kernel-options = mode=text', 'log = /tmp/setup.log'):
        machine.run("echo '%s' >> /tmp/answers.txt" % line, 'live$ ')
    started = time.time()
    finished = machine.output_of('liveinstaller --text --answers /tmp/answers.txt', 'INSTALL', seconds=900)
    print('install: setup took %.0f s' % (time.time() - started), flush=True)
    installed = b'setup: the system is installed on ' + disk_name.encode() in finished
    check('install: liveinstaller --text --answers installs the system', installed)
    check('install: the packages come from the image\'s offline repository',
          b'offline repository' in finished and b'hello' in finished)
    if not installed:
        print(finished.decode(errors='replace')[-3000:])
machine.finish()

if installed:
    machine = Machine('installed', None, disk=target, image_is_stick=False)
    booted = machine.wait_for('fpos login: ', 240)
    check('installed: the installed disk boots alone', booted)
    if booted:
        machine.type('tester\r')
        machine.wait_for('Password: ', 30)
        machine.type(USER_PASSWORD + '\r')
        check('installed: tester logs in', machine.wait_for('$ ', 30) and machine.run('id -un', '\ntester'))
        leftovers = machine.output_of('for p in /etc/live-image /var/cache/installer /home/live; do '
                                      'test -e $p && echo "left $p"; done; cat /etc/passwd /etc/group', 'LEFT')
        check('installed: nothing of the live session is left (files, the live user)',
              b'left /' not in leftovers and b'live:x:' not in leftovers and b',live' not in leftovers and
              b'tester:x:' in leftovers)
        console = machine.output_of('cat /etc/services/console.service', 'CONSOLE')
        check('installed: the console runs login, not liveinstaller',
              b'/bin/login' in console and b'liveinstaller' not in console)
        desktop = machine.output_of('cat /etc/settings/Desktop.settings', 'DESKTOP')
        check('installed: the desktop starts no installer', b'liveinstaller' not in desktop)
        options = machine.output_of('cat /volumes/%sp1/FreePascalOS/options.txt' % disk_name, 'OPTIONS')
        check('installed: the boot options are its own (rootpartition=, no live)',
              b'rootpartition=' in options and re.search(rb'\blive\b', options.split(b'\n', 1)[-1]) is None)
        check('installed: the keyboard layouts are the answer', b'layout de, layouts de,us' in
              machine.output_of('keyboard', 'KEYS'))
        check('installed: the host name is the answer', b'installed-live' in machine.output_of('hostname', 'HOST'))
        check('installed: the package is installed', b'hello' in machine.output_of('pkg list -q', 'PKG'))
        check('installed: the kernel\'s modules are installed and their index read',
              b'modules.index' in machine.output_of('ls /lib/modules/%s' % SYSTEM_VERSION, 'MODULES') and
              re.search(rb'\[modules\] index: [1-9]\d* modules', machine.received) is not None)
        check('installed: the system volume is the installed ext4 partition',
              re.search(rb'FPOSROOT\s+ext4.*\ssystem', machine.output_of('volumes', 'VOLUMES')) is not None)
        machine.type('su -c poweroff\r')
        if machine.wait_for('assword', 30, len(machine.received) - 200):
            machine.type(ROOT_PASSWORD + '\r')
    try:
        machine.qemu.wait(timeout=90)
    except subprocess.TimeoutExpired:
        machine.finish()
    else:
        with open(os.path.join(machine.folder, 'serial.log'), 'wb') as log:
            log.write(machine.received)

check('the installer image is unchanged but for its EFI system partition (the live system wrote to memory only)',
      digest(stick, esp_range) == stick_before and digest(text_stick, esp_range) == text_stick_before)
for name, image in (('graphical', stick), ('text', text_stick)):
    logs = boot_logs(image)
    check(name + ': the boot log is kept on the EFI system partition (FreePascalOS/logs/boot-1.log)',
          b'[bootlog] writing the kernel log to' in logs.get('boot-1.log', b''))
    check(name + ': what the services logged is kept beside it (FreePascalOS/logs/user-1.log: the log service\'s '
          'start, the service manager\'s and the services\' own lines)',
          b'[bootlog] writing the user log to' in logs.get('boot-1.log', b'') and
          b'the log service started' in logs.get('user-1.log', b'') and
          b'servicemanager' in logs.get('user-1.log', b'') and
          (name != 'graphical' or b'displayserver: ready' in logs.get('user-1.log', b'')))
    check(name + ': the EFI system partition is a sound FAT volume', esp_is_sound(image))
check('the internal disk is unchanged', digest(internal) == internal_before)

failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(('ok   ' if passed else 'FAIL ') + name)
if failed:
    print('INSTALLER IMAGE TEST FAILED (serial logs in ' + work + ')')
    sys.exit(1)
shutil.rmtree(work, ignore_errors=True)
print('INSTALLER IMAGE TEST PASSED')
