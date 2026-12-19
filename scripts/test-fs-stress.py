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
File system stress test: fsstress (userland/tests/fsstress) in the
guest on a scratch disk per format, through the real block cache, I/O
stack and disk controllers, then the build machine's checkers on every
image.

For each controller (AHCI: every format; virtio-blk and NVMe: three
each; FAT32, whose limits write a 4 GiB file, boots on AHCI alone so
that the others are not starved), fresh images are made (ext2, ext4 with and without the journal,
FAT12, FAT16, FAT32 big enough for a 4 GiB - 1 file, exFAT, NTFS, each a
whole disk labelled FSS...; a results disk FSSRESULTS), the system boots
in text mode with root on the serial console (fswrite=ntfs, KVM, 4
processors, 3 GiB) and runs

    fsstress run LABEL,...,tmpfs --seconds S --seed N --results R

(every volume at once: workers, child processes, the limits, the full
check, the check after remounting), then boots again to run fsstress
verify (the check after a reboot), and checks the images with e2fsck
-fn, fsck.fat -n, fsck.exfat -n, ntfs-tool.py check and ntfsfix -n.

The crash case kills QEMU in the middle of a crash run on ext4 with the
journal (fsstress logs what fsync acknowledged on the results disk),
boots again (the journal replays), checks every file synced before the
kill (fsstress verify --crash) and runs e2fsck -fn.

    test-fs-stress.py <esp-directory> <system-disk-image>

FS_STRESS_ONLY=fs,...    formats (ext2 ext4 ext4nj fat12 fat16 fat32 exfat ntfs
                         tmpfs) and "crash"
FS_STRESS_CONTROLLERS=ahci,ahci-fat32,virtio,nvme  the runs to make
FS_STRESS_SECONDS=N      how long the workers run per boot (60)
FS_STRESS_SEED=N         the seed (printed by every run) to replay one
FS_STRESS_CRASH_AFTER=N  seconds of the crash run before the kill (20)

Prints "FS STRESS TEST PASSED" and exits with 0 when everything passed.
"""
import os
import random
import re
import shutil
import signal
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
source_directory = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
work = os.path.join(build_directory, 'fs-stress')

seconds = int(os.environ.get('FS_STRESS_SECONDS', '60'))
seed = int(os.environ.get('FS_STRESS_SEED', '0')) or random.randrange(1, 1 << 48)
crash_after = int(os.environ.get('FS_STRESS_CRASH_AFTER', '20'))
only = [name for name in os.environ.get('FS_STRESS_ONLY', '').split(',') if name]
controllers = [name for name in os.environ.get('FS_STRESS_CONTROLLERS', 'ahci,ahci-fat32,virtio,nvme').split(',')
               if name]

MIB = 1024 * 1024

# Format: label, size in MiB, the command that makes it (on IMAGE), the checker.
FORMATS = {
    'ext2': ('FSSEXT2', 256, ['mke2fs', '-q', '-F', '-t', 'ext2', '-b', '4096', '-N', '2048', '-L', 'FSSEXT2']),
    'ext4': ('FSSEXT4', 256, ['mke2fs', '-q', '-F', '-t', 'ext4', '-b', '4096', '-N', '2048', '-L', 'FSSEXT4']),
    'ext4nj': ('FSSEXT4NJ', 256, ['mke2fs', '-q', '-F', '-t', 'ext4', '-O', '^has_journal', '-b', '4096',
                                  '-N', '2048', '-L', 'FSSEXT4NJ']),
    'fat12': ('FSSFAT12', 8, ['mkfs.fat', '-F', '12', '-n', 'FSSFAT12']),
    'fat16': ('FSSFAT16', 128, ['mkfs.fat', '-F', '16', '-n', 'FSSFAT16']),
    # Room for the largest file (4 GiB - 1) and some.
    'fat32': ('FSSFAT32', 4608, ['mkfs.fat', '-F', '32', '-n', 'FSSFAT32']),
    'exfat': ('FSSEXFAT', 256, ['mkfs.exfat', '-L', 'FSSEXFAT']),
    'ntfs': ('FSSNTFS', 256, ['mkntfs', '-q', '-F', '-Q', '-L', 'FSSNTFS']),
}
CONTROLLER_FORMATS = {
    'ahci': ['ext2', 'ext4', 'ext4nj', 'fat12', 'fat16', 'exfat', 'ntfs'],
    'ahci-fat32': ['fat32'],
    'virtio': ['ext4', 'exfat', 'ntfs'],
    'nvme': ['ext2', 'fat16', 'ext4nj'],
}
# The bus each run's disks are on.
CONTROLLER_BUS = {'ahci': 'ahci', 'ahci-fat32': 'ahci', 'virtio': 'virtio', 'nvme': 'nvme'}

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')


def make_image(path, size_mib, command):
    """A sparse image of size_mib MiB, formatted."""
    if os.path.exists(path):
        os.remove(path)
    with open(path, 'wb') as image:
        image.truncate(size_mib * MIB)
    subprocess.run(command + [path], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def check_image(name, path):
    """The build machine's checker on an image; (passed, output)."""
    if name.startswith('ext') or name in ('results', 'crash'):
        runs = [['e2fsck', '-fn', path]]
    elif name.startswith('fat'):
        runs = [['fsck.fat', '-n', path]]
    elif name == 'exfat':
        runs = [['fsck.exfat', '-n', path]]
    else:
        runs = [['python3', '-I', os.path.join(source_directory, 'scripts', 'ntfs-tool.py'), 'check', path],
                ['ntfsfix', '-n', path]]
    output = ''
    for command in runs:
        finished = subprocess.run(command, capture_output=True, text=True)
        output += finished.stdout + finished.stderr
        if finished.returncode != 0:
            return False, output
    return True, output


class Guest:
    """One boot of the system, root's shell on the serial console."""

    def __init__(self, name, disks):
        """disks: (image, controller) pairs; controller ahci, virtio or nvme."""
        self.name = name
        self.directory = os.path.join(work, 'boot-' + name)
        shutil.rmtree(self.directory, ignore_errors=True)
        os.makedirs(self.directory)
        self.received = bytearray()
        self.marker = 0
        self.serial_log = os.path.join(self.directory, 'serial.log')
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.directory, 'serial' + suffix))
        arguments = [
            'qemu-system-x86_64', '-machine', 'q35',
            *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
            '-m', '3G', '-smp', '4',
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            '-drive', 'if=none,id=esp,format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
            '-device', 'ide-hd,drive=esp,bus=ide.0',
            '-drive', 'if=none,id=system,format=raw,cache=unsafe,file=' + os.path.join(work, 'system.img'),
            '-device', 'ide-hd,drive=system,bus=ide.1',
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-display', 'none']
        ahci_disks = 0
        for number, (image, controller) in enumerate(disks):
            drive = 'disk%d' % number
            arguments += ['-drive', 'if=none,id=%s,format=raw,cache=unsafe,discard=unmap,detect-zeroes=unmap,file=%s'
                          % (drive, image)]
            if controller == 'ahci':
                # Ports 2-5 of the machine's controller, then a second one.
                if ahci_disks < 4:
                    arguments += ['-device', 'ide-hd,drive=%s,bus=ide.%d' % (drive, ahci_disks + 2)]
                else:
                    if ahci_disks == 4:
                        arguments += ['-device', 'ahci,id=ahci2']
                    arguments += ['-device', 'ide-hd,drive=%s,bus=ahci2.%d' % (drive, ahci_disks - 4)]
                ahci_disks += 1
            elif controller == 'virtio':
                arguments += ['-device', 'virtio-blk-pci,drive=' + drive]
            else:
                arguments += ['-device', 'nvme,serial=fss%d,drive=%s' % (number, drive)]
        self.qemu = subprocess.Popen(arguments, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = self.open_serial_input()

    def open_serial_input(self):
        deadline = time.time() + 60
        while time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.directory, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                return os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        raise RuntimeError('QEMU did not start (see ' + os.path.join(self.directory, 'qemu-errors.log') + ')')

    def collect(self, wait):
        deadline = time.time() + wait
        while time.time() < deadline:
            try:
                chunk = os.read(self.serial_out, 65536)
                if chunk:
                    self.received.extend(chunk)
                    # The log grows as the guest writes, to follow a long run.
                    with open(self.serial_log, 'ab') as log:
                        log.write(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, wait, start=0):
        deadline = time.time() + wait
        while time.time() < deadline:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
            if self.qemu.poll() is not None:
                return False
        return False

    def type(self, data):
        for byte in data:
            self.serial_in.write(bytes([byte]))
            time.sleep(0.003)

    def shell(self, command, wait=120):
        """Runs command on the serial shell; what it printed (None if it did not end in time)."""
        self.marker += 1
        marker = 'STEP%d' % self.marker
        start = len(self.received)
        self.type(command.encode() + b'; m=DONE; echo ' + marker.encode() + b' $m\r')
        finished = self.wait_for(marker + ' DONE', wait, start)
        output = bytes(self.received[start:]).decode(errors='replace').replace('\r', '')
        return output if finished else None

    def boot(self):
        if not self.wait_for('fpos:/$ ', 180):
            return False
        return True

    def volume_path(self, label, wait=60):
        """/volumes/NAME of the volume labelled label (None if it does not come)."""
        deadline = time.time() + wait
        while time.time() < deadline:
            output = self.shell('volumes', 30) or ''
            for line in output.splitlines():
                words = line.split()
                if len(words) >= 2 and words[1] == label and words[0].startswith('disk'):
                    return '/volumes/' + words[0]
            time.sleep(1)
        return None

    def labels_present(self, labels, wait=60):
        deadline = time.time() + wait
        output = ''
        while time.time() < deadline:
            output = self.shell('volumes', 30) or ''
            if all(re.search(r'\s' + label + r'\s', output) for label in labels):
                return True
            time.sleep(1)
        print('  volumes listed:\n    ' + output.strip().replace('\n', '\n    '))
        return False

    def poweroff(self):
        self.type(b'poweroff\r')
        try:
            self.qemu.wait(120)
            ended = True
        except subprocess.TimeoutExpired:
            self.qemu.kill()
            self.qemu.wait()
            ended = False
        self.close()
        return ended

    def kill(self):
        """Ends the machine at once, as pulling its power would (again: nothing)."""
        if self.serial_out is None:
            return
        self.qemu.send_signal(signal.SIGKILL)
        self.qemu.wait()
        self.close()

    def close(self):
        self.collect(0.5)
        os.close(self.serial_out)
        self.serial_out = None
        self.serial_in.close()


results = []


def record(name, passed, detail=''):
    results.append((name, passed))
    print(('ok   ' if passed else 'FAIL ') + name + ('' if passed or not detail else ''))
    if not passed and detail:
        print('  ' + detail.strip()[-3000:].replace('\n', '\n  '))
    sys.stdout.flush()


def verdicts(output, labels):
    """label -> (passed, the verdict line) from fsstress's output."""
    found = {}
    for line in output.splitlines():
        match = re.match(r'.*FSSTRESS (PASS|FAIL) (\S+?):? (.*)', line)
        if match and match.group(2) in labels:
            found[match.group(2)] = (match.group(1) == 'PASS', line.strip())
    return found


def failure_lines(output, label):
    return '\n'.join(line for line in output.splitlines() if ('[' + label) in line and 'FAIL' in line)[-3000:]


def run_controller(controller):
    names = [name for name in CONTROLLER_FORMATS[controller] if not only or name in only]
    with_memory = controller == 'ahci' and (not only or 'tmpfs' in only)
    if not names and not with_memory:
        return
    directory = os.path.join(work, controller)
    shutil.rmtree(directory, ignore_errors=True)
    os.makedirs(directory)
    disks = []
    for name in names:
        label, size_mib, command = FORMATS[name]
        image = os.path.join(directory, name + '.img')
        make_image(image, size_mib, command)
        disks.append((image, CONTROLLER_BUS[controller]))
    results_image = os.path.join(directory, 'results.img')
    make_image(results_image, 64, ['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'FSSRESULTS'])
    disks.append((results_image, 'virtio'))
    labels = [FORMATS[name][0] for name in names]
    run_labels = labels + (['tmpfs'] if with_memory else [])
    print('%s: %s, %d s, seed %d' % (controller, ', '.join(names + (['tmpfs'] if with_memory else [])),
                                      seconds, seed))
    sys.stdout.flush()

    # The run: stress, the full check, the check after remounting.
    started = time.time()
    guest = Guest(controller + '-run', disks)
    if not guest.boot():
        guest.kill()
        record(controller + ': boot', False, 'no shell (serial log in ' + guest.serial_log + ')')
        return
    results_path = guest.volume_path('FSSRESULTS')
    if not results_path or not guest.labels_present(labels):
        guest.kill()
        record(controller + ': volumes', False, 'the scratch volumes are not all mounted')
        return
    results_folder = results_path + '/results'
    output = guest.shell('fsstress run %s --seconds %d --seed %d --results %s' %
                         (','.join(run_labels), seconds, seed, results_folder), seconds * 4 + 2400)
    run_seconds = time.time() - started
    if output is None:
        guest.kill()
        record(controller + ': fsstress run', False, 'did not end (serial log in ' + guest.serial_log + ')')
        return
    found = verdicts(output, run_labels)
    for label in run_labels:
        passed, line = found.get(label, (False, 'no verdict'))
        record('%s %s: run, full check, remount (%.0f s)' % (controller, label, run_seconds), passed,
               line + '\n' + failure_lines(output, label))
    if not guest.poweroff():
        record(controller + ': poweroff', False, 'the machine did not power off')

    # The check after a reboot.
    if labels:
        started = time.time()
        guest = Guest(controller + '-verify', disks)
        if not guest.boot() or not guest.labels_present(labels + ['FSSRESULTS']):
            guest.kill()
            record(controller + ': reboot', False, 'no shell or volumes (serial log in ' + guest.serial_log + ')')
            return
        results_path = guest.volume_path('FSSRESULTS')
        output = guest.shell('fsstress verify %s --results %s/results' % (','.join(labels), results_path), 900)
        verify_seconds = time.time() - started
        found = verdicts(output or '', labels)
        for label in labels:
            passed, line = found.get(label, (False, 'no verdict'))
            record('%s %s: after reboot (%.0f s)' % (controller, label, verify_seconds), passed,
                   line + '\n' + failure_lines(output or '', label))
        if output is None:
            guest.kill()
        elif not guest.poweroff():
            record(controller + ': poweroff', False, 'the machine did not power off')

    for name in names + ['results']:
        passed, detail = check_image(name, os.path.join(directory, name + '.img'))
        record('%s %s: host checker' % (controller, name), passed, detail)


def run_crash():
    directory = os.path.join(work, 'crash')
    shutil.rmtree(directory, ignore_errors=True)
    os.makedirs(directory)
    image = os.path.join(directory, 'crash.img')
    make_image(image, 256, ['mke2fs', '-q', '-F', '-t', 'ext4', '-b', '4096', '-L', 'FSSCRASH'])
    results_image = os.path.join(directory, 'results.img')
    make_image(results_image, 64, ['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'FSSRESULTS'])
    disks = [(image, 'virtio'), (results_image, 'virtio')]
    print('crash: ext4 with the journal, killed after %d s, seed %d' % (crash_after, seed))
    sys.stdout.flush()
    started = time.time()
    guest = Guest('crash-run', disks)
    if not guest.boot() or not guest.labels_present(['FSSCRASH']):
        guest.kill()
        record('crash: boot', False, 'no shell or volume (serial log in ' + guest.serial_log + ')')
        return
    results_path = guest.volume_path('FSSRESULTS')
    start = len(guest.received)
    guest.type(('fsstress run FSSCRASH --crash --seconds 3600 --threads 6 --seed %d --results %s/results\r' %
                (seed, results_path)).encode())
    if not guest.wait_for('crash workload running', 120, start):
        guest.kill()
        record('crash: the run', False, 'did not start (serial log in ' + guest.serial_log + ')')
        return
    guest.collect(crash_after)
    failed_before = 'FAIL' in bytes(guest.received[start:]).decode(errors='replace')
    guest.kill()
    record('crash: the run until the kill', not failed_before,
           failure_lines(bytes(guest.received[start:]).decode(errors='replace'), 'FSSCRASH'))

    guest = Guest('crash-verify', disks)
    if not guest.boot() or not guest.labels_present(['FSSCRASH', 'FSSRESULTS']):
        guest.kill()
        record('crash: reboot', False, 'no shell or volumes (serial log in ' + guest.serial_log + ')')
        return
    results_path = guest.volume_path('FSSRESULTS')
    output = guest.shell('fsstress verify FSSCRASH --crash --results %s/results' % results_path, 600) or ''
    passed, line = verdicts(output, ['FSSCRASH']).get('FSSCRASH', (False, 'no verdict'))
    synced = re.search(r'after the crash: (\d+) files', output)
    record('crash: every file synced before the kill verifies (%s files, %.0f s)' %
           (synced.group(1) if synced else '?', time.time() - started), passed,
           line + '\n' + failure_lines(output, 'FSSCRASH'))
    replayed = 'journal' in bytes(guest.received).decode(errors='replace').lower()
    if not guest.poweroff():
        record('crash: poweroff', False, 'the machine did not power off')
    passed, detail = check_image('crash', image)
    record('crash: e2fsck after the replay' + ('' if replayed else ' (no journal message seen)'), passed, detail)
    passed, detail = check_image('results', results_image)
    record('crash: the results disk', passed, detail)


os.makedirs(work, exist_ok=True)
shutil.rmtree(os.path.join(work, 'esp'), ignore_errors=True)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root fswrite=ntfs\n')
subprocess.run(['cp', '--sparse=always', system_disk, os.path.join(work, 'system.img')], check=True)

total_started = time.time()
for controller in controllers:
    run_controller(controller)
if not only or 'crash' in only:
    run_crash()

failed = [name for name, passed in results if not passed]
print('%d of %d checks passed in %.0f s (seed %d; logs in %s)' %
      (len(results) - len(failed), len(results), time.time() - total_started, seed, work))
if failed or not results:
    print('FS STRESS TEST FAILED')
    sys.exit(1)
print('FS STRESS TEST PASSED')
