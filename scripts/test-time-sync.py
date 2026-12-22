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
Time sync test: the timesync service (on by default) and a battery
backed clock that keeps local time (Time/HardwareClockLocalTime), in
the guest booted in text mode with root on the serial console (KVM).

The system disk's TimeSync.settings is written first (debugfs) to ask
only 10.0.2.2 at a port nothing answers on: with the build machine's
internet QEMU's user network would reach pool.ntp.org, which would
correct the clocks this test looks at. The build machine runs a small
SNTP server of this script's (127.0.0.1, which the guest reaches as
10.0.2.2), its clock 3000 s ahead of the build machine's.

Two boots:

  1. QEMU's clock in UTC (-rtc base=utc), the setting off: the clock is
     right; timesync runs, the boot did not wait for it, and a server
     that never answers is said once in its log however often it is
     asked; pointed at the SNTP server it steps the clock once (the
     step and its size in the log) and later sleeps still last as
     long as they should.
  2. QEMU's clock in local time (-rtc base=localtime, TZ=America/Chicago
     for QEMU): with the setting off the clock is 6 hours slow (5 in
     summer), as on a machine that starts Windows too; timezone
     America/Chicago and --hardware-clock local move it right at once;
     after a restart (QEMU's clock running on) it is right from the
     start; a step by timesync is written into the clock in local time,
     so after another restart, with no server answering, the clock
     still shows the stepped time; --hardware-clock utc takes it back.

    test-time-sync.py <esp-directory> <system-disk-image>

Prints "TIME SYNC TEST PASSED" and exits with 0 when every check passed.
"""
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
work = os.path.abspath(os.path.join(build_directory, 'time-sync-test'))
SERVER_AHEAD = 3000.0
NTP_TO_UNIX = 2208988800

shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
system_image = os.path.join(work, 'system.img')
subprocess.run(['cp', '--sparse=always', system_disk, system_image], check=True)


def free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


silent_port = free_udp_port()


def time_sync_settings(port):
    return ('# Written by the time sync test.\nEnabled = true\nServers = ["10.0.2.2:%d"]\n'
            'StepThresholdMilliseconds = 128\nMinimumPollSeconds = 64\nMaximumPollSeconds = 1024\n' % port)


settings_file = os.path.join(work, 'TimeSync.settings')
with open(settings_file, 'w') as settings:
    settings.write(time_sync_settings(silent_port))
debugfs = shutil.which('debugfs') or '/usr/sbin/debugfs'


def first_partition_offset(image):
    """The byte offset of the GPT disk's first partition (the system
    volume)."""
    with open(image, 'rb') as disk:
        disk.seek(512)
        header = disk.read(92)
        if header[:8] != b'EFI PART':
            return 0
        entries_lba = struct.unpack_from('<Q', header, 72)[0]
        disk.seek(entries_lba * 512)
        entry = disk.read(128)
        return struct.unpack_from('<Q', entry, 32)[0] * 512


volume = '%s?offset=%d' % (system_image, first_partition_offset(system_image))
commands = os.path.join(work, 'debugfs-commands')
with open(commands, 'w') as script:
    script.write('cd /etc/settings\nrm TimeSync.settings\nwrite %s TimeSync.settings\n'
                 'sif TimeSync.settings uid 0\nsif TimeSync.settings gid 0\n'
                 'sif TimeSync.settings mode 0100644\n' % settings_file)
subprocess.run([debugfs, '-w', '-f', commands, volume], check=True, capture_output=True)
written = subprocess.run([debugfs, '-R', 'cat /etc/settings/TimeSync.settings', volume], capture_output=True,
                         text=True).stdout
if '10.0.2.2:%d' % silent_port not in written:
    print('TIME SYNC TEST FAILED: the system disk\'s TimeSync.settings could not be written')
    sys.exit(1)


# The SNTP server: answers every request with its clock, SERVER_AHEAD
# seconds ahead of the build machine's.
def ntp_timestamp(unix_seconds):
    seconds = int(unix_seconds) + NTP_TO_UNIX
    fraction = int((unix_seconds - int(unix_seconds)) * (1 << 32))
    return ((seconds & 0xFFFFFFFF) << 32) | (fraction & 0xFFFFFFFF)


server_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
server_socket.bind(('127.0.0.1', 0))
server_socket.settimeout(0.5)
server_port = server_socket.getsockname()[1]
server_answers = []
server_running = True


def serve_time():
    while server_running:
        try:
            request, peer = server_socket.recvfrom(512)
        except socket.timeout:
            continue
        except OSError:
            return
        received = time.time() + SERVER_AHEAD
        if len(request) < 48:
            continue
        header = struct.pack('!BBbb', (0 << 6) | (4 << 3) | 4, 2, 6, -20)
        root = struct.pack('!II', 0, 0) + b'\x7f\x00\x00\x01'
        packet = (header + root + struct.pack('!Q', ntp_timestamp(received - 60)) + request[40:48] +
                  struct.pack('!Q', ntp_timestamp(received)) +
                  struct.pack('!Q', ntp_timestamp(time.time() + SERVER_AHEAD)))
        server_socket.sendto(packet, peer)
        server_answers.append(peer)


threading.Thread(target=serve_time, daemon=True).start()

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))
accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')

qemu = None
serial_in = None
serial_out = None
received = bytearray()
serial_log = os.path.join(work, 'serial.log')
results = []


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def stop_qemu():
    if qemu is not None and qemu.poll() is None:
        qemu.kill()
        qemu.wait()


def give_up(message):
    global server_running
    save_log()
    print('TIME SYNC TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
    stop_qemu()
    server_running = False
    sys.exit(1)


def start_qemu(rtc_base, time_zone, name):
    """Boots the guest; returns once the shell is there."""
    global qemu, serial_in, serial_out
    for suffix in ('.in', '.out'):
        path = os.path.join(work, 'serial' + suffix)
        if os.path.exists(path):
            os.remove(path)
        os.mkfifo(path)
    environment = dict(os.environ, TZ=time_zone)
    qemu = subprocess.Popen([
        'qemu-system-x86_64', '-machine', 'q35',
        *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
        '-m', '2G', '-smp', '2',
        '-rtc', 'base=' + rtc_base,
        '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
        '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
        '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
        '-drive', 'format=raw,file=' + system_image,
        '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
        '-serial', 'pipe:' + os.path.join(work, 'serial'),
        '-display', 'none'],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, env=environment,
        stderr=open(os.path.join(work, 'qemu-errors-%s.log' % name), 'wb'))
    serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
    deadline = time.time() + 60
    serial_in = None
    while serial_in is None and time.time() < deadline:
        if qemu.poll() is not None:
            break
        try:
            descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(descriptor, True)
            serial_in = os.fdopen(descriptor, 'wb', buffering=0)
        except OSError:
            time.sleep(0.1)
    if serial_in is None:
        give_up('QEMU did not start')
    wait_for_shell(len(received))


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


def wait_for_shell(start):
    if not wait_for('fpos:/$ ', 180, start):
        give_up('the shell did not start')
    collect(0.5)


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.003)
    except BrokenPipeError:
        give_up('QEMU ended during the test')


marker_number = 0


def shell(command, seconds=60):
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


def check(name, condition, detail=''):
    results.append((name, bool(condition)))
    print(('ok   ' if condition else 'FAIL ') + name)
    if not condition and detail:
        print('  ' + detail.strip()[-3000:].replace('\n', '\n  '))
    sys.stdout.flush()


def guest_clock_offset():
    """The guest's clock less the build machine's, in seconds (asked
    again if the services' lines on the serial console mangled the
    answer)."""
    output = ''
    for attempt in range(3):
        output = shell('echo GUEST-NOW=$(date +%s)')
        now = time.time()
        match = re.search(r'GUEST-NOW=(\d{10})\n', output)
        if match:
            return int(match.group(1)) - now, output
        time.sleep(1)
    return None, output


def check_clock(name, expected, tolerance=15):
    offset, output = guest_clock_offset()
    check('%s (%s s from the build machine, wanted %d)' % (name, 'none' if offset is None else '%+.0f' % offset,
                                                           expected),
          offset is not None and abs(offset - expected) <= tolerance, output)


def restart_guest():
    start = len(received)
    type_on_serial(b'reboot\r')
    wait_for_shell(start)
    # The services start around the new shell: let them settle, so a
    # line typed is not lost among theirs.
    collect(3)


def write_servers(port):
    """The guest's TimeSync.settings asks only 10.0.2.2:port."""
    shell("echo 'Enabled = true' > /etc/settings/TimeSync.settings && "
          "echo 'Servers = [\"10.0.2.2:%d\"]' >> /etc/settings/TimeSync.settings" % port)


def step_count():
    output = shell('echo STEPS=$(grep -c "stepped the clock" /var/log/timesync.log)')
    match = re.search(r'STEPS=(\d+)', output)
    return int(match.group(1)) if match else 0


def wait_for_step(before, seconds=90):
    """Waits until timesync's log has more steps than before."""
    deadline = time.time() + seconds
    output = ''
    while time.time() < deadline:
        output = shell('grep "stepped the clock" /var/log/timesync.log')
        if step_count() > before:
            return True, output
        time.sleep(2)
    return False, output


# Chicago's offset now: UTC-5 in summer, UTC-6 in winter.
previous_zone = os.environ.get('TZ')
os.environ['TZ'] = 'America/Chicago'
time.tzset()
chicago_offset = time.localtime().tm_gmtoff
if previous_zone is None:
    del os.environ['TZ']
else:
    os.environ['TZ'] = previous_zone
time.tzset()
chicago_text = '%s%02d%02d' % ('-' if chicago_offset < 0 else '+', abs(chicago_offset) // 3600,
                               abs(chicago_offset) % 3600 // 60)

# 1. QEMU's clock in UTC.
start_qemu('utc', 'UTC', 'utc')
check_clock('a clock in UTC read right', 0)
output = shell('timezone --clock')
check('timesync is on by default and runs', 'time synchronization: on (the timesync service is running)' in output,
      output)
check('the hardware clock keeps UTC by default', 'hardware clock: UTC' in output, output)
# Polls at 2, 4, 8 and 16 s after the first (each 4 requests of 2 s).
time.sleep(40)
output = shell('cat /var/log/timesync.log; echo PROBLEMS=$(grep -c "no answer" /var/log/timesync.log)')
check('a server that never answers is said once', 'PROBLEMS=1' in output, output)
write_servers(server_port)
steps_before = step_count()
shell('service restart timesync')
stepped, output = wait_for_step(steps_before)
check('timesync steps the clock to the server', stepped and len(server_answers) > 0, output)
check_clock('the clock is the server''s', SERVER_AHEAD, 5)
output = shell('grep "stepped the clock" /var/log/timesync.log')
check('the step is in the log once, with its size',
      len(re.findall(r'stepped the clock by 300\d\.\d+ s', output)) == 1 and steps_before == 0, output)
# The kernel's log is on the serial line too (the clock was a second or
# two slow before the step).
check('the kernel logs the step', re.search(rb'\[clock\] stepped the wall clock by 300\d{4}\.\d ms', received),
      bytes(received[-3000:]).decode(errors='replace'))
started = time.time()
output = shell('sleep 3; echo SLEPT')
check('a sleep after the step lasts as long as it should', 'SLEPT' in output and 2.5 <= time.time() - started < 15,
      output)
write_servers(silent_port)
type_on_serial(b'poweroff\r')
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    check('poweroff ends the machine', False)
    stop_qemu()
save_log()
os.rename(serial_log, os.path.join(work, 'serial-utc.log'))
received = bytearray()

# 2. QEMU's clock in local time (Chicago), as Windows keeps it.
start_qemu('localtime', 'America/Chicago', 'localtime')
check_clock('a clock in local time read as UTC is off by the zone', chicago_offset)
output = shell('timezone America/Chicago && timezone --hardware-clock local')
check('timezone --hardware-clock local', 'hardware clock: local time (UTC%s now)' % chicago_text in output, output)
check_clock('the clock moved right at once', 0)
output = shell('grep "reading was in" /var/log/systemsettings.log')
check('the system settings service says it moved the clock',
      'the battery backed clock\'s reading was in UTC%d s: the clock moved by +%d s' %
      (chicago_offset, -chicago_offset) in output, output)
restart_start = len(received)
restart_guest()
check_clock('after a restart the clock in local time is read right', 0)
check('the service manager put it right before any service',
      'servicemanager: the battery backed clock keeps local time (America/Chicago, UTC%d s): the clock moved by +%d s'
      % (chicago_offset, -chicago_offset) in bytes(received[restart_start:]).decode(errors='replace'))
write_servers(server_port)
steps_before = step_count()
shell('service restart timesync')
stepped, output = wait_for_step(steps_before)
check('timesync steps the clock (local time)', stepped, output)
check_clock('the clock is the server''s (local time)', SERVER_AHEAD, 5)
write_servers(silent_port)
restart_guest()
check_clock('the step was written into the clock in local time', SERVER_AHEAD, 15)
output = shell('timezone --hardware-clock utc')
check('timezone --hardware-clock utc', 'hardware clock: UTC' in output, output)
check_clock('reading the clock as UTC again moves the clock back', SERVER_AHEAD + chicago_offset, 15)
type_on_serial(b'poweroff\r')
qemu_ended = True
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu_ended = False
    stop_qemu()
server_running = False
save_log()

failed = [name for name, passed in results if not passed]
if failed or not qemu_ended:
    print('TIME SYNC TEST FAILED: %d of %d checks failed%s (serial logs in %s)' %
          (len(failed), len(results), '' if qemu_ended else ', poweroff did not end the machine', work))
    sys.exit(1)
print('TIME SYNC TEST PASSED: %d checks' % len(results))
