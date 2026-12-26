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
The USB camera driver in user mode, and isochronous transfers through
rings, in QEMU (docs/architecture/driver-framework-user-mode-u2.md).

QEMU has no USB video device: the camera is the relay's virtual UVC
camera (Relay.VirtualCamera, driver.test=usb-virtual), streaming in real
time from the modelled camera.

The first boot (driver.test=usb,usb-virtual, QEMU's usb-audio on the
xHCI) has usb-video in user mode, the default:

  - drivers index: usb-video dual mode in user mode, usbisotest a dual
    mode test driver; the camera's relay runs in a host process;
  - QEMU's USB audio device, a real USB node, bound at boot by
    usbisotest's built-in half to a relay waiting for the package, its
    streaming interface claimed with the function (a laptop camera's
    path before the index is complete): once the index is, the rematch
    restarts nothing (a claimed interface restarted on its own was
    left without a driver, a panic on the Framework 16) and both
    interfaces stay bound;
  - camera lists it (1209:0001, three modes); 160x120 streams for 10 s:
    the frame rate, no frame damaged, none missed (the frames carry
    their numbers), and the processor time of the host (printed);
  - 640x480 needs more than the bus has: the start fails ErrorNoSpace;
  - brightness read and set through the relay;
  - usb-video crashing every 2 s while streaming: the stream goes on
    (taken up again by each new instance) or the program starts it
    again; the relay restarted;
  - usbisotest on QEMU's USB audio device: setting 1 selected, one the
    interface has not refused, 64 isochronous OUT transfers of 32
    packets through the stream pool on the real xHCI, every packet
    sent, frame numbers in order, one cancelled; unplugged: the ledger
    finds nothing left of it;
  - drivers latency: the user-mode camera path (bus completion to the
    frame given to the camera framework, printed).

The second boot (driver.mode=usb-video:kernel) streams the same camera
through the kernel's frame assembler: the frame rate, the kernel-mode
latency (packet completion to frame finished) and the processor time,
printed beside the user-mode figures.

    test-usb-camera-user-mode.py <esp-directory> <system-disk-image>

ACCEL=kvm runs it under KVM (TCG otherwise). The serial logs stay in
build/<arch>/usb-camera-test-*/serial.log when a check fails.
"""

import os
import re
import shutil
import socket
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

PREFIX = '[usb-camera] '


class Machine:
    def __init__(self, name, kernel_options, devices):
        self.work = os.path.join(build_directory, 'usb-camera-test-' + name)
        shutil.rmtree(self.work, ignore_errors=True)
        os.makedirs(self.work)
        shutil.copytree(esp_directory, os.path.join(self.work, 'esp'))
        with open(os.path.join(self.work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write(('mode=text autologin=root ' + kernel_options + ' ' +
                           os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')
        shutil.copy(system_disk, os.path.join(self.work, 'system.img'))
        shutil.copy(firmware_variables, os.path.join(self.work, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.work, 'serial' + suffix))
        self.monitor_path = os.path.join(self.work, 'monitor.sock')
        accelerator = (['-accel', 'kvm'] if os.environ.get('ACCEL') == 'kvm' and os.access('/dev/kvm', os.W_OK)
                       else [])
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '1G', '-smp', '4'] + accelerator + [
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.work, 'vars.fd'),
            '-drive', 'format=raw,file=fat:rw:' + os.path.join(self.work, 'esp'),
            '-drive', 'format=raw,file=' + os.path.join(self.work, 'system.img'),
            '-device', 'qemu-xhci,id=xhci,p2=8,p3=8'] + devices + [
            '-serial', 'pipe:' + os.path.join(self.work, 'serial'),
            '-monitor', 'unix:' + self.monitor_path + ',server,nowait',
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.work, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.serial_in = None
        deadline = time.time() + 60
        while self.serial_in is None and time.time() < deadline and self.qemu.poll() is None:
            try:
                descriptor = os.open(os.path.join(self.work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
            except OSError:
                time.sleep(0.1)
        self.received = bytearray()
        self.checks = []

    def collect(self, seconds):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            try:
                chunk = os.read(self.serial_out, 4096)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.05)

    def wait_for(self, text, seconds, start=0):
        end = time.time() + seconds
        while time.time() < end and self.qemu.poll() is None:
            self.collect(0.2)
            if text.encode() in self.received[start:]:
                return True
        return text.encode() in self.received[start:]

    def type_line(self, text):
        for byte in text.encode() + b'\r':
            self.serial_in.write(bytes([byte]))
            time.sleep(0.01)

    def start_command(self, command, marker):
        start = len(self.received)
        self.type_line(command + '; echo ' + marker + '-$?')
        return start

    def finished(self, marker, start, command):
        """The command's status once it printed it, else None."""
        text = self.text(start)[len(command):]
        found = re.search(re.escape(marker) + r'-(\d+)', text)
        return None if found is None else found.group(1) == '0'

    def run(self, command, marker, seconds=30):
        """Runs command in the shell: what it printed and whether it exited 0."""
        start = self.start_command(command, marker)
        end = time.time() + seconds
        while time.time() < end and self.finished(marker, start, command) is None and self.qemu.poll() is None:
            self.collect(0.2)
        self.collect(0.2)
        return self.text(start), self.finished(marker, start, command) is True

    def monitor(self, command):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(self.monitor_path)
            connection.settimeout(5)
            time.sleep(0.2)
            try:
                connection.recv(65536)
            except socket.timeout:
                pass
            connection.sendall(command.encode() + b'\n')
            time.sleep(0.3)
            try:
                return connection.recv(65536).decode('utf-8', 'replace')
            except socket.timeout:
                return ''

    def keys_until(self, marker, start, command, seconds, key_pause=0.4):
        """Presses keys on the USB keyboard until the command ends."""
        keys = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']
        end = time.time() + seconds
        index = 0
        while time.time() < end and self.qemu.poll() is None:
            if self.finished(marker, start, command) is not None:
                break
            self.monitor('sendkey ' + keys[index % len(keys)])
            index += 1
            self.collect(key_pause)
        self.collect(0.3)
        return self.finished(marker, start, command) is True

    def check(self, name, passed):
        self.checks.append((name, bool(passed)))

    def stop(self):
        if self.qemu.poll() is None:
            self.qemu.kill()
        self.qemu.wait()
        with open(os.path.join(self.work, 'serial.log'), 'wb') as log:
            log.write(self.received)

    def text(self, start=0):
        return self.received[start:].decode('utf-8', 'replace')

    def report(self, prefix):
        failed = False
        for name, passed in self.checks:
            print(PREFIX + ('pass: ' if passed else 'FAIL: ') + prefix + ': ' + name)
            failed = failed or not passed
        if failed:
            print(PREFIX + 'serial log in ' + os.path.join(self.work, 'serial.log'))
        else:
            shutil.rmtree(self.work, ignore_errors=True)
        return not failed


def relay_line(text, driver):
    """drivers' line for driver's relay that is not removed."""
    for line in text.splitlines():
        if (' driver ' + driver + '  ') in line and 'removed' not in line:
            return line
    return ''


def restarts_of(text, driver):
    found = re.search(r'restarts (\d+)', relay_line(text, driver))
    return int(found.group(1)) if found else -1


STREAM = re.compile(r'stream (\d+) x (\d+) (\w+): (\d+) frames in (\d+) ms \(([\d.]+) fps\), (\d+) bad, (\d+) gaps, '
                    r'(\d+) numbers missed, camera (\d+) frames (\d+) bad (\d+) dropped (\d+) packets lost, '
                    r'(\d+) waits failed, (\d+) restarts, processors ([\d.]+)% busy \(of (\d+)\)')


def stream(machine, options, seconds, marker):
    """camera stream: the counts as a dict (None if it did not print them)."""
    text, ok = machine.run('camera ' + options + ' stream ' + str(seconds), marker, seconds + 60)
    found = STREAM.search(text)
    if not found:
        return text, ok, None
    names = ('width', 'height', 'format', 'frames', 'ms', 'fps', 'bad', 'gaps', 'missed', 'camera_frames',
             'camera_bad', 'dropped', 'lost', 'waits_failed', 'restarts', 'busy', 'processors')
    values = dict(zip(names, found.groups()))
    for name in names:
        if name not in ('format', 'fps', 'busy'):
            values[name] = int(values[name])
    values['fps'] = float(values['fps'])
    values['busy'] = float(values['busy'])
    return text, ok, values


def cpu_times(machine, marker):
    """Processor milliseconds by thread name (summed) and of driverhost processes."""
    text, ok = machine.run('ps -eL -o pid,cputimems,comm', marker)
    threads = {}
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0].isdigit() and fields[1].isdigit():
            name = ' '.join(fields[2:])
            threads[name] = threads.get(name, 0) + int(fields[1])
    text, ok = machine.run('ps -e -o pid,cputimems,comm', marker + 'P')
    hosts = 0
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0].isdigit() and fields[1].isdigit() and fields[2] == 'driverhost':
            hosts += int(fields[1])
    return threads, hosts


def print_stream(label, values):
    print(PREFIX + '%s: %s x %s %s, %d frames in %d ms (%.1f fps), %d bad, %d gaps, %d missed, camera: %d dropped, '
          '%d packets lost' % (label, values['width'], values['height'], values['format'], values['frames'],
                               values['ms'], values['fps'], values['bad'], values['gaps'], values['missed'],
                               values['dropped'], values['lost']) +
          ', processors %.1f%% busy (of %d)' % (values['busy'], values['processors']))


def print_latency(machine, label):
    text, ok = machine.run('drivers latency', 'LATENCY')
    for line in text.splitlines():
        if line.startswith('latency ') and 'usb-video' in line:
            print(PREFIX + label + ': ' + line.strip())
    return text, ok


def host_cpu(machine, marker):
    """usb-video's host process and its processor milliseconds (None, 0 in kernel mode)."""
    text, ok = machine.run('drivers', marker)
    found = re.search(r'host (\d+)', relay_line(text, 'usb-video'))
    if not found:
        return None, 0
    text, ok = machine.run('ps -p ' + found.group(1) + ' -o cputimems', marker + 'P')
    numbers = re.findall(r'^\s*(\d+)\s*$', text, re.M)
    return found.group(1), int(numbers[-1]) if numbers else 0


def measure(machine, label):
    """A 10 s stream at 160x120 with the processor time it cost."""
    host, host_before = host_cpu(machine, 'HOST1')
    before, hosts_before = cpu_times(machine, 'CPU1')
    text, ok, values = stream(machine, '-m 0 -n', 10, 'STREAM1')
    after, hosts_after = cpu_times(machine, 'CPU2')
    host, host_after = host_cpu(machine, 'HOST2')
    if host:
        print(PREFIX + label + ': usb-video\'s host (process %s) used %d processor ms in the 10 s' %
              (host, host_after - host_before))
    if values:
        print_stream(label, values)
    spent = {}
    for name in after:
        delta = after[name] - before.get(name, 0)
        if delta > 0:
            spent[name] = delta
    busiest = sorted(spent.items(), key=lambda item: -item[1])[:6]
    print(PREFIX + label + ': processor ms in the 10 s by thread: ' +
          ', '.join('%s %d' % item for item in busiest) +
          ('; driver hosts %d' % (hosts_after - hosts_before)))
    return text, ok, values


def host_log(machine, text, marker):
    """The log's records holding text (a driver host's standard error
    goes to the driver service's log)."""
    output, ok = machine.run('log show -n 200 -g ' + text, marker, 30)
    return output


def run_user_mode():
    machine = Machine('user', 'driver.test=usb,usb-virtual',
                      ['-audiodev', 'none,id=sound0', '-device', 'usb-audio,bus=xhci.0,audiodev=sound0,id=audio1'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('user mode')

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists usb-video, dual mode in user mode',
                  ok and re.search(r'usb-video 1\.0\.0  dual mode, runs in user mode', text))
    machine.check('and the usbisotest test driver, dual mode in user mode',
                  re.search(r'usbisotest 1\.0\.0  dual mode, runs in user mode, test', text))
    # QEMU's USB audio device is a real USB node bound at boot by
    # usbisotest's built-in half to a relay waiting for the package,
    # its streaming interface claimed with it: the path a laptop's
    # camera (usb-video) and keyboard modules (qmk-backlight) take
    # before the index is complete, which the rematch then walks.
    boot = machine.text()
    port = re.search(r'\[usb\] Port (\S+): device 46F4:0002', boot)
    location = port.group(1) if port else '?'
    # usb-iso-test is a module (phase 5): the boot pass binds the
    # interface, so the device manager's line follows the relay's (with
    # the half built in, BUILTIN=, the USB enumeration's line does). It
    # takes the device first although usb-audio's module matches it too:
    # the best ranked driver binds whatever order the modules load in.
    machine.check('at boot the audio device\'s control interface is bound to a relay waiting for usbisotest',
                  port and re.search(r'is driven from user mode by usbisotest once it is installed\s*[\r\n]+'
                                     r'(\[usb\] Port ' + re.escape(location) + r': interface 0 [^\r\n]*'
                                     r'driver usbisotest|\[devices\] ' + re.escape(location) +
                                     r':1\.0 46F4:0002 [^\r\n]*: started, usbisotest)', boot))
    machine.check('usb-audio, whose module also matches it, never had the interface',
                  port and not re.search(r'\[devices\] ' + re.escape(location) + r':1\.0 [^\r\n]*: started, audio',
                                         boot))
    for number in ('0', '1'):
        machine.check('%s:1.%s started, usbisotest (the streaming interface claimed with the function)' %
                      (location, number),
                      re.search(r'\[devices\] ' + re.escape(location) + r':1\.' + number +
                                r' 46F4:0002 [^\r\n]*: started, usbisotest', boot))
    machine.check('the virtual camera is driven by usb-video in a host process',
                  machine.wait_for('usb-video runs in process', 60))
    machine.check('usbisotest\'s package runs the relay that waited for it',
                  machine.wait_for('usbisotest runs in process', 60))
    text = machine.text()
    machine.check('the rematch left the claimed interface with its function (not restarted on its own)',
                  'runs in the other mode now' not in text and 'did not start again' not in text and
                  'outranks its driver' not in text)
    text, ok = machine.run('devices tree', 'TREE')
    machine.check('both interfaces of the audio device stay bound to usbisotest',
                  ok and len(re.findall(r'#\d+  driver usbisotest', text)) == 2)
    machine.collect(2)
    output = host_log(machine, 'usb-video', 'LOG1')
    found = re.search(r'(\d+) modes \((\d+) bytes of descriptors\), streaming interface 1 by isochronous transfers',
                      output)
    machine.check('usb-video found every mode of the camera (%s)' % (found.group(1) if found else 'none'),
                  found is not None and found.group(1) == '47')
    machine.check('reading the whole configuration descriptor (%s bytes, past 4 KiB)' %
                  (found.group(2) if found else '?'), found is not None and int(found.group(2)) > 4096)
    machine.check('and the metadata stream beside the video',
                  'metadata stream on interface 2, setting 1, endpoint 82h (64 bytes an interval)' in output)
    text, ok = machine.run('camera', 'LIST')
    machine.check('camera lists it: 1209:0001, UVC 1.10', ok and 'USB camera 1209:0001, UVC 1.10' in text)
    machine.check('with its YUY2 modes', 'mode 2: YUY2 640 x 480' in text)
    machine.check('and its MJPEG modes past the first 4 KiB of descriptors', 'mode 46: MJPG 1568 x 882' in text)

    text, ok, values = measure(machine, 'user mode')
    machine.check('160x120 streams for 10 s', ok and values is not None)
    if values:
        machine.check('at the camera\'s rate (%.1f fps)' % values['fps'], values['fps'] >= 25)
        machine.check('no frame damaged, none missed, no gap', values['bad'] == 0 and values['missed'] == 0 and
                      values['gaps'] == 0)
        machine.check('no packet lost', values['lost'] == 0)
    print_latency(machine, 'user mode')
    output = host_log(machine, 'metadata', 'LOG4')
    machine.check('the metadata streamed beside the video (two isochronous IN streams of one device)',
                  'metadata streaming on endpoint 82h beside the video' in output)
    blocks = re.findall(r'metadata stream: (\d+) blocks, (\d+) bytes, (\d+) out of step, (\d+) packets lost', output)
    if blocks:
        print(PREFIX + 'user mode: metadata beside the video: %s blocks, %s bytes, %s out of step, %s packets lost' %
              blocks[-1])
    machine.check('a metadata block a frame, none lost', blocks and int(blocks[-1][0]) >= 250 and
                  blocks[-1][2] == '0' and blocks[-1][3] == '0')

    text, ok, values = stream(machine, '-m 1 -n', 3, 'MIDDLE')
    machine.check('320x240 streams (setting 2)', ok and values is not None and values['fps'] >= 25 and
                  values['bad'] == 0 and values['missed'] == 0)
    machine.check('without the metadata, which the bus cannot fit beside setting 2 (each endpoint\'s bandwidth)',
                  'metadata setting 1: the bus has not the bandwidth beside the video' in
                  host_log(machine, 'metadata', 'LOG5'))

    start = len(machine.received)
    text, ok = machine.run('camera -m 2 stream 2', 'LARGE', 40)
    machine.check('640x480 needs more than the bus has: the start fails', not ok and 'starting the stream' in text)
    machine.check('usb-video says why (ErrorNoSpace)',
                  'setting 3: the bus has not the bandwidth' in host_log(machine, 'bandwidth', 'LOG2'))

    text, ok = machine.run('camera set brightness=7', 'SET')
    machine.check('brightness set through the relay', ok)
    text, ok = machine.run('camera get', 'GET')
    machine.check('and read back', ok and re.search(r'brightness = 7 \(', text))

    text, ok = machine.run('drivers inject usb-video crash-every=2', 'INJECT')
    machine.check('crash-every injected into usb-video', ok)
    text, ok, values = stream(machine, '-m 0 -n', 12, 'CRASHING')
    machine.run('drivers inject usb-video clear', 'CLEAR')
    machine.check('streaming goes on while usb-video crashes every 2 s', ok and values is not None and
                  values['frames'] > 0)
    if values:
        print_stream('crashing every 2 s', values)
        expected = int(round(values['ms'] / 33.3333))
        print(PREFIX + 'crashing every 2 s: %d of %d frames came (%d lost while instances restarted, %.1f%%), '
              '%d waits failed, %d restarts by the program' %
              (values['frames'], expected, max(0, expected - values['frames']),
               100.0 * max(0, expected - values['frames']) / max(1, expected), values['waits_failed'],
               values['restarts']))
        machine.check('frames came all along (%d in 12 s)' % values['frames'], values['frames'] >= 100)
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('usb-video restarted and runs (' + relay_line(text, 'usb-video').strip() + ')',
                  restarts_of(text, 'usb-video') >= 2 and 'running' in relay_line(text, 'usb-video'))
    text, ok, values = stream(machine, '-m 0 -n', 4, 'AFTER')
    machine.check('after the crashes it streams as before', values is not None and values['fps'] >= 25 and
                  values['bad'] == 0)

    output = ''
    deadline = time.time() + 60
    while 'usbisotest: done' not in output and time.time() < deadline:
        output = host_log(machine, 'usbisotest', 'LOG3')
        machine.collect(2)
    machine.check('usbisotest takes QEMU\'s USB audio device', 'usbisotest: done' in output)
    found = re.search(r'usbisotest: isochronous OUT: (\d+) packets, (\d+) missed, (\d+) failed, (\d+) bytes in (\d+) '
                      r'ms, frames (in order|not in order); cancel: error (\d+); setting 0: error (\d+)', output)
    machine.check('a setting the interface has not is refused', re.search(r'usbisotest: setting refused \(error 22\)',
                                                                          output))
    machine.check('setting 1 selected', 'usbisotest: setting 1 selected' in output)
    machine.check('64 transfers of 32 packets sent on the xHCI', found is not None and found.group(1) == '2048')
    if found:
        print(PREFIX + 'isochronous OUT on the xHCI: %s packets, %s missed, %s failed, %s bytes in %s ms' %
              found.groups()[:5])
        machine.check('none failed, frames in order', found.group(3) == '0' and found.group(6) == 'in order')
        machine.check('at the bus\'s rate (a packet a frame: %s ms)' % found.group(5), 1500 <= int(found.group(5)) <= 4000)
        machine.check('the cancelled transfer completes ErrorInterrupted', found.group(7) == '4')
        machine.check('setting 0 at the end', found.group(8) == '0')
    removal = len(machine.received)
    machine.monitor('device_del audio1')
    machine.collect(5)
    removed = machine.text(removal)
    machine.check('the ledger finds nothing left of usbisotest after its removal',
                  re.search(r'\[ledger\] [^\r\n]*\(usbisotest\): nothing left after its removal', removed) and
                  'left after its removal:' not in removed)
    text, ok = print_latency(machine, 'user mode')
    machine.check('drivers latency has the user-mode camera path', re.search(r'latency usb-video user: \d+ events', text))
    machine.check('no checking mode check failed', 'CHECK FAILED' not in machine.text())
    machine.stop()
    return machine.report('user mode')


def run_kernel_mode():
    machine = Machine('kernel', 'driver.test=usb-virtual driver.mode=usb-video:kernel', [])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('kernel mode')
    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('the index has usb-video in kernel mode',
                  re.search(r'usb-video 1\.0\.0  dual mode, runs in kernel mode', text))
    text, ok = machine.run('camera', 'LIST')
    machine.check('the kernel\'s build registered the virtual camera', ok and 'USB camera 1209:0001' in text)
    text, ok, values = measure(machine, 'kernel mode')
    machine.check('160x120 streams for 10 s', ok and values is not None)
    if values:
        machine.check('at the camera\'s rate (%.1f fps)' % values['fps'], values['fps'] >= 25)
        machine.check('no frame damaged, none missed', values['bad'] == 0 and values['missed'] == 0)
    text, ok = print_latency(machine, 'kernel mode')
    machine.check('drivers latency has the kernel-mode camera path',
                  re.search(r'latency usb-video kernel: \d+ events', text))
    machine.stop()
    return machine.report('kernel mode')


passed = run_user_mode()
passed = run_kernel_mode() and passed
if not passed:
    print('USB CAMERA TEST FAILED')
    sys.exit(1)
print('USB CAMERA TEST PASSED')
