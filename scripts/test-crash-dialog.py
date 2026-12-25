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
Crash dialog test: boots the system in its graphical mode (KVM, the
session of user logged in automatically, root on the serial console)
and makes programs go wrong on purpose (userland/tests/crashtest.pas),
checking what the desktop says in /var/log/session.log
(Desktop.CrashDialogs) and what the log service keeps in /var/crash:

  * a desktop program's fault brings the dialog up, named, with the
    reason in plain words (a null pointer);
  * Details shows the back trace with the faulting routine's name;
  * Save report writes the file (the name the dialog offers, Enter);
  * Restart starts it again with its arguments, and its crashing again
    at once is noticed ("keeps stopping");
  * a system service's crash (a second service manager running a
    crashing service) gives a notification, no dialog;
  * a program without an exception dispatcher (the kernel's own record)
    gives the same dialog;
  * a program ended for memory gets its own reason;
  * /var/crash holds the reports, and the Control Panel's Problem
    Reports page lists them.

Screen dumps (PNG where PIL is there) are kept in
build/<arch>/crash-dialog-test.

    test-crash-dialog.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed. CRASH_DIALOG_TEST_LOG prints the
session log at the end; CRASH_DIALOG_MEMORY sets the guest's memory
(3G at most).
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
work = os.path.join(build_directory, 'crash-dialog-test')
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
    ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'kvm', '-cpu', 'host',
     '-m', os.environ.get('CRASH_DIALOG_MEMORY', '2G'), '-smp', '4',
     '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
     '-drive', 'if=pflash,format=raw,file=vars.fd',
     '-drive', 'format=raw,file=fat:rw:esp',
     '-drive', 'format=raw,file=system.img',
     '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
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
        time.sleep(0.005)


step = 0


def run(command, seconds=60):
    """Runs command in the root shell on the serial console; its output."""
    global step
    step += 1
    marker = 'STEP%d' % step
    start = len(received)
    joiner = b' ' if command.rstrip().endswith('&') else b'; '
    type_on_serial(command.encode() + joiner + b'm=DONE; echo ' + marker.encode() + b' $m\r')
    wait_for(marker + ' DONE', seconds, start)
    text = received[start:].decode('utf-8', 'replace').replace('\r', '')
    lines = text.split('\n')
    return '\n'.join(line for line in lines[1:] if marker not in line)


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


def click(x, y):
    qmp('input-send-event', {'events': [
        {'type': 'abs', 'data': {'axis': 'x', 'value': int(x * 32767 / (SCREEN_WIDTH - 1))}},
        {'type': 'abs', 'data': {'axis': 'y', 'value': int(y * 32767 / (SCREEN_HEIGHT - 1))}}]})
    time.sleep(0.2)
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': True, 'button': 'left'}}]})
    time.sleep(0.06)
    qmp('input-send-event', {'events': [{'type': 'btn', 'data': {'down': False, 'button': 'left'}}]})
    time.sleep(0.6)


def screenshot(name):
    monitor('screendump ' + name + '.ppm')
    time.sleep(1.5)


def session_lines():
    """The session log's lines about crashes (the whole log is too long
    to read over the serial line again and again)."""
    # Kernel messages on the console come between ("[crash] ..."): only
    # the desktop's and the test program's lines count.
    return [line for line in run('grep crash /var/log/session.log', 30).splitlines()
            if re.match(r'(crash-|crash: |place crash-|crashtest )', line)]


def wait_line(pattern, seconds=20, after=0):
    """The first session log line from index after matching pattern (a
    search), and its index; (None, -1) if none came in time."""
    deadline = time.time() + seconds
    while True:
        found = session_lines()
        for index in range(after, len(found)):
            match = re.search(pattern, found[index])
            if match:
                return match, index
        if time.time() > deadline:
            return None, -1
        time.sleep(1)


def place(name, after=0):
    """The last place NAME said from index after: (x, y)."""
    result = None
    for line in session_lines()[after:]:
        match = re.search(r'place ' + re.escape(name) + r' (-?\d+) (-?\d+)', line)
        if match:
            result = (int(match.group(1)), int(match.group(2)))
    return result


def as_user(command):
    return run('su user -c "%s"' % command.replace('"', '\\"'))


def test_crashes():
    # --- A desktop program reads memory at 0 ----------------------------
    mark = len(session_lines())
    as_user('crashtest --after 1500 > /tmp/ct1.log 2>&1 &')
    dialog, index = wait_line(r'crash-dialog (\S+) pid (\d+): (.*)', 30, mark)
    check(dialog is not None, 'a desktop program that faults brings the crash dialog up')
    if dialog is None:
        print(run('cat /tmp/ct1.log; ls -l /var/crash'))
        return
    check(dialog.group(1) == 'Crashtest' and dialog.group(3) == 'Crashtest has stopped working',
          'the dialog names the program (%s)' % dialog.group(0))
    shown = index
    reason, _ = wait_line(r'crash-reason (.*)', 5, index)
    check(reason is not None and 'null pointer' in reason.group(1) and '0x0' in reason.group(1),
          'the reason is in plain words (%s)' % (reason.group(1) if reason else 'none said'))
    time.sleep(1)
    screenshot('dialog')
    # Details: the back trace names the routine that faulted.
    details = place('crash-details', index)
    check(details is not None, 'the dialog says where its buttons are')
    if details is None:
        return
    mark = len(session_lines())
    click(*details)
    trace, _ = wait_line(r'crash-backtrace (\d+) frames:(.*)', 10, mark)
    check(trace is not None and 'CRASHTESTREADNULLPOINTER' in trace.group(2).upper(),
          'Details shows a back trace with the faulting routine (%s)' % (trace.group(0) if trace else 'none'))
    check(trace is not None and 'CRASHTESTNESTEDCALL' in trace.group(2).upper(), 'and its callers')
    time.sleep(1)
    screenshot('details')
    # Save report: the dialog offers a name in Documents; Enter saves it.
    save = place('crash-save', shown)
    mark = len(session_lines())
    click(*save)
    time.sleep(2)
    screenshot('save-dialog')
    key('ret')
    saved, _ = wait_line(r'crash-saved (\S+)', 10, mark)
    check(saved is not None, 'Save report writes the file (%s)' % (saved.group(1) if saved else 'nothing said'))
    if saved:
        text = run('cat "%s"' % saved.group(1))
        check('Problem report: Crashtest stopped working' in text and 'CRASHTESTREADNULLPOINTER' in text.upper(),
              'the report holds the heading and the back trace')
        check('Kind: exception' in text or 'Kind: fault' in text, 'and the raw record')
    # Restart: the program comes back with its arguments, crashes again at
    # once, and the dialog says it keeps stopping.
    restart = place('crash-restart', shown)
    mark = len(session_lines())
    click(*restart)
    restarted, _ = wait_line(r'crash-restart (\S+) pid (\d+): (.*)', 10, mark)
    check(restarted is not None and '--after 1500' in restarted.group(3),
          'Restart starts it again with its arguments (%s)' % (restarted.group(0) if restarted else 'no restart'))
    check(wait_line(r'crashtest window \d+ up', 15, mark)[0] is not None, 'its window comes up again')
    again, index = wait_line(r'crash-dialog (\S+) pid (\d+): (.*)', 20, mark)
    check(again is not None and 'keeps stopping' in again.group(3),
          'crashing again after a restart is noticed (%s)' % (again.group(0) if again else 'no dialog'))
    time.sleep(1)
    screenshot('keeps-stopping')
    close = place('crash-close', index)
    mark = len(session_lines())
    click(*close)
    check(wait_line(r'crash-dialog closed', 10, mark)[0] is not None, 'Close closes the dialog')

    # --- A system service crashes: a notification, no dialog -------------
    run('mkdir -p /tmp/crashsvc; printf "description = crashes\\nprogram = /bin/crashtest\\n'
        'arguments = --console --after 500\\nmodes = test\\nrestart = never\\n" > /tmp/crashsvc/crasher.service')
    mark = len(session_lines())
    run('servicemanager --mode test --directory /tmp/crashsvc --port crashtest > /tmp/sm.log 2>&1 &')
    notice, _ = wait_line(r'crash-notification service crashtest', 20, mark)
    check(notice is not None, 'a system service that crashes gives a notification')
    time.sleep(3)
    later = session_lines()[mark:]
    check(not any('crash-dialog ' in line and 'closed' not in line for line in later), 'and no dialog')
    screenshot('service-notification')
    run('kill %1; wait')

    # --- No exception dispatcher: the kernel's own record ----------------
    mark = len(session_lines())
    as_user('crashtest --raw --after 1000 > /tmp/ct2.log 2>&1 &')
    raw, index = wait_line(r'crash-dialog (\S+) pid (\d+): (.*)', 30, mark)
    reason, _ = wait_line(r'crash-reason (.*)', 5, max(index, mark))
    check(raw is not None and reason is not None and 'null pointer' in reason.group(1),
          'a fault the kernel ends brings the dialog with its reason (%s)' % (reason.group(1) if reason else 'none'))
    if raw:
        details = place('crash-details', index)
        mark = len(session_lines())
        click(*details)
        trace, _ = wait_line(r'crash-backtrace (\d+) frames:(.*)', 10, mark)
        check(trace is not None and 'CRASHTESTREADNULLPOINTER' in trace.group(2).upper(),
              'the kernel\'s back trace names the routine (%s)' % (trace.group(0) if trace else 'none'))
        click(*place('crash-close', index))

    # --- Out of memory ---------------------------------------------------
    mark = len(session_lines())
    as_user('crashtest --oom --after 500 > /tmp/ct3.log 2>&1 &')
    oom, index = wait_line(r'crash-dialog (\S+) pid (\d+): (.*)', 120, mark)
    reason, _ = wait_line(r'crash-reason (.*)', 5, max(index, mark))
    check(oom is not None and reason is not None and 'ran out of memory' in reason.group(1),
          'a program ended for memory gets its own reason (%s)' % (reason.group(1) if reason else 'none'))
    time.sleep(1)
    screenshot('out-of-memory')
    if oom:
        click(*place('crash-close', index))

    # --- The history ------------------------------------------------------
    listing = run('ls /var/crash')
    kept = re.findall(r'\S+\.crash', listing)
    check(len(kept) >= 4, 'the log service keeps the reports in /var/crash (%d)' % len(kept))
    # The Control Panel's Problem Reports page lists the user's.
    as_user('controlpanel problems > /tmp/cp.log 2>&1 &')
    listed = None
    for _ in range(20):
        listed = re.search(r'problem reports (\d+)', run('cat /tmp/cp.log'))
        if listed:
            break
        time.sleep(1)
    check(listed is not None and int(listed.group(1)) >= 3,
          'the Control Panel lists the problem reports (%s)' % (listed.group(0) if listed else 'nothing said'))
    time.sleep(2)
    screenshot('problem-reports')


try:
    started = wait_for('fpos login: ', 180)
    check(started, 'a login prompt on the serial console')
    if not started:
        raise SystemExit(1)
    type_on_serial(b'root\r')
    wait_for('Password: ', 10)
    type_on_serial(b'root\r')
    check(wait_for('fpos:/$ ', 15), 'root logs in on the serial console')
    ready = False
    for _ in range(90):
        if 'desktop: ready' in run('grep "desktop: ready" /var/log/session.log', 30):
            ready = True
            break
        time.sleep(1)
    check(ready, 'the desktop is up')
    time.sleep(3)
    test_crashes()
    if failures or os.environ.get('CRASH_DIALOG_TEST_LOG'):
        print('\n'.join(session_lines())[-6000:])
finally:
    qemu.kill()
    qemu.wait()
    serial_log.close()

for name in ('dialog', 'details', 'save-dialog', 'keeps-stopping', 'service-notification', 'out-of-memory',
             'problem-reports'):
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
print('test-crash-dialog: every check passed')
