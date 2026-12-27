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
USB drivers new in U3, in QEMU (docs/architecture/driver-framework-user-mode-u3.md).

USB serial (usb-serial): QEMU's usb-serial (an FTDI FT232BM, 0403:6001)
on a socket this script holds, plugged in once the shell runs:

  - the driver index has usb-serial; the adapter's interface is bound
    to it and its port is /dev/serialN, listed by serial as USB FTDI;
  - serial set and show (115200 8N1, the modem lines);
  - serial send: the text arrives on the socket; serial echo: what the
    script sends comes back, 4 KiB of it;
  - the driver crashing every 2 s (drivers inject): the port stays
    serialN, sends keep arriving;
  - unplugged while open: the port leaves /dev, the ledger finds nothing
    left of usb-serial.

Printing and scanning (usb-printer, printservice, print, scan): the
kernel's virtual IPP over USB printer (driver.test=usb-virtual-printer,
Relay.VirtualPrinter, with an eSCL scanner) and a network printer and
scanner served by scripts/ipp-test-server.py on the host:

  - the printer registered by usb-printer, listed by print with the
    formats its attributes give; print info;
  - text printed to it: made a PDF, rendered, sent as PWG raster, the
    printer reading the raster's page header (A4 at 75 dpi);
  - the driver crashing every 2 s: the printer comes back under its
    name, a job sent meanwhile still completes;
  - scan caps and scan to PNG, JPEG and PDF through the same pipe;
  - a network printer added by URI: text sent as PDF (which it takes),
    and to one that takes only URF, rendered as URF; the server's log
    has both jobs, their formats and first bytes;
  - scan from the network scanner by its eSCL URI.

Fingerprints (goodix-fingerprint, fingerprintservice, fingerprint,
login): the kernel's virtual Goodix reader (driver.test=
usb-virtual-fingerprint, Relay.VirtualFingerprint):

  - the reader registered with the service; a finger enrolled (12
    touches, one asked again to center), listed, its file in
    /etc/fingerprints root's alone; enrolled twice refused;
  - verified; another user cannot read or ask for root's fingers;
  - login: root logging in by a touch instead of the password;
  - the driver crashing every 2 s: the reader comes back, the finger
    still verifies; a second finger deleted.

Smart cards (usb-ccid, smartcardservice, smartcard): QEMU's usb-ccid
reader (TPDU level, T=0; QEMU here has no card emulation, so the slot
stays empty: the APDU path is the host test's, on modelled cards):

  - the reader plugged in: its interface driven from user mode by
    usb-ccid, registered with the service, listed by smartcard with an
    empty slot; powering the card on: no card; waiting for a card: no
    change;
  - the driver crashing every 2 s: the reader comes back;
  - unplugged: the reader leaves the service, the ledger finds nothing
    left.

Raw access (/dev/usb, lsusb, the libusb port's libusbtest and libusb's
own examples listdevs and testlibusb): QEMU's
usb-mtp (46f4:0004, an MTP interface no driver takes) and usb-kbd:

  - lsusb lists both, the keyboard's interface driven by the kernel, the
    MTP interface free; lsusb -v reads its descriptors;
  - libusbtest list, control (GET_STATUS, the device descriptor, the
    product string) and mtp (GetDeviceInfo by bulk transfers) as root;
    the interface free again once the program ended;
  - listdevs lists both devices; testlibusb -v reads the MTP device's
    strings and both devices' descriptors;
  - the keyboard's interface: busy;
  - the user, not in group usb: refused by the driver service; with a
    rule for its group in /etc/drivers/usb-access: authorized, and
    libusbtest mtp works; both answers in the Security log;
  - libusbtest hotplug: the device unplugged and plugged back in.

    test-usb-u3-drivers.py <esp-directory> <system-disk-image>

ACCEL=kvm runs it under KVM (TCG otherwise). The serial logs stay in
build/<arch>/usb-u3-driver-test-*/serial.log when a check fails.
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

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

PREFIX = '[usb-u3-drivers] '


class Machine:
    def __init__(self, name, kernel_options, devices):
        self.work = os.path.join(build_directory, 'usb-u3-driver-test-' + name)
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
            'qemu-system-x86_64', '-machine', 'q35', '-cpu', 'max', '-m', '2G', '-smp', '4'] + accelerator + [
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


class SocketEnd:
    """The host's end of a QEMU chardev socket (the adapter's line)."""

    def __init__(self, path):
        self.path = path
        self.connection = None
        self.received = bytearray()

    def connect(self, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.connection.connect(self.path)
                self.connection.setblocking(False)
                return True
            except OSError:
                self.connection = None
                time.sleep(0.2)
        return False

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                chunk = self.connection.recv(65536)
                if chunk:
                    self.received.extend(chunk)
                    continue
            except BlockingIOError:
                pass
            time.sleep(0.02)

    def send(self, data):
        self.connection.setblocking(True)
        self.connection.sendall(data)
        self.connection.setblocking(False)


def serial_port_of(text):
    found = re.search(r'(serial\d+)\s+USB FTDI', text)
    return found.group(1) if found else None


def run_serial():
    machine = None
    work = os.path.join(build_directory, 'usb-u3-driver-test-serial')
    line_path = os.path.join('/tmp', 'fpos-u3-serial-%d.sock' % os.getpid())
    if os.path.exists(line_path):
        os.unlink(line_path)
    machine = Machine('serial', '', ['-chardev', 'socket,id=line,path=' + line_path + ',server=on,wait=off'])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('usb-serial')
    line = SocketEnd(line_path)
    machine.check('the adapter\'s line is the script\'s', line.connect())

    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists usb-serial, user mode', ok and re.search(r'usb-serial 1\.0\.0  user mode only', text))
    plugged = len(machine.received)
    machine.monitor('device_add usb-serial,chardev=line,bus=xhci.0,id=ftdi')
    machine.collect(6)
    text, ok = machine.run('serial list', 'LIST1')
    port = serial_port_of(text)
    machine.check('the FTDI adapter is a serial port (' + (port or 'none') + ')', ok and port is not None)
    machine.check('its interface driven from user mode by usb-serial',
                  re.search(r'\[relay\] usb:[^\r\n]* is driven from user mode by usb-serial', machine.text(plugged)))
    if port is None:
        machine.stop()
        line.connection.close()
        return machine.report('usb-serial')

    text, ok = machine.run('serial set %s 115200 8N1 noflow' % port, 'SET')
    machine.check('serial set 115200 8N1', ok)
    text, ok = machine.run('serial show ' + port, 'SHOW')
    machine.check('serial show has its settings and lines', ok and '115200 8N1' in text and 'lines:' in text)
    print(PREFIX + 'serial show: ' + ' | '.join(l.strip() for l in text.splitlines()[1:4]))

    text, ok = machine.run('serial send %s hello-from-u3' % port, 'SEND')
    line.pump(2)
    machine.check('serial send: the text arrives on the line', ok and b'hello-from-u3\n' in line.received)

    payload = bytes((index * 7 + 3) % 251 for index in range(4096))
    command = 'serial echo -c %d %s' % (len(payload), port)
    start = machine.start_command(command, 'ECHO')
    machine.collect(2)
    line.received.clear()
    for offset in range(0, len(payload), 512):
        line.send(payload[offset:offset + 512])
        line.pump(0.05)
    end = time.time() + 30
    while time.time() < end and len(line.received) < len(payload):
        line.pump(0.5)
    machine.collect(2)
    machine.check('serial echo: 4 KiB sent come back in order (%d bytes)' % len(line.received),
                  bytes(line.received[:len(payload)]) == payload)
    machine.check('serial echo ends', machine.finished('ECHO', start, command) is True)

    text, ok = machine.run('drivers inject usb-serial crash-every=2', 'INJECT')
    machine.check('crash-every injected into usb-serial', ok)
    line.received.clear()
    sent = 0
    for index in range(6):
        text, ok = machine.run('serial send %s crash-%d' % (port, index), 'CRASH%d' % index, 20)
        sent += 1 if ok else 0
        machine.collect(1)
    line.pump(2)
    arrived = sum(1 for index in range(6) if ('crash-%d\n' % index).encode() in line.received)
    machine.run('drivers inject usb-serial clear', 'CLEAR')
    machine.collect(3)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('usb-serial restarted and runs (' + relay_line(text, 'usb-serial').strip() + ')',
                  restarts_of(text, 'usb-serial') >= 2 and 'running' in relay_line(text, 'usb-serial'))
    machine.check('sends while it crashes (%d of 6 arrived, %d succeeded)' % (arrived, sent), arrived >= 4)
    text, ok = machine.run('serial list', 'LIST2')
    machine.check('the port stayed ' + port, serial_port_of(text) == port)

    command = 'serial echo -c 100000 ' + port
    start = machine.start_command(command, 'OPEN')
    machine.collect(2)
    removal = len(machine.received)
    machine.monitor('device_del ftdi')
    machine.wait_for('OPEN-', 30, start)
    machine.collect(3)
    machine.check('an open port unplugged: the program ends', machine.finished('OPEN', start, command) is not None)
    removed = machine.text(removal)
    machine.check('the relay is told it went', re.search(r'\[relay\] usb-serial: usb:[^\r\n]* was removed', removed))
    machine.check('the ledger finds nothing left of usb-serial after its removal',
                  re.search(r'\[ledger\] [^\r\n]*\(usb-serial\): nothing left after its removal', removed) and
                  'left after its removal:' not in removed)
    text, ok = machine.run('serial list', 'LIST3')
    machine.check('the port left /dev', port not in text)
    machine.stop()
    line.connection.close()
    os.unlink(line_path)
    return machine.report('usb-serial')


def server_log(path):
    entries = []
    if os.path.exists(path):
        with open(path) as log:
            for line in log:
                try:
                    entries.append(json.loads(line))
                except ValueError:
                    pass
    return entries


def run_printing():
    work = os.path.join(build_directory, 'usb-u3-driver-test-print-server')
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    port_file = os.path.join(work, 'port')
    log_file = os.path.join(work, 'jobs.log')
    server = subprocess.Popen([sys.executable, '-I', os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                                  'ipp-test-server.py'), port_file, log_file])
    deadline = time.time() + 10
    while not os.path.exists(port_file) and time.time() < deadline:
        time.sleep(0.1)
    time.sleep(0.2)
    port = open(port_file).read().strip() if os.path.exists(port_file) else '0'
    secure = open(port_file + '.tls').read().split() if os.path.exists(port_file + '.tls') else ['0', '']
    dnssd = open(port_file + '.dnssd').read().strip() if os.path.exists(port_file + '.dnssd') else '0'
    machine = Machine('print', 'driver.test=usb-virtual-printer',
                      ['-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0'])
    try:
        return printing_checks(machine, port, secure, dnssd, log_file)
    finally:
        server.kill()
        server.wait()


def printing_checks(machine, port, secure, dnssd, log_file):
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('printing')
    listed = ''
    for attempt in range(20):
        listed, ok = machine.run('print printers', 'PRINTERS%d' % attempt)
        if 'virtual-ipp-printer' in listed and 'image/pwg-raster' in listed:
            break
        machine.collect(2)
    machine.check('usb-printer registered the virtual printer with the print service, its formats known',
                  'virtual-ipp-printer' in listed and 'usb-ipp' in listed and 'image/pwg-raster' in listed)
    machine.check('the printer is driven from user mode by usb-printer',
                  re.search(r'\[relay\] usb:virtual-ipp-printer[^\r\n]* is driven from user mode by usb-printer',
                            machine.text()))
    text, ok = machine.run('print info virtual-ipp-printer', 'INFO')
    machine.check('print info: what the printer says of itself',
                  ok and 'printer-make-and-model=FreePascalOS Virtual IPP Printer' in text)

    text, ok = machine.run('print -w -P virtual-ipp-printer -t passwd /etc/passwd', 'JOB1', 120)
    machine.check('text printed over IPP over USB, sent as PWG raster',
                  ok and re.search(r'job \d+: completed: sent as image/pwg-raster', text))
    text, ok = machine.run('print info virtual-ipp-printer', 'INFO2')
    machine.check('the printer read the raster\'s page header (A4 at 75 dpi)', 'PWG raster 619x877' in text)
    text, ok = machine.run('print queue', 'QUEUE')
    machine.check('print queue lists the job, completed', ok and re.search(r'\d+\s+virtual-ipp-printer\s+completed', text))

    text, ok = machine.run('scan caps -d virtual-ipp-printer', 'CAPS', 60)
    machine.check('scan caps through the same pipe (eSCL)',
                  ok and 'FreePascalOS Virtual Scanner' in text and '75 150 300 dpi' in text)
    for name, output in (('PNG', '/tmp/page.png'), ('JPEG', '/tmp/page.jpg'), ('PDF', '/tmp/page.pdf')):
        text, ok = machine.run('scan -d virtual-ipp-printer -r 150 -o ' + output, 'SCAN' + name, 90)
        machine.check('scan to ' + name, ok and ('scanned 1 page(s) at 150 dpi RGB24 as image/jpeg: ' + output) in text)
    text, ok = machine.run('ls -l /tmp', 'LS')
    print(PREFIX + 'scanned files: ' + ' | '.join(line.strip() for line in text.splitlines() if 'page.' in line))

    text, ok = machine.run('drivers inject usb-printer crash-every=2', 'INJECT')
    machine.check('crash-every injected into usb-printer', ok)
    machine.collect(5)
    text, ok = machine.run('print -w -P virtual-ipp-printer -t crash /etc/group', 'JOB2', 180)
    machine.check('a job sent while the driver crashes completes', ok and re.search(r'job \d+: completed', text))
    machine.run('drivers inject usb-printer clear', 'CLEAR')
    machine.collect(4)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('usb-printer restarted and runs (' + relay_line(text, 'usb-printer').strip() + ')',
                  restarts_of(text, 'usb-printer') >= 1 and 'running' in relay_line(text, 'usb-printer'))
    listed = ''
    for attempt in range(10):
        listed, ok = machine.run('print printers', 'AGAIN%d' % attempt)
        if 'virtual-ipp-printer' in listed and 'unplugged' not in listed:
            break
        machine.collect(2)
    machine.check('the printer came back under its name', 'virtual-ipp-printer' in listed and
                  'virtual-ipp-printer-2' not in listed and 'unplugged' not in listed)

    uri = 'ipp://10.0.2.2:%s/ipp/print' % port
    text, ok = machine.run('print add office ' + uri + ' && print add urfonly ipp://10.0.2.2:%s/ipp/urf' % port, 'ADD')
    machine.check('network printers added by URI', ok)
    text, ok = machine.run('print -w -P office -t network /etc/passwd', 'NET1', 120)
    machine.check('text to the network printer: sent as PDF, which it takes',
                  ok and re.search(r'completed: sent as application/pdf', text))
    text, ok = machine.run('print -w -P urfonly -t urf /etc/group', 'NET2', 120)
    machine.check('to a printer of URF only: rendered as URF', ok and re.search(r'completed: sent as image/urf', text))
    jobs = [entry for entry in server_log(log_file) if entry.get('operation') == 'Print-Job' and not entry['tls']]
    pdf = [job for job in jobs if job['format'] == 'application/pdf' and job['start'].startswith('255044462d')]
    urf = [job for job in jobs if job['format'] == 'image/urf' and job['start'].startswith('554e4952415354')]
    machine.check('the server got a PDF document (%d jobs logged)' % len(jobs), len(pdf) == 1 and pdf[0]['name'] == 'network')
    machine.check('the server got a URF document', len(urf) == 1 and urf[0]['user'] == 'root')

    text, ok = machine.run('scan -u http://10.0.2.2:%s/eSCL -o /tmp/net.pdf' % port, 'NETSCAN', 90)
    machine.check('scan from the network scanner by its eSCL URI, to PDF',
                  ok and 'scanned 1 page(s) at 200 dpi RGB24 as image/jpeg: /tmp/net.pdf' in text)
    settings = [entry for entry in server_log(log_file) if entry.get('escl') == 'ScanJobs' and not entry['tls']]
    machine.check('the scanner got ScanSettings at its resolution',
                  len(settings) == 1 and '<scan:XResolution>200</scan:XResolution>' in settings[0]['settings'])
    text, removed = machine.run('print remove urfonly', 'REMOVE')
    text, ok = machine.run('print printers', 'LISTED')
    machine.check('print remove', removed and ok and 'ipp/urf' not in text and 'office' in text)

    # DNS-SD: the queries to the test's responder by unicast (QEMU's
    # user network carries no multicast to the host).
    text, ok = machine.run('print discover -s 10.0.2.2:%s -t 3' % dnssd, 'DISCOVER', 30)
    machine.check('print discover: both printers by DNS-SD, their URIs from SRV, TXT and A',
                  ok and ('FreePascalOS Test Printer  ipp://10.0.2.2:%s/ipp/print  FreePascalOS Test Printer' % port) in text
                  and ('FreePascalOS Secure Printer  ipps://10.0.2.2:%s/ipp/print' % secure[0]) in text)
    text, ok = machine.run('scan discover -s 10.0.2.2:%s -t 3' % dnssd, 'SCANDISCOVER', 30)
    machine.check('scan discover: the scanners, the host\'s address asked for after',
                  ok and ('FreePascalOS Test Scanner  http://10.0.2.2:%s/eSCL' % port) in text and
                  ('FreePascalOS Secure Scanner  https://10.0.2.2:%s/eSCL' % secure[0]) in text)
    queries = [entry for entry in server_log(log_file) if 'dnssd' in entry]
    machine.check('the responder was asked PTR of the service types, then A of the scanners\' host',
                  any('_ipps._tcp.local' in entry['dnssd'] and entry['kinds'][0] == 12 for entry in queries) and
                  any(entry['kinds'] == [1] and entry['dnssd'] == ['fpos-test-printer.local'] for entry in queries))

    # ipps: TLS, the printer's own certificate learnt by its fingerprint.
    text, ok = machine.run('print add secure ipps://10.0.2.2:%s/ipp/print' % secure[0], 'ADDTLS')
    machine.check('an ipps printer added', ok)
    text, ok = machine.run('print -w -P secure -t tls /etc/passwd', 'TLS1', 120)
    machine.check('a job to the ipps printer completes', ok and re.search(r'completed: sent as application/pdf', text))
    tls_jobs = [entry for entry in server_log(log_file) if entry.get('operation') == 'Print-Job' and entry['tls']]
    machine.check('the server got it over TLS', len(tls_jobs) == 1 and tls_jobs[0]['name'] == 'tls')
    text, ok = machine.run('cat /var/lib/print/printers', 'PINS')
    machine.check('the printer\'s certificate is kept by its fingerprint (%s)' % secure[1][:20],
                  ok and secure[1] != '' and re.search(r'secure\s+ipps://\S+\s+' + re.escape(secure[1]), text))
    text, ok = machine.run('scan -u https://10.0.2.2:%s/eSCL -r 200 -o /tmp/tls.png' % secure[0], 'TLSSCAN', 90)
    machine.check('scan over https', ok and 'scanned 1 page(s) at 200 dpi' in text and secure[1] in text)

    # The print service's own restart: the USB printer comes back.
    text, ok = machine.run('service restart printservice', 'RESTART', 30)
    machine.check('the print service restarted', ok)
    listed = ''
    for attempt in range(15):
        machine.collect(2)
        listed, ok = machine.run('print printers', 'RESTARTED%d' % attempt)
        if 'virtual-ipp-printer' in listed and 'image/pwg-raster' in listed:
            break
    machine.check('after its restart the print service has the USB printer again, and its network printers',
                  'virtual-ipp-printer' in listed and 'usb-ipp' in listed and 'office' in listed and 'secure' in listed)
    text, ok = machine.run('print -w -P virtual-ipp-printer -t again /etc/group', 'JOB3', 120)
    machine.check('and prints to it', ok and re.search(r'job \d+: completed', text))
    machine.stop()
    return machine.report('printing')


def run_fingerprint():
    machine = Machine('fingerprint', 'driver.test=usb-virtual-fingerprint', [])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('fingerprint')
    listed = ''
    for attempt in range(20):
        listed, ok = machine.run('fingerprint readers', 'READERS%d' % attempt)
        if 'fingerprint0 27c6:609c' in listed:
            break
        machine.collect(2)
    machine.check('goodix-fingerprint registered the reader with the service',
                  'fingerprint0 27c6:609c firmware=03.02.17 templates=10 touches=12' in listed)
    machine.check('the reader\'s serial read from its string descriptor (as libfprint does)',
                  'serial=UID0FA5C0DE_XXXX_MOC_B0' in listed)
    machine.check('the reader is driven from user mode by goodix-fingerprint',
                  re.search(r'\[relay\] usb:virtual-goodix-reader[^\r\n]* is driven from user mode by goodix-fingerprint',
                            machine.text()))
    text, ok = machine.run('fingerprint enroll right-index', 'ENROLL', 90)
    machine.check('a finger enrolled in 12 touches', ok and 'stage 12 of 12' in text and 'right-index enrolled' in text)
    machine.check('the off-center touch asked again', 'center the finger on the reader' in text)
    text, ok = machine.run('fingerprint list', 'LIST')
    machine.check('fingerprint list', ok and 'right-index' in text)
    text, ok = machine.run('ls -l /etc/fingerprints', 'FILES')
    machine.check('the templates\' file is root\'s alone', ok and re.search(r'-rw------- +1 root +root .* root', text))
    text, ok = machine.run('fingerprint enroll right-index', 'TWICE', 30)
    machine.check('a finger enrolled twice is refused', not ok and 'delete it first' in text)
    text, ok = machine.run('fingerprint verify', 'VERIFY', 60)
    machine.check('the finger verifies', ok and 'verified' in text)
    text, ok = machine.run("su user -c 'fingerprint list -u root; cat /etc/fingerprints/root'", 'OTHER', 30)
    machine.check('another user can neither ask for nor read root\'s fingers',
                  'only root asks for another user' in text and 'right-index' not in text.split('OTHER')[0][-200:]
                  and ':FP1-' not in text)
    start = machine.start_command('login -e /bin/true', 'LOGIN')
    machine.wait_for('fpos login: ', 30, start)
    machine.type_line('root')
    touched = machine.wait_for('Touch the fingerprint reader', 30, start)
    deadline = time.time() + 40
    while machine.finished('LOGIN', start, 'login -e /bin/true') is None and time.time() < deadline:
        machine.collect(0.5)
    text = machine.text(start)
    machine.check('login offers the reader to a user with fingers enrolled', touched)
    machine.check('login lets root in by a touch', 'LOGIN-0' in text and 'Password:' not in text)

    text, ok = machine.run('fingerprint enroll left-index', 'ENROLL2', 90)
    machine.check('a second finger enrolled', ok and 'left-index enrolled' in text)
    text, ok = machine.run('drivers inject goodix-fingerprint crash-every=2', 'INJECT')
    machine.check('crash-every injected into goodix-fingerprint', ok)
    machine.collect(7)
    machine.run('drivers inject goodix-fingerprint clear', 'CLEAR')
    machine.collect(4)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('goodix-fingerprint restarted and runs (' + relay_line(text, 'goodix-fingerprint').strip() + ')',
                  restarts_of(text, 'goodix-fingerprint') >= 1 and 'running' in relay_line(text, 'goodix-fingerprint'))
    listed = ''
    for attempt in range(10):
        listed, ok = machine.run('fingerprint readers', 'AGAIN%d' % attempt)
        if '27c6:609c' in listed and 'ready' in listed:
            break
        machine.collect(2)
    machine.check('the reader came back to the service', '27c6:609c' in listed)
    text, ok = machine.run('fingerprint verify', 'VERIFY2', 60)
    machine.check('the finger still verifies after the crashes', ok and 'verified' in text)
    text, ok = machine.run('fingerprint delete left-index && fingerprint list', 'DELETE')
    machine.check('a finger deleted', ok and 'deleted' in text and 'left-index' not in text.split('deleted', 1)[-1]
                  and 'right-index' in text)
    machine.stop()
    return machine.report('fingerprint')


def run_smartcard():
    machine = Machine('smartcard', '', [])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('smartcard')
    text, ok = machine.run('drivers index', 'INDEX')
    machine.check('drivers index lists usb-ccid, user mode', ok and re.search(r'usb-ccid 1\.0\.0  user mode only', text))
    plugged = len(machine.received)
    machine.monitor('device_add usb-ccid,bus=xhci.0,id=ccid')
    machine.collect(6)
    machine.check('the reader\'s interface is driven from user mode by usb-ccid',
                  re.search(r'\[relay\] usb:[^\r\n]* is driven from user mode by usb-ccid', machine.text(plugged)))
    listed = ''
    for attempt in range(10):
        listed, ok = machine.run('smartcard readers', 'READERS%d' % attempt)
        if 'ccid0:' in listed:
            break
        machine.collect(2)
    machine.check('the reader registered with the service, its slot empty',
                  re.search(r'0  ccid0:[0-9a-f]{4}:[0-9a-f]{4}:slot0  empty  -', listed))
    text, ok = machine.run('smartcard atr', 'ATR', 30)
    machine.check('powering the card on: no card', not ok and 'no card in the reader' in text)
    text, ok = machine.run('smartcard wait 2', 'WAIT', 20)
    machine.check('waiting for a card: no change in 2 s', not ok and 'reader 0: empty' in text and 'no change' in text)
    text, ok = machine.run('drivers inject usb-ccid crash-every=2', 'INJECT')
    machine.check('crash-every injected into usb-ccid', ok)
    machine.collect(7)
    machine.run('drivers inject usb-ccid clear', 'CLEAR')
    machine.collect(4)
    text, ok = machine.run('drivers', 'DRIVERS')
    machine.check('usb-ccid restarted and runs (' + relay_line(text, 'usb-ccid').strip() + ')',
                  restarts_of(text, 'usb-ccid') >= 1 and 'running' in relay_line(text, 'usb-ccid'))
    listed = ''
    for attempt in range(10):
        listed, ok = machine.run('smartcard readers', 'AGAIN%d' % attempt)
        if 'slot0  empty' in listed:
            break
        machine.collect(2)
    machine.check('the reader came back to the service', 'slot0  empty' in listed)
    removal = len(machine.received)
    machine.monitor('device_del ccid')
    machine.collect(6)
    removed = machine.text(removal)
    machine.check('the relay is told it went', re.search(r'\[relay\] usb-ccid: usb:[^\r\n]* was removed', removed))
    machine.check('the ledger finds nothing left of usb-ccid after its removal',
                  re.search(r'\[ledger\] [^\r\n]*\(usb-ccid\): nothing left after its removal', removed) and
                  'left after its removal:' not in removed)
    text, ok = machine.run('smartcard readers', 'GONE')
    machine.check('the reader left the service', ok and 'no smart card readers' in text)
    machine.stop()
    return machine.report('smartcard')


def place_of(listing, ids):
    found = re.search(r'^(\S+)  ID ' + ids, listing, re.M)
    return found.group(1) if found else ''


def run_raw():
    machine = Machine('raw', '', [])
    shell = machine.serial_in is not None and machine.wait_for('fpos:/$ ', 150)
    machine.check('the shell runs', shell)
    if not shell:
        machine.stop()
        return machine.report('raw')
    media = os.path.abspath(os.path.join(machine.work, 'mtp'))
    os.makedirs(media)
    with open(os.path.join(media, 'note.txt'), 'w') as note:
        note.write('hello from the host\n')
    added = machine.monitor('device_add usb-mtp,bus=xhci.0,id=mtp,rootdir=' + media + ',readonly=on')
    machine.check('QEMU added usb-mtp', 'rror' not in added)
    machine.monitor('device_add usb-kbd,bus=xhci.0,id=keyboard')
    machine.collect(6)
    listing, ok = machine.run('lsusb', 'LIST')
    place = place_of(listing, '46f4:0004')
    keyboard = place_of(listing, '0627:0001')
    machine.check('lsusb lists the MTP device, its interface free (' + place + ')',
                  ok and place and re.search(re.escape(place) + r':1\.0  06/01/01 image, 3 endpoints  -', listing))
    machine.check('lsusb lists the keyboard, its interface the kernel\'s (' + keyboard + ')',
                  keyboard and re.search(re.escape(keyboard) + r':1\.0  03/01/01 HID, 1 endpoints  \S', listing) and
                  not re.search(re.escape(keyboard) + r':1\.0  [^\r\n]*  -\r?$', listing, re.M))
    text, ok = machine.run('lsusb -v -d 46f4:0004', 'VERBOSE')
    machine.check('lsusb -v reads the descriptors',
                  ok and 'interface 0 setting 0: class 06' in text and re.search(r'endpoint 8\d bulk', text))
    text, ok = machine.run('libusbtest list', 'LUSB', 30)
    machine.check('libusbtest list: the device and its interface',
                  ok and 'device 46f4:0004' in text and 'interface 0 class 06/01/01' in text and
                  'libusbtest: ok' in text)
    text, ok = machine.run('libusbtest control 46f4:0004', 'CONTROL', 30)
    machine.check('libusbtest control: GET_STATUS, the device descriptor, the product string',
                  ok and re.search(r'status [0-9a-f]{4}', text) and 'device descriptor read, vendor 46f4' in text and
                  'product "' in text and 'libusbtest: ok' in text)
    text, ok = machine.run('libusbtest mtp 46f4:0004', 'MTP', 40)
    machine.check('libusbtest mtp: GetDeviceInfo by bulk transfers',
                  ok and 'command sent' in text and 'response OK' in text and 'libusbtest: ok' in text)
    # libusb's own examples, built from the release unchanged.
    text, ok = machine.run('listdevs', 'LISTDEVS', 30)
    machine.check("libusb's listdevs lists both devices with their bus, address and port",
                  ok and re.search(r'46f4:0004 \(bus \d+, device \d+\) path: \d+', text) and
                  re.search(r'0627:0001 \(bus \d+, device \d+\) path: \d+', text))
    text, ok = machine.run('testlibusb -v', 'TESTLIBUSB', 40)
    machine.check("libusb's testlibusb -v: the MTP device, its strings read by control transfers and its descriptors",
                  ok and re.search(r'Dev \(bus \d+, device \d+\): 46F4 - 0004 speed: \S+', text) and
                  re.search(r'Product:\s+\S', text) and re.search(r'bInterfaceClass:\s+6\b', text) and
                  re.search(r'bEndpointAddress:\s+8[0-9a-f]h', text))
    machine.check('and the keyboard, whose interface the kernel has, listed without being opened',
                  re.search(r'Dev \(bus \d+, device \d+\): 0627 - 0001', text) and
                  re.search(r'bInterfaceClass:\s+3\b', text))
    listing, ok = machine.run('lsusb -d 46f4:0004', 'AFTER')
    machine.check('the interface is free again after the program ended',
                  ok and re.search(re.escape(place) + r':1\.0  06/01/01 [^\r\n]*  -', listing))
    if keyboard:
        text, ok = machine.run('lsusb access ' + keyboard + ' 0', 'BUSY')
        machine.check('the keyboard\'s interface is busy', not ok and 'not opened: error 16' in text)
    text, ok = machine.run("su user -c 'lsusb access " + place + " 0'", 'REFUSED', 30)
    machine.check('the user (not in group usb) is refused by the driver service',
                  not ok and 'did not authorize' in text)
    text, ok = machine.run("su user -c 'libusbtest control 46f4:0004'", 'LREFUSED', 30)
    machine.check('libusbtest as the user: refused', not ok and 'cannot open 46f4:0004' in text)
    machine.run("echo '46f4:0004 user' >> /etc/drivers/usb-access", 'RULE')
    text, ok = machine.run("su user -c 'libusbtest mtp 46f4:0004'", 'ALLOWED', 40)
    machine.check('with a rule for its group the user is authorized: libusbtest mtp works',
                  ok and 'response OK' in text and 'libusbtest: ok' in text)
    text, ok = machine.run('log -c Security', 'SECURITY')
    machine.check('the Security log has the refusal and the authorization',
                  ok and ('raw USB access refused: ' + place + ' interface 0 (46f4:0004) for user') in text and
                  ('raw USB access: ' + place + ' interface 0 (46f4:0004) for user (46f4:0004 user)') in text)
    command = 'libusbtest hotplug 46f4:0004 40'
    start = machine.start_command(command, 'HOTPLUG')
    watching = machine.wait_for('watching 46f4:0004', 20, start)
    removal = len(machine.received)
    machine.monitor('device_del mtp')
    machine.collect(5)
    machine.monitor('device_add usb-mtp,bus=xhci.0,id=mtp,rootdir=' + media + ',readonly=on')
    end = time.time() + 40
    while time.time() < end and machine.finished('HOTPLUG', start, command) is None:
        machine.collect(0.5)
    text = machine.text(start)
    machine.check('libusbtest hotplug: the device left and arrived',
                  watching and machine.finished('HOTPLUG', start, command) and 'left 46f4:0004' in text and
                  'arrived 46f4:0004' in text and 'libusbtest: ok' in text)
    removed = machine.text(removal)
    machine.check('the ledger finds nothing left after the MTP device\'s removal',
                  'left after its removal:' not in removed)
    machine.stop()
    return machine.report('raw')


sections = {'serial': run_serial, 'printing': run_printing, 'fingerprint': run_fingerprint,
            'smartcard': run_smartcard, 'raw': run_raw}
wanted = os.environ.get('U3_TESTS', ','.join(sections)).split(',')
passed = True
for name in wanted:
    passed = sections[name]() and passed
if not passed:
    print('USB U3 DRIVER TEST FAILED')
    sys.exit(1)
print('USB U3 DRIVER TEST PASSED')
