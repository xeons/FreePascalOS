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
The installer, end to end, on OVMF with a writable variable store:

  guided  the live system (its ESP image, the system disk, mode=text
          with root on the serial console) and an empty 2 GiB virtio
          disk; setup -y -a ANSWERS erases the disk (guided), installs
          with user "tester" (a password, an administrator), a host
          name, a time zone, a keyboard layout and a root password.
          The host checks the disk: sfdisk (GPT, the ESP at 1 MiB,
          the system partition after it), fsck.fat and e2fsck -fn.
          Then the machine starts from the installed disk alone, on the
          same variables, and the test checks: BootCurrent is the entry
          setup made; tester logs in at the console (and has a home);
          the host name, the time zone and the keyboard layout are the
          answers; the system volume is the installed one.
  manual  an empty disk the host gave a GPT and an ext4 data partition
          (mke2fs -d, with a file); setup partitions the rest by hand
          (create efi and linux, format, esp, system, mount 1 at
          /data) and installs. The data partition is kept (e2fsck, its
          file), and the installed system - started with the live
          system's disk (also an FPOSROOT) attached too - is the one
          that runs, and mounts the data partition at /data.
  graphical the installer app, started on the live system's display,
          is driven with the USB tablet and keys (QMP) through its
          pages - a test field typed in, the user's name and password
          typed - to the summary, which must have what was typed and
          suggested; Cancel closes it.

    test-install.py <esp-directory> <system-disk-image> [guided,manual,graphical|all]

Prints "INSTALL TEST PASSED" and exits with 0 when every check passed.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
variants = (sys.argv[3] if len(sys.argv) > 3 else 'guided,manual,graphical').replace('all', 'guided,manual,graphical')
variants = variants.split(',')
scripts = os.path.dirname(os.path.abspath(__file__))
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'install-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root\n')
live_esp_image = os.path.join(work, 'live-esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, live_esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.rmtree(esp)
live_system = os.path.join(work, 'system.img')
shutil.copy(system_disk, live_system)

MIB = 1024 * 1024
MARKER = 'INSTALLTESTTARGETDISK'
ESP_TYPE = 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'
LINUX_TYPE = '0FC63DAF-8483-4772-8E79-3D69D8477DE4'
USER_PASSWORD = 'tester-secret'
ROOT_PASSWORD = 'root-secret'
all_checks = []


def run(arguments, **options):
    return subprocess.run(arguments, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **options)


def live_machine(name, target):
    # The target is a scratch file: QEMU need not make the guest's many
    # flushes (a journal commit for every write) reach the host's disk.
    machine = SerialMachine(work, name, [
        '-drive', 'format=raw,file=' + live_esp_image,
        '-drive', 'format=raw,file=' + live_system,
        '-drive', 'if=none,id=target,format=raw,cache=unsafe,file=' + target,
        '-device', 'virtio-blk-pci,drive=target'], memory='1G', log_name=name.lower() + '-live.log')
    machine.checks = all_checks
    machine.wait_for_shell()
    return machine


def find_target(machine):
    """The target disk's device: the one that starts with MARKER (the
    guided disk) or whose GPT has the data partition (the manual one)."""
    found = machine.shell('for d in /dev/disk0 /dev/disk1 /dev/disk2 /dev/disk3 /dev/disk4; do '
                          'if [ "$(head -c %d $d 2>/dev/null)" = "%s" ]; then echo "target=$d"; fi; done'
                          % (len(MARKER), MARKER), 'FIND')
    for line in found.splitlines():
        if line.startswith('target=/dev/disk'):
            return line.split('=', 1)[1].strip()[len('/dev/'):]
    machine.give_up('the target disk is not among the disks:\n' + found)


def write_answers(machine, answers):
    """Writes the answers file in the machine, a line an echo."""
    machine.shell('rm -f /tmp/answers.txt', 'CLEAR')
    for line in answers:
        machine.shell("echo '%s' >> /tmp/answers.txt" % line, 'LINE')


def run_setup(machine, label):
    listing = machine.shell('setup -l', label + '-LIST')
    machine.check(label + ': setup lists the disks and marks the running system\'s',
                  'the running system' in listing, listing)
    planned = machine.shell('setup -y -n -a /tmp/answers.txt', label + '-PLAN')
    machine.check(label + ': setup -n prints the plan', 'DONE 0' in planned and 'The installation:' in planned,
                  planned)
    installed = machine.shell('setup -y -a /tmp/answers.txt', label + '-SETUP', seconds=2400)
    machine.check(label + ': setup installs the system', 'DONE 0' in installed and 'the system is installed' in
                  installed, installed)
    entry = re.search(r'boot entry: Boot([0-9A-F]{4})', installed)
    machine.check(label + ': setup made a boot entry', entry, installed)
    options = re.search(r'kernel options: (.*)', installed)
    machine.check(label + ': the new system finds its volume by its partition\'s GUID',
                  options and re.search(r'rootpartition=[0-9A-F-]{36}', options.group(1)), installed)
    machine.power_off()
    return entry.group(1) if entry else None


def partition_table(image):
    result = run(['sfdisk', '--json', image])
    if result.returncode != 0:
        return None
    return json.loads(result.stdout)['partitiontable']


def extract_partition(image, partition, name):
    """The partition's bytes in a file of work, for fsck."""
    path = os.path.join(work, name)
    sector = 512
    with open(image, 'rb') as source, open(path, 'wb') as target:
        source.seek(partition['start'] * sector)
        remaining = partition['size'] * sector
        while remaining > 0:
            chunk = source.read(min(remaining, 8 * MIB))
            if not chunk:
                break
            target.write(chunk)
            remaining -= len(chunk)
    return path


def check_file_systems(label, image, esp_partition, system_partition):
    esp_path = extract_partition(image, esp_partition, 'esp-partition.img')
    result = run(['fsck.fat', '-n', esp_path])
    all_checks.append((label + ': fsck.fat finds the ESP clean', result.returncode == 0))
    if result.returncode != 0:
        print(result.stdout[-1500:])
    listing = run(['mdir', '-i', esp_path, '-/', '-b', '::/']).stdout
    all_checks.append((label + ': the ESP has \\EFI\\BOOT and \\EFI\\FreePascalOS loaders',
                       '::/EFI/BOOT/BOOTX64.EFI' in listing and '::/EFI/FreePascalOS/BOOTX64.EFI' in listing and
                       '::/FreePascalOS/kernel.elf' in listing))
    options = run(['mtype', '-i', esp_path, '::/FreePascalOS/options.txt']).stdout
    all_checks.append((label + ': options.txt names the system partition',
                       ('rootpartition=' + system_partition['uuid']).upper() in options.upper()))
    if ('rootpartition=' + system_partition['uuid']).upper() not in options.upper() or 'EFI/BOOT' not in listing:
        print(label + ': the ESP holds:\n' + listing + 'options.txt: ' + options + '\nthe system partition: ' +
              system_partition['uuid'])
    os.remove(esp_path)
    system_path = extract_partition(image, system_partition, 'system-partition.img')
    result = run(['e2fsck', '-fn', system_path])
    all_checks.append((label + ': e2fsck finds the system partition clean', result.returncode == 0))
    if result.returncode != 0:
        print(result.stdout[-1500:])
    for path in ('/etc/passwd', '/home/tester', '/bin/sh', '/var/log/installation.log', '/etc/fstab'):
        stat = run(['debugfs', '-R', 'stat ' + path, system_path])
        all_checks.append((label + ': the system partition has ' + path, 'Inode:' in stat.stdout))
    passwd = run(['debugfs', '-R', 'cat /etc/passwd', system_path]).stdout
    all_checks.append((label + ': tester is in /etc/passwd and the live user is not',
                       re.search(r'^tester:x:1000:', passwd, re.MULTILINE) and
                       not re.search(r'^user:', passwd, re.MULTILINE)))
    stat = run(['debugfs', '-R', 'stat /home/tester', system_path]).stdout
    all_checks.append((label + ': tester owns their home', re.search(r'User:\s+1000\s', stat)))
    fstab = run(['debugfs', '-R', 'cat /etc/fstab', system_path]).stdout
    os.remove(system_path)
    return fstab


def log_in(machine, prompt):
    if not machine.wait_for('fpos login: ', 240):
        machine.give_up('the login prompt did not come')
    start = len(machine.received)
    machine.type_text(b'tester\r')
    machine.wait_for('Password: ', 30, start)
    machine.type_text(USER_PASSWORD.encode() + b'\r')
    machine.wait_for_shell(start)


def as_root(machine, command, marker):
    """Runs command through su (root's password)."""
    start = len(machine.received)
    machine.type_text(("su -c '%s'; s=$?; d=DONE; echo %s $d $s\r" % (command, marker)).encode())
    if machine.wait_for('assword', 30, start):
        machine.type_text(ROOT_PASSWORD.encode() + b'\r')
    machine.wait_for(marker + ' DONE', 60, start)
    machine.collect(0.3)
    return bytes(machine.received[start:]).decode(errors='replace').replace('\r', '')


def power_off_as_root(machine):
    """poweroff through su (tester may not)."""
    start = len(machine.received)
    machine.type_text(b"su -c poweroff\r")
    if machine.wait_for('assword', 30, start):
        machine.type_text(ROOT_PASSWORD.encode() + b'\r')
    try:
        machine.qemu.wait(timeout=90)
        powered_off = True
    except subprocess.TimeoutExpired:
        powered_off = False
        machine.qemu.kill()
        machine.qemu.wait()
    machine.check('su -c poweroff ends the installed system', powered_off)
    machine.save_log()


def installed_machine(name, drives):
    machine = SerialMachine(work, name, drives, memory='1G', keep_variables=True, prompt='fpos:/home/tester$ ',
                            log_name=name.lower() + '-installed.log')
    machine.checks = all_checks
    log_in(machine, machine.prompt)
    return machine


def check_installed(machine, label, entry):
    shell, check = machine.shell, machine.check
    who = shell('id; pwd; ls -ld /home/tester', label + '-ID')
    check(label + ': tester logs in, in their home', 'uid=1000(tester)' in who and '/home/tester' in who, who)
    check(label + ': tester is an administrator (wheel)', 'wheel' in who, who)
    name = shell('hostname', label + '-HOST')
    check(label + ': the host name is the answer', 'installed-' + label in name, name)
    zone = shell('timezone', label + '-ZONE')
    check(label + ': the time zone is the answer', 'Europe/Berlin' in zone, zone)
    layout = shell('settings get -s Keyboard/Layout', label + '-KEYS')
    check(label + ': the keyboard layout is the answer', re.search(r'^de$', layout, re.MULTILINE), layout)
    volumes = shell('volumes', label + '-VOLUMES')
    check(label + ': the system volume is the installed ext4 partition',
          re.search(r'FPOSROOT\s+ext4.*\ssystem', volumes), volumes)
    listing = as_root(machine, 'bootentries', label + '-ENTRIES')
    current = re.search(r'^BootCurrent: ([0-9A-F]{4})', listing, re.MULTILINE)
    check(label + ': BootCurrent is the entry setup made (Boot%s)' % entry, current and current.group(1) == entry,
          listing)
    return volumes


def guided():
    target = os.path.join(work, 'guided.img')
    with open(target, 'wb') as handle:
        handle.write(MARKER.encode())
    os.truncate(target, 2048 * MIB)
    machine = live_machine('GUIDED', target)
    disk = find_target(machine)
    write_answers(machine, [
        'disk = ' + disk, 'partitioning = guided', 'language = de', 'region = DE', 'timezone = Europe/Berlin',
        'keyboard = de', 'hostname = installed-guided', 'user = tester', 'user-full-name = Test User',
        'user-password = ' + USER_PASSWORD, 'user-administrator = yes', 'user-autologin = no',
        'root-password = ' + ROOT_PASSWORD, 'kernel-options = mode=text', 'log = /tmp/setup.log'])
    entry = run_setup(machine, 'guided')

    table = partition_table(target)
    partitions = table['partitions'] if table else []
    all_checks.append(('guided: the disk has a GPT with two partitions', table and table['label'] == 'gpt' and
                       len(partitions) == 2))
    if len(partitions) != 2:
        print(json.dumps(table, indent=1))
        return
    all_checks.append(('guided: partition 1 is a 256 MiB ESP at 1 MiB', partitions[0]['type'] == ESP_TYPE and
                       partitions[0]['start'] == 2048 and partitions[0]['size'] == 256 * 2048))
    all_checks.append(('guided: partition 2 is a Linux partition to the end', partitions[1]['type'] == LINUX_TYPE and
                       partitions[1]['start'] == 2048 + 256 * 2048 and
                       partitions[1]['start'] + partitions[1]['size'] >= 2048 * 2048 - 2048 - 34))
    check_file_systems('guided', target, partitions[0], partitions[1])

    machine = installed_machine('GUIDED', ['-drive', 'if=none,id=target,format=raw,file=' + target,
                                           '-device', 'virtio-blk-pci,drive=target'])
    check_installed(machine, 'guided', entry)
    power_off_as_root(machine)
    os.remove(target)


def manual():
    target = os.path.join(work, 'manual.img')
    with open(target, 'wb') as handle:
        handle.write(MARKER.encode())
    os.truncate(target, 2560 * MIB)
    data = os.path.join(work, 'data')
    os.makedirs(data)
    with open(os.path.join(data, 'kept.txt'), 'w') as handle:
        handle.write('the data partition was kept\n')
    data_image = os.path.join(work, 'data.img')
    with open(data_image, 'wb') as handle:
        handle.truncate(128 * MIB)
    run(['mke2fs', '-q', '-t', 'ext4', '-L', 'KEPTDATA', '-d', data, data_image], check=True)
    shutil.rmtree(data)
    run(['sfdisk', '-q', target], input='label: gpt\nstart=2048, size=%d, type=%s, name=data\n' % (
        128 * 2048, LINUX_TYPE), check=True)
    with open(data_image, 'rb') as source, open(target, 'r+b') as disk_file:
        disk_file.seek(MIB)
        shutil.copyfileobj(source, disk_file)
    os.remove(data_image)
    # The marker goes into the protective MBR's boot code, which sfdisk leaves alone.
    with open(target, 'r+b') as disk_file:
        disk_file.write(MARKER.encode())

    machine = live_machine('MANUAL', target)
    disk = find_target(machine)
    write_answers(machine, [
        'disk = ' + disk, 'partitioning = manual', 'create = efi, 200M, EFI System', 'create = linux, max, FPOSROOT',
        'format = 2, fat32, FPOSBOOT', 'format = 3, ext4, FPOSROOT', 'esp = 2', 'system = 3', 'mount = 1, /data',
        'timezone = Europe/Berlin', 'keyboard = de', 'hostname = installed-manual', 'user = tester',
        'user-password = ' + USER_PASSWORD, 'user-administrator = yes', 'root-password = ' + ROOT_PASSWORD,
        'kernel-options = mode=text'])
    entry = run_setup(machine, 'manual')

    table = partition_table(target)
    partitions = table['partitions'] if table else []
    all_checks.append(('manual: the disk has the data partition, an ESP and a system partition',
                       len(partitions) == 3 and partitions[0]['start'] == 2048 and
                       partitions[1]['type'] == ESP_TYPE and partitions[2]['type'] == LINUX_TYPE))
    if len(partitions) != 3:
        print(json.dumps(table, indent=1))
        return
    kept = extract_partition(target, partitions[0], 'data-partition.img')
    fsck = run(['e2fsck', '-fn', kept])
    contents = run(['debugfs', '-R', 'cat /kept.txt', kept])
    all_checks.append(('manual: the data partition is kept (e2fsck, its file)', fsck.returncode == 0 and
                       'was kept' in contents.stdout))
    os.remove(kept)
    fstab = check_file_systems('manual', target, partitions[1], partitions[2])
    all_checks.append(('manual: fstab mounts the data partition at /data by its GUID',
                       re.search(r'^PARTUUID=' + partitions[0]['uuid'].upper() + r'\s+/data\s', fstab.upper()
                                 .replace('/DATA', '/data'), re.MULTILINE)))

    # The live system's disk (an FPOSROOT too) comes first: rootpartition= must choose.
    machine = installed_machine('MANUAL', [
        '-drive', 'if=none,id=target,format=raw,file=' + target,
        '-device', 'virtio-blk-pci,drive=target,bootindex=0',
        '-drive', 'if=none,id=live,format=raw,file=' + live_system,
        '-device', 'virtio-blk-pci,drive=live'])
    volumes = check_installed(machine, 'manual', entry)
    mounted = machine.shell('cat /data/kept.txt; mount', 'DATA')
    machine.check('manual: fstab mounted the kept partition at /data', 'was kept' in mounted, mounted + volumes)
    power_off_as_root(machine)
    os.remove(target)


class Controller:
    """QEMU's QMP socket: the USB tablet, keys and screen dumps."""

    def __init__(self, path):
        self.socket = socket.socket(socket.AF_UNIX)
        deadline = time.time() + 30
        while True:
            try:
                self.socket.connect(path)
                break
            except OSError:
                if time.time() > deadline:
                    raise
                time.sleep(0.2)
        self.socket.settimeout(2)
        self.read()
        self.execute('qmp_capabilities')

    def read(self):
        try:
            return self.socket.recv(65536)
        except OSError:
            return b''

    def execute(self, command, **arguments):
        message = {'execute': command}
        if arguments:
            message['arguments'] = arguments
        self.socket.sendall(json.dumps(message).encode() + b'\n')
        time.sleep(0.1)
        return self.read()

    def keep_screen(self, name):
        """A screen dump kept in work (NAME.ppm), to look at after."""
        self.execute('screendump', filename=os.path.join(work, name + '.ppm'))
        time.sleep(1)

    def screen_size(self):
        path = os.path.join(work, 'screen.ppm')
        self.execute('screendump', filename=path)
        time.sleep(1)
        with open(path, 'rb') as dump:
            header = re.match(rb'P6\s+(\d+)\s+(\d+)\s', dump.read(64))
        os.remove(path)
        return int(header.group(1)), int(header.group(2))

    def click(self, x, y, size):
        width, height = size
        self.execute('input-send-event', events=[
            {'type': 'abs', 'data': {'axis': 'x', 'value': x * 32767 // (width - 1)}},
            {'type': 'abs', 'data': {'axis': 'y', 'value': y * 32767 // (height - 1)}}])
        time.sleep(0.3)
        for down in (True, False):
            self.execute('input-send-event', events=[{'type': 'btn', 'data': {'down': down, 'button': 'left'}}])
            time.sleep(0.2)
        time.sleep(0.5)

    def type_text(self, text):
        names = {' ': 'spc', '-': 'minus', '.': 'dot'}
        for character in text:
            keys = []
            if character.isupper():
                keys.append({'type': 'qcode', 'data': 'shift'})
            keys.append({'type': 'qcode', 'data': names.get(character, character.lower())})
            self.execute('send-key', keys=keys)
            time.sleep(0.05)


def graphical():
    """The installer app driven with the tablet and keys to its summary
    page (nothing is installed: Cancel there)."""
    target = os.path.join(work, 'graphical.img')
    with open(target, 'wb') as handle:
        handle.write(MARKER.encode())
    os.truncate(target, 2048 * MIB)
    control_path = os.path.relpath(os.path.join(work, 'control.sock'))
    machine = SerialMachine(work, 'GRAPHICAL', [
        '-drive', 'format=raw,file=' + live_esp_image,
        '-drive', 'format=raw,file=' + live_system,
        '-drive', 'if=none,id=target,format=raw,file=' + target,
        '-device', 'virtio-blk-pci,drive=target',
        '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0', '-device', 'usb-kbd,bus=xhci.0',
        '-qmp', 'unix:' + control_path + ',server,nowait'], memory='1G', log_name='graphical-live.log')
    machine.checks = all_checks
    machine.wait_for_shell()
    controller = Controller(control_path)
    size = controller.screen_size()
    # (The shell takes no "&;": background commands are typed alone.)
    machine.type_text(b'displayserver &\r')
    machine.wait_for('displayserver: ready', 30)
    machine.type_text(b'installer > /tmp/installer.log 2>&1 &\r')
    time.sleep(5)

    def output():
        text = machine.shell('cat /tmp/installer.log', 'OUT')
        return text

    def places(text):
        found = {}
        for match in re.finditer(r'^place (\S+) (\d+) (\d+)$', text, re.MULTILINE):
            found[match.group(1)] = (int(match.group(2)), int(match.group(3)))
        return found

    def last_page(text):
        pages = re.findall(r'^page (\S+)$', text, re.MULTILINE)
        return pages[-1] if pages else None

    def next_page():
        controller.click(*places(output())['next'], size)
        time.sleep(1.5)

    text = output()
    machine.check('graphical: the installer starts on its welcome page', last_page(text) == 'language', text)
    if last_page(text) != 'language':
        machine.power_off()
        return
    for page in ('region', 'keyboard', 'network', 'disk', 'user'):
        next_page()
        text = output()
        machine.check('graphical: Next shows the %s page' % page, last_page(text) == page, text[-1500:])
        if page == 'disk':
            controller.keep_screen('installer-disk')
        if page == 'keyboard':
            place = places(text)
            if 'keyboard-test' in place:
                controller.click(*place['keyboard-test'], size)
                controller.type_text('qwerty')
    place = places(text)
    if 'user-full-name' in place:
        controller.click(*place['user-full-name'], size)
        controller.type_text('Test User')
        controller.click(*place['user-password'], size)
        controller.type_text('secret')
        controller.click(*place['user-repeated'], size)
        controller.type_text('secret')
    for page in ('computer', 'packages', 'summary'):
        next_page()
        text = output()
        machine.check('graphical: Next shows the %s page' % page, last_page(text) == page, text[-1500:])
    controller.keep_screen('installer-summary')
    check = machine.check
    check('graphical: the summary erases the empty disk (guided)',
          re.search(r'^summary Disk: disk\d+ is ERASED', text, re.MULTILINE), text[-1500:])
    check('graphical: the summary has the typed user (user name suggested from the full name)',
          'summary User: Test User (test)' in text, text[-1500:])
    check('graphical: the summary has the suggested computer name', 'summary Computer name: test-pc' in text,
          text[-1500:])
    controller.click(*places(text)['cancel'], size)
    time.sleep(1)
    check('graphical: Cancel closes the installer', re.search(r'^exit$', output(), re.MULTILINE))
    machine.power_off()
    os.remove(target)


if 'guided' in variants:
    guided()
if 'manual' in variants:
    manual()
if 'graphical' in variants:
    graphical()
failed = [name for name, passed in all_checks if not passed]
for name, passed in all_checks:
    print(('PASS ' if passed else 'FAIL ') + name)
for name in ('system.img', 'live-esp.img'):
    os.remove(os.path.join(work, name))
if failed:
    print('INSTALL TEST FAILED: %d of %d checks (logs in %s)' % (len(failed), len(all_checks), work))
    sys.exit(1)
print('INSTALL TEST PASSED: %d checks' % len(all_checks))
