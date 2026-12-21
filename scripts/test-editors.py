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
Editors test: Vim (ports/editors/vim) and UTF-8 for C programs in the
guest. The system boots in text mode with root on the serial console
(KVM), TERM=console, and keys are typed into the editors over the
serial line:

  - the C.UTF-8 locale: LANG=C.UTF-8 in the login's environment, ctest's
    locale group (setlocale(LC_ALL, "") gives UTF-8, mbrtowc decodes,
    wcwidth of a CJK ideograph is 2, ...);
  - vi (a link to vim) on the console: text inserted, a search, dd and
    p, an undo, :wq, and the file's exact contents checked;
  - a UTF-8 file (é and 日本) shown by vim and by nano: the characters
    come out on the terminal as UTF-8, not as escapes;
  - git commit with core.editor=vim: the message typed in vim;
  - background lists of the system shell (a compound command ending in
    '&' runs in a shell of its own while the next command runs);
  - vim over the system's ssh with a pseudo-terminal (ssh -t): the
    session's terminal made 20 by 60 while vim runs (from a background
    compound command), vim draws itself again at the new size
    (SIGWINCH), text is typed and the file saved.

    test-editors.py <esp-directory> <system-disk-image>

EDITORS_TEST_SHELL runs commands (separated by ";;") first and prints
what they print. Prints "EDITORS TEST PASSED" and exits with 0 when
every check passed (and when the system disk has no vim: the ports
need the C toolchain).
"""
import os
import re
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
work = os.path.abspath(os.path.join(build_directory, 'editors-test'))
image_root = os.path.join(build_directory, 'ports', 'image-root')
if not os.path.exists(os.path.join(image_root, 'usr', 'local', 'bin', 'vim')):
    print('EDITORS TEST PASSED: skipped, the system disk has no vim (the ports need the C toolchain)')
    sys.exit(0)

shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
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

serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '2G', '-smp', '4',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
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
    print('EDITORS TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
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
    data = text if isinstance(text, bytes) else text.encode()
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if data in received[start:]:
            return True
        if qemu.poll() is not None:
            return False
    return False


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.003)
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


def editor_step(name, command, actions, expected=None, seconds=180):
    """command run in the guest while keys are typed into it (a
    full-screen program on the serial line): actions are (keys, text)
    pairs carried out in turn - the keys typed, then the text (str or
    bytes) waited for in what came after them (None: a pause). Passes
    when every text came, the command ended with status 0 and every
    expected text appears in what it printed after the program. Returns
    the output from the start, as bytes."""
    global marker_number
    marker_number += 1
    marker = 'STEP%d' % marker_number
    tag = 'OK-' + name.replace(' ', '-')
    start = len(received)
    type_on_serial(('( ' + command + ' ) && echo ' + tag + '; m=DONE; echo ' + marker + ' $m\r').encode())
    missing = []
    for keys, text in actions:
        position = len(received)
        if keys:
            type_on_serial(keys)
        if text is None:
            collect(1.0)
        elif wait_for(text, 60, position):
            collect(0.5)
        else:
            missing.append(text)
            break
    finished = wait_for(marker + ' DONE', seconds, start)
    raw = bytes(received[start:])
    output = raw.decode(errors='replace').replace('\r', '')
    if not finished:
        output += '\n(no end after %d seconds)' % seconds
    after = output.split('echo ' + tag, 1)[-1]
    passed = not missing and tag in after
    for text in expected or []:
        passed = passed and text in after
    detail = output[-3000:]
    if missing:
        detail = 'never came: %r\n' % missing[0] + detail
    check(name, passed, detail)
    return raw


def step(name, command, expected=None, seconds=180):
    """command run in the guest; passes when it ends with status 0 (and
    every expected text appears)."""
    output = shell('( ' + command + ' ) && echo OK-"' + name.replace(' ', '-') + '"', seconds)
    passed = ('OK-' + name.replace(' ', '-')) in output.split('echo OK-', 1)[-1]
    for text in expected or []:
        passed = passed and text in output
    check(name, passed, output)
    return output


if not wait_for('fpos:/$ ', 180):
    give_up('the shell did not start')

for command in [c for c in os.environ.get('EDITORS_TEST_SHELL', '').split(';;') if c]:
    print('$ ' + command + '\n' + shell(command, 300))

ESCAPE, CTRL_X = b'\x1b', b'\x18'
E_ACUTE, NIHON = 'é'.encode(), '日本'.encode()

# The port and UTF-8 for C programs.
step('vim and vi', 'vim --version | head -n 1 && ls -l /usr/local/bin/vi && pkg test vim && pkg verify vim',
     ['VIM - Vi IMproved 9.2', 'vi -> vim'])
step('LANG is C.UTF-8', 'echo "lang=$LANG"', ['lang=C.UTF-8'])
step('ctest locale', '/usr/bin/ctest locale', ['ctest: locale:', 'passed', 'all'])
shell('rm -rf /tmp/ed; mkdir -p /tmp/ed')

# vi on the console: insert three lines, search, dd and p, x undone by
# u, :wq. Enter comes as the carriage return a terminal sends.
editor_step('vi: insert, search, dd, p, undo, :wq',
            'vi /tmp/ed/v.txt && tr "\\n" , < /tmp/ed/v.txt && echo',
            [(None, '[New]'), (b'ione\rtwo\rthree' + ESCAPE, None),
             (b'gg/two\r', None), (b'dd', None), (b'p', None), (b'x', None), (b'u', None),
             (b':wq\r', 'written')],
            ['one,three,two,'])
step('the file is exactly what was typed', 'od -c /tmp/ed/v.txt | head -n 3 && wc -c < /tmp/ed/v.txt',
     ['14'])

# A UTF-8 file in vim (without any vimrc: the encoding comes from the
# locale) and in nano: the characters reach the terminal as UTF-8.
shell("printf 'caf\\303\\251 \\346\\227\\245\\346\\234\\254\\n' > /tmp/ed/u.txt")
output = editor_step('vim shows UTF-8 text', 'vim -u NONE -c "set nocompatible" /tmp/ed/u.txt',
                     [(None, b'caf' + E_ACUTE), (b':echo "enc=" . &encoding\r', 'enc=utf-8'), (b':q\r', None)])
check('vim drew é and 日本 as UTF-8', b'caf' + E_ACUTE in output and NIHON in output and b'<e9>' not in output
      and b'<c3>' not in output,
      output[-1500:].decode(errors='replace'))
output = editor_step('nano shows UTF-8 text', 'nano /tmp/ed/u.txt',
                     [(None, 'GNU nano 9.4'), (None, None), (CTRL_X, None)])
check('nano drew é and 日本 as UTF-8', b'caf' + E_ACUTE + b' ' + NIHON in output,
      output[-1500:].decode(errors='replace'))

# git's editor set to vim.
step('a repository for vim', 'export HOME=/tmp/ed/home GIT_PAGER=cat; mkdir -p $HOME && '
     'git config --global user.name "Guest User" && git config --global user.email guest@example.com && '
     'cd /tmp/ed && git init -q -b main repo && cd repo && echo one > a.txt && git add a.txt && '
     'git commit -q -m first && git log --oneline', ['first'])
editor_step('git commit in vim',
            'cd /tmp/ed/repo && echo two >> a.txt && git -c core.editor=vim commit -q -a && git log -1 --format=%s',
            [(None, 'COMMIT_EDITMSG'), (b'ggiCommit typed in vim' + ESCAPE, None), (b':wq\r', None)],
            ['Commit typed in vim'])

# The shell's background lists: a compound command, an and-or list, a
# function and a builtin end in '&' and run in shells of their own, so
# the next command runs first; what they change stays theirs. (The words
# printed are made from $s, so the typed command line does not hold
# them.)
output = step('background compound commands',
              'cd / && s=-x && x=outer && f() { echo function-ran$s; }; '
              '{ sleep 1; echo group-done$s; } & echo after-group$s; wait; '
              '( x=inner; echo in-$x$s ) & wait; echo out-$x$s; '
              'sleep 1 && echo and-or-done$s & echo after-and-or$s; wait; '
              'f & wait; cd /tmp & wait; echo cwd-$(pwd)$s')
order = ['after-group-x', 'group-done-x', 'in-inner-x', 'out-outer-x', 'after-and-or-x', 'and-or-done-x',
         'function-ran-x', 'cwd-/-x']
places = [output.find(word) for word in order]
check('background lists ran in order, in shells of their own',
      -1 not in places and places == sorted(places), 'found at %r' % places)

# vim over ssh with a pseudo-terminal: the session's terminal is made 20
# by 60 once vim runs (a background compound command in the session's
# shell: stty on its terminal), so vim, the foreground, gets SIGWINCH
# and draws its screen again within 20 rows and 60 columns.
step('ssh key', 'mkdir -p /.ssh && rm -f /.ssh/id_ed25519 /.ssh/id_ed25519.pub && '
     'ssh-keygen -q -t ed25519 -N "" -f /.ssh/id_ed25519 && cat /.ssh/id_ed25519.pub >> /.ssh/authorized_keys && '
     'HOME=/ ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@127.0.0.1 echo ssh-ready',
     ['ssh-ready'], 120)
output = editor_step('vim over ssh, resized',
                     'HOME=/ ssh -t -o BatchMode=yes root@127.0.0.1 '
                     '"{ until pgrep vim > /dev/null; do sleep 1; done; sleep 3; stty rows 20 cols 60 < /dev/tty; } & '
                     'vim /tmp/ed/s.txt" && cat /tmp/ed/s.txt',
                     [(None, '[New]'), (None, None), (None, None), (None, None), (None, None), (None, None),
                      (None, None), (None, None),
                      (b'iTyped over ssh' + ESCAPE, None), (b':wq\r', 'written')],
                     ['Typed over ssh'], 300)
redrawn = output.split(b'\x1b[2J')
after_resize = redrawn[-1] if len(redrawn) > 1 else b''
places = [(int(row), int(column)) for row, column in re.findall(rb'\x1b\[(\d+);(\d+)H', after_resize)]
check('vim took the new size (SIGWINCH)',
      places and max(row for row, _ in places) <= 20 and max(column for _, column in places) <= 60 and
      max(row for row, _ in places) >= 18,
      'cursor placed at %r after the last clear' % places[:40])

type_on_serial(b'poweroff\r')
qemu_ended = True
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu_ended = False
    qemu.kill()
save_log()

failed = [name for name, passed in results if not passed]
if failed or not qemu_ended:
    print('EDITORS TEST FAILED: %d of %d checks failed%s (serial log in %s)' %
          (len(failed), len(results), '' if qemu_ended else ', poweroff did not end the machine', serial_log))
    sys.exit(1)
print('EDITORS TEST PASSED: %d checks' % len(results))
