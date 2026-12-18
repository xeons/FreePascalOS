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
libretro cores test: the emulator cores of ports/emulators in the guest,
run by libretro-run (tools/LibretroRunner, a frontend without a screen,
compiled here with the system's C compiler). A second disk (ext4) holds
libretro-run, the test content and the cores that are packages only
(from their ports' stages); the cores on the system disk are run from
/usr/local/lib/libretro. The system boots in text mode with root on the
serial console (KVM, 4 processors, 3 GiB).

Each core runs its content (tools/LibretroRunner/cores.list: freely
licensed test programs, some downloaded with their SHA-256, some built
from source in tools/LibretroRunner/content) for a number of frames with
scripted input, and must

  - load the core and the content and show frames;
  - show a picture (not only black), and play sound where the list says;
  - show the same last frame as when the test was verified
    (tools/LibretroRunner/expected-frames.txt: a frame's hash per core
    and content; a missing one is printed to be recorded);
  - with "state", save its state and give the same frames after loading it;
  - with "opengl", draw through the libretro hardware interface: an
    OpenGL context libretro-run makes on EGL's surfaceless platform
    (Mesa's llvmpipe), the frames read back from its framebuffer.

A core with "info" in the list (it needs firmware the system cannot
carry, or content there is none for yet) is only loaded and asked what
it is. A core that was not built (neither on the system disk nor in its
port's stage) is skipped.

    test-libretro-cores.py <esp-directory> <system-disk-image>

LIBRETRO_TEST_ONLY=core,core runs only those; LIBRETRO_TEST_RECORD=1
writes the frames' hashes of the cores that passed every other check
into expected-frames.txt. Prints "LIBRETRO CORES TEST PASSED" and exits
with 0 when every check passed.
"""
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
source_directory = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
runner_directory = os.path.join(source_directory, 'tools', 'LibretroRunner')
toolchain = os.path.join(source_directory, 'build', 'toolchain', 'x86_64-freepascalos', 'bin')
sysroot = os.path.join(source_directory, 'build', 'sysroot', 'amd64')
downloads = os.environ.get('DISTDIR', os.path.expanduser('~/Downloads/sources'))
expected_file = os.path.join(runner_directory, 'expected-frames.txt')
only = [name for name in os.environ.get('LIBRETRO_TEST_ONLY', '').split(',') if name]
recording = os.environ.get('LIBRETRO_TEST_RECORD') == '1'


def read_cores_list():
    """[(core, content, frames, input, options, checks)] from cores.list."""
    entries = []
    with open(os.path.join(runner_directory, 'cores.list'), encoding='utf-8') as stream:
        for line in stream:
            words = line.split('#', 1)[0].split()
            if not words:
                continue
            entry = {'core': words[0], 'content': words[1], 'frames': 300, 'input': '', 'options': [],
                     'checks': set()}
            for word in words[2:]:
                key, _, value = word.partition('=')
                if key == 'frames':
                    entry['frames'] = int(value)
                elif key == 'input':
                    entry['input'] = value
                elif key == 'option':
                    entry['options'].append(value)
                else:
                    entry['checks'].add(word)
            entries.append(entry)
    return entries


def read_downloads_list():
    """{file name: sha256} of the downloaded test content."""
    files = {}
    with open(os.path.join(runner_directory, 'content', 'downloads.list'), encoding='utf-8') as stream:
        for line in stream:
            words = line.split('#', 1)[0].split()
            if len(words) >= 3:
                files[words[0]] = (words[1], words[2])
    return files


def run_name(entry):
    """The content's name with the options it runs with: content[KEY=VALUE,...]."""
    name = os.path.basename(entry['content']) if entry['content'] != '-' else 'no-content'
    if entry['options']:
        name += '[' + ','.join(entry['options']) + ']'
    return name


def read_expected():
    expected = {}
    if os.path.exists(expected_file):
        with open(expected_file, encoding='utf-8') as stream:
            for line in stream:
                words = line.split('#', 1)[0].split()
                if len(words) == 3:
                    expected[(words[0], words[1])] = words[2]
    return expected


cores = [entry for entry in read_cores_list() if not only or entry['core'] in only]
expected = read_expected()

work = os.path.abspath(os.path.join(build_directory, 'libretro-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

# The second disk: libretro-run, the content, the cores that are packages.
content = os.path.join(work, 'content')
os.makedirs(os.path.join(content, 'roms'))
os.makedirs(os.path.join(content, 'cores'))
os.makedirs(os.path.join(content, 'system'))
subprocess.run([os.path.join(toolchain, 'x86_64-freepascalos-gcc'), '--sysroot=' + sysroot, '-O2', '-Wall',
                '-o', os.path.join(content, 'libretro-run')] +
               sorted(glob.glob(os.path.join(runner_directory, '*.c'))), check=True)
subprocess.run([sys.executable, '-I', os.path.join(runner_directory, 'content', 'make-test-content.py'),
                os.path.join(content, 'roms')], check=True)
for name, (sha256, origin) in read_downloads_list().items():
    path = os.path.join(downloads, origin, name)
    if not os.path.exists(path):
        print('note: ' + path + ' is missing (its cores are skipped)')
        continue
    with open(path, 'rb') as stream:
        if hashlib.sha256(stream.read()).hexdigest() != sha256:
            print('LIBRETRO CORES TEST FAILED: ' + path + ' does not have the SHA-256 in downloads.list')
            sys.exit(1)
    shutil.copy(path, os.path.join(content, 'roms', name))
roms = set(os.listdir(os.path.join(content, 'roms')))
for entry in cores:
    staged = os.path.join(build_directory, 'ports', '*', 'stage', 'usr', 'local', 'lib', 'libretro',
                          entry['core'] + '_libretro.so')
    for path in glob.glob(staged):
        destination = os.path.join(content, 'cores', os.path.basename(path))
        if not os.path.exists(destination):
            shutil.copy(path, destination)
content_mib = int(subprocess.run(['du', '-sm', content], capture_output=True, text=True).stdout.split()[0])
content_disk = os.path.join(work, 'content.img')
subprocess.run(['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'RETROTEST', '-d', content, '-E', 'root_owner=0:0',
                content_disk, str(content_mib + content_mib // 4 + 64) + 'M'], check=True)
shutil.rmtree(content)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '3G', '-smp', '4',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-drive', 'if=none,id=content,format=raw,cache=unsafe,file=' + content_disk,
    '-device', 'virtio-blk-pci,drive=content',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
received = bytearray()


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def give_up(message):
    save_log()
    print('LIBRETRO CORES TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
    qemu.kill()
    sys.exit(1)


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
    give_up('QEMU did not start (errors in ' + os.path.join(work, 'qemu-errors.log') + ')')


serial_in = open_serial_input()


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
        if qemu.poll() is not None:
            return False
    return False


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.005)
    except BrokenPipeError:
        give_up('QEMU ended during the test')


marker_number = 0


def shell(command, seconds=120):
    """Runs command on the serial shell; what it printed."""
    global marker_number
    marker_number += 1
    marker = 'STEP%d' % marker_number
    start = len(received)
    type_on_serial(command.encode() + b'; m=DONE; echo ' + marker.encode() + b' $m\r')
    finished = wait_for(marker + ' DONE', seconds, start)
    output = bytes(received[start:]).decode(errors='replace').replace('\r', '')
    if not finished:
        output += '\n(no end after %d seconds)' % seconds
    return output


results = []


def check(name, condition, detail=''):
    results.append((name, bool(condition)))
    print(('ok   ' if condition else 'FAIL ') + name)
    if not condition and detail:
        print('  ' + detail.strip()[-3000:].replace('\n', '\n  '))
    sys.stdout.flush()


if not wait_for('fpos:/$ ', 180):
    give_up('the shell did not start')

# Where the content disk is mounted. Only a folder the guest says exists
# counts: boot messages can split the echoed command line.
volume = ''
listing = ''
deadline = time.time() + 60
while not volume and time.time() < deadline:
    listing = shell('for d in /volumes/* /disk*; do if test -x $d/libretro-run; then echo RUN-AT=$d; fi; done', 30)
    for match in re.finditer(r'RUN-AT=(/\S+)', listing):
        if '$' not in match.group(1):
            volume = match.group(1)
            break
    if not volume:
        time.sleep(1)
if not volume:
    give_up('the content disk is not mounted: ' + listing)
installed = shell('ls /usr/local/lib/libretro ' + volume + '/cores', 30)

new_hashes = {}
skipped = []
for entry in cores:
    core_file = entry['core'] + '_libretro.so'
    if entry['content'] not in roms and entry['content'] != '-' and not entry['content'].startswith('/'):
        skipped.append(entry['core'])
        print('skip ' + entry['core'] + ' (no ' + entry['content'] + ')')
        continue
    where = shell('for f in /usr/local/lib/libretro/' + core_file + ' ' + volume + '/cores/' + core_file +
                  '; do if test -f $f; then echo CORE-AT=$f; fi; done', 30)
    match = re.search(r'CORE-AT=(/\S+\.so)', where)
    if not match:
        skipped.append(entry['core'])
        print('skip ' + entry['core'] + ' (not built)')
        continue
    core_path = match.group(1)
    label = entry['core'] + ' ' + run_name(entry)
    arguments = [volume + '/libretro-run', core_path]
    if 'info' in entry['checks']:
        arguments.append('--info')
    else:
        if entry['content'].startswith('/'):
            arguments.append(entry['content'])      # a file of the system disk
        elif entry['content'] != '-':
            arguments.append(volume + '/roms/' + entry['content'])
        arguments += ['-n', str(entry['frames']), '-s', volume + '/system', '-S', '/tmp/libretro-saves']
        if entry['input']:
            arguments += ['-i', entry['input']]
        for option in entry['options']:
            arguments += ['-o', option]
        if 'state' in entry['checks']:
            arguments.append('--state-check')
    output = shell(' '.join(arguments) + ' 2>&1', 600)
    passed = 'libretro-run: result: ok' in output
    check(label + ': runs', passed, output)
    if not passed or 'info' in entry['checks']:
        continue
    frame = re.search(r'libretro-run: frame: (\d+)x(\d+) hash ([0-9a-f]{16}) colors (\d+) shown (\d+) (\w+)', output)
    sound = re.search(r'libretro-run: sound: (\d+) frames hash ([0-9a-f]{16}) peak (\d+)', output)
    check(label + ': a picture', frame and frame.group(6) == 'picture', output)
    if 'sound' in entry['checks']:
        check(label + ': sound', sound and int(sound.group(3)) > 64, output)
    if 'state' in entry['checks']:
        check(label + ': save state', 'libretro-run: state: ok' in output, output)
    if 'opengl' in entry['checks']:
        check(label + ': drawn with OpenGL', re.search(r'libretro-run: rendering: OpenGL', output) is not None and
              'libretro-run: renderer: llvmpipe' in output, output)
    if frame:
        key = (entry['core'], run_name(entry))
        if key in expected:
            check(label + ': the expected frame', frame.group(3) == expected[key],
                  'frame %s, expected %s' % (frame.group(3), expected[key]))
        else:
            print('new  ' + label + ': frame ' + frame.group(3) + ' (not in expected-frames.txt yet)')
        new_hashes[key] = frame.group(3)

type_on_serial(b'poweroff\r')
qemu_ended = True
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu_ended = False
    qemu.kill()
save_log()

failed = [name for name, passed in results if not passed]
if recording:
    failed_cores = {name.split(' ')[0] for name in failed}
    merged = dict(expected)
    for key, value in new_hashes.items():
        if key[0] not in failed_cores:
            merged[key] = value
    with open(expected_file, 'w', encoding='utf-8') as stream:
        stream.write('# The last frame each core shows of its content (scripts/test-libretro-cores.py):\n'
                     '# core content[options] hash. LIBRETRO_TEST_RECORD=1 rewrites it from a verified run.\n')
        for (core, content_name), value in sorted(merged.items()):
            stream.write('%s %s %s\n' % (core, content_name, value))
if skipped:
    print('skipped (not built or no content): ' + ' '.join(skipped))
if failed or not qemu_ended:
    print('LIBRETRO CORES TEST FAILED: %d of %d checks failed%s (serial log in %s)' %
          (len(failed), len(results), '' if qemu_ended else ', poweroff did not end the machine', serial_log))
    sys.exit(1)
print('LIBRETRO CORES TEST PASSED: %d checks' % len(results))
