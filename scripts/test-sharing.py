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
Connection sharing test: two systems in QEMU, a router and a client.

  - the router has QEMU's user network as its uplink (eth0) and a
    second virtio-net card (eth1) on a UDP socket network that only the
    client's card (its eth0) is on;
  - on the router, netshare shares eth0's connection with eth1: eth1
    gets 10.42.0.1/24, the network service serves DHCP and DNS there,
    and the kernel translates what the client sends out;
  - the client gets an address by DHCP (10.42.0.100), pings the router
    and, through the translator, QEMU's gateway (10.0.2.2), hears
    "time to live exceeded" from the router for a datagram that cannot
    get further, resolves a name through the router's DNS forwarder
    (which asks a DNS server this script runs on the host, as
    10.0.2.2:port) and fetches a page over HTTP from a server this
    script runs on the host, by that name;
  - the router lists the flows, and when sharing stops the client
    reaches nothing beyond it any more.

    test-sharing.py <esp-directory> <system-disk-image>

Prints "SHARING QEMU TEST PASSED" and exits with 0 when every check
passed.
"""
import http.server
import os
import shutil
import socket
import socketserver
import struct
import subprocess
import sys
import threading
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'sharing-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)

PAGE = b'shared through the translator: 7f3a9c\n'
SHARED_NAME = 'shared.test'


# --- The host's side: a DNS server and a web server ----------------------

def dns_answer(query):
    """An answer to a DNS query: SHARED_NAME's A record is 10.0.2.2
    (the host as QEMU's user network shows it); other names do not
    exist."""
    if len(query) < 12:
        return None
    identifier, flags, questions = struct.unpack('!HHH', query[:6])
    if questions != 1:
        return None
    position = 12
    labels = []
    while position < len(query) and query[position] != 0:
        length = query[position]
        labels.append(query[position + 1:position + 1 + length].decode(errors='replace'))
        position += 1 + length
    position += 1
    if position + 4 > len(query):
        return None
    question_type, _ = struct.unpack('!HH', query[position:position + 4])
    question = query[12:position + 4]
    name = '.'.join(labels).lower()
    answers = b''
    count = 0
    code = 0
    if name == SHARED_NAME:
        if question_type == 1:
            answers = struct.pack('!HHHLH', 0xC00C, 1, 1, 60, 4) + bytes([10, 0, 2, 2])
            count = 1
    else:
        code = 3
    header = struct.pack('!HHHHHH', identifier, 0x8180 | code | (flags & 0x0100), 1, count, 0, 0)
    return header + question + answers


dns_queries = []


def serve_dns(server):
    while True:
        try:
            query, peer = server.recvfrom(4096)
        except OSError:
            return
        dns_queries.append(query)
        answer = dns_answer(query)
        if answer:
            server.sendto(answer, peer)


dns_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
dns_socket.bind(('127.0.0.1', 0))
dns_port = dns_socket.getsockname()[1]
threading.Thread(target=serve_dns, args=(dns_socket,), daemon=True).start()


class PageHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain')
        self.send_header('Content-Length', str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, format, *arguments):
        pass


http_server = socketserver.TCPServer(('127.0.0.1', 0), PageHandler)
http_port = http_server.server_address[1]
threading.Thread(target=http_server.serve_forever, daemon=True).start()


def free_udp_port():
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    probe.bind(('127.0.0.1', 0))
    port = probe.getsockname()[1]
    probe.close()
    return port


router_port, client_port = free_udp_port(), free_udp_port()

# --- The two systems ------------------------------------------------------

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
accelerated = os.environ.get('ACCEL') == 'kvm'


class Machine:
    def __init__(self, name, network_arguments):
        self.name = name
        self.directory = os.path.join(work, name)
        os.makedirs(self.directory)
        shutil.copytree(esp_directory, os.path.join(self.directory, 'esp'))
        with open(os.path.join(self.directory, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
            options.write('test-exit mode=text autologin=root\n')
        subprocess.run(['cp', '--reflink=auto', system_disk, os.path.join(self.directory, 'system.img')],
                       check=True)
        shutil.copy(firmware_variables, os.path.join(self.directory, 'vars.fd'))
        for suffix in ('.in', '.out'):
            os.mkfifo(os.path.join(self.directory, 'serial' + suffix))
        self.qemu = subprocess.Popen([
            'qemu-system-x86_64', '-machine', 'q35',
            *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
            '-m', '512M', '-smp', '2',
            '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
            '-drive', 'if=pflash,format=raw,file=' + os.path.join(self.directory, 'vars.fd'),
            # virtio disks: QEMU 11.1's firmware under KVM can stall before
            # any boot entry when a SATA disk is attached (half the boots on
            # some hosts); SATA itself is covered by the other QEMU tests.
            '-drive', 'if=virtio,format=raw,file=fat:rw:' + os.path.join(self.directory, 'esp'),
            '-drive', 'if=virtio,format=raw,file=' + os.path.join(self.directory, 'system.img'),
            '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
            *network_arguments,
            '-serial', 'pipe:' + os.path.join(self.directory, 'serial'),
            '-display', 'none', '-no-reboot'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.directory, 'qemu-errors.log'), 'wb'))
        self.serial_out = os.open(os.path.join(self.directory, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
        self.received = bytearray()
        self.serial_in = None
        self.marker = 0

    def save_log(self):
        with open(os.path.join(self.directory, 'serial.log'), 'wb') as log:
            log.write(self.received)

    def open_input(self):
        deadline = time.time() + 60
        while time.time() < deadline:
            if self.qemu.poll() is not None:
                break
            try:
                descriptor = os.open(os.path.join(self.directory, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
                os.set_blocking(descriptor, True)
                self.serial_in = os.fdopen(descriptor, 'wb', buffering=0)
                return
            except OSError:
                time.sleep(0.1)
        give_up(self.name + ': QEMU did not start (errors in ' +
                os.path.join(self.directory, 'qemu-errors.log') + ')')

    def collect(self):
        while True:
            try:
                chunk = os.read(self.serial_out, 4096)
            except BlockingIOError:
                return
            if not chunk:
                return
            self.received.extend(chunk)

    def wait_for(self, text, seconds, start=0):
        deadline = time.time() + seconds
        while time.time() < deadline:
            machines_collect()
            if text.encode() in self.received[start:]:
                return True
            time.sleep(0.1)
        return False

    def type(self, data):
        try:
            for byte in data:
                self.serial_in.write(bytes([byte]))
                time.sleep(0.01)
        except BrokenPipeError:
            give_up(self.name + ': QEMU ended during the test')

    def shell(self, command, seconds=60):
        """Runs command on the serial shell; what it printed after the typing."""
        self.marker += 1
        marker = 'SMARK%d' % self.marker
        start = len(self.received)
        self.type(command.encode() + b'; m=DONE; echo ' + marker.encode() + b' $m\r')
        self.wait_for(marker + ' DONE', seconds, start)
        return bytes(self.received[start:]).decode(errors='replace')

    def until(self, command, text, seconds):
        deadline = time.time() + seconds
        output = ''
        while time.time() < deadline:
            output = self.shell(command, 30)
            if text in output:
                return True, output
            time.sleep(1)
        return False, output

    def stop(self):
        if self.qemu.poll() is None:
            try:
                self.type(b'poweroff\r')
                self.qemu.wait(60)
            except (subprocess.TimeoutExpired, SystemExit):
                self.qemu.kill()
        self.save_log()


machines = []


def machines_collect():
    for machine in machines:
        machine.collect()


def give_up(message):
    for machine in machines:
        machine.save_log()
        if machine.qemu.poll() is None:
            machine.qemu.kill()
    print('SHARING QEMU TEST FAILED: ' + message + ' (serial logs in ' + work + ')')
    sys.exit(1)


router = Machine('router', [
    '-netdev', 'user,id=uplink', '-device', 'virtio-net-pci,netdev=uplink,mac=52:54:00:12:34:56',
    '-netdev', 'socket,id=shared,udp=127.0.0.1:%d,localaddr=127.0.0.1:%d' % (client_port, router_port),
    '-device', 'virtio-net-pci,netdev=shared,mac=52:54:00:12:34:57'])
machines.append(router)
client = Machine('client', [
    '-netdev', 'socket,id=shared,udp=127.0.0.1:%d,localaddr=127.0.0.1:%d' % (router_port, client_port),
    '-device', 'virtio-net-pci,netdev=shared,mac=52:54:00:12:34:60'])
machines.append(client)
router.open_input()
client.open_input()

checks = []


def check(name, condition, detail=''):
    checks.append((name, bool(condition)))
    print(('ok   ' if condition else 'FAIL ') + name, flush=True)
    if not condition and detail:
        print('  ' + detail.strip()[-1500:])


if not router.wait_for('fpos:/$ ', 300):
    give_up('the router\'s shell did not start')
if not client.wait_for('fpos:/$ ', 300):
    give_up('the client\'s shell did not start')

output = router.shell('ifconfig eth1')
check('the router has a second interface (eth1)', 'eth1' in output and '52:54:00:12:34:57' in output.lower(), output)
got, output = router.until('ifconfig eth0', '10.0.2.15', 60)
check('the router\'s uplink has its address by DHCP', got, output)

output = router.shell('netshare start eth0 eth1 --dns-server 10.0.2.2:%d' % dns_port, 60)
check('netshare shares eth0 with eth1', 'eth1: shares eth0' in output, output)
check('with DHCP and DNS', 'dhcp, dns' in output, output)
got, output = router.until('ifconfig eth1', '10.42.0.1', 30)
check('eth1 gets 10.42.0.1', got, output)
output = router.shell('cat /etc/settings/Network.settings')
check('the share is kept in Network.settings', '[Sharing]' in output and 'Uplink = "eth0"' in output, output)

got, output = client.until('ifconfig eth0', '10.42.0.100', 90)
check('the client gets 10.42.0.100 by DHCP from the router', got, output)
output = client.shell('route')
check('its default route goes through the router', '10.42.0.1' in output, output)

output = client.shell('ping -c 2 10.42.0.1', 40)
check('the client pings the router', ' 0% packet loss' in output or '2 received' in output, output)
output = client.shell('ping -c 3 10.0.2.2', 40)
check('the client pings QEMU\'s gateway through the translator',
      ' 0% packet loss' in output or '3 received' in output or '2 received' in output, output)
output = client.shell('ping -c 1 -t 1 10.0.2.2', 30)
check('a datagram whose time to live runs out at the router is answered', 'Time to live exceeded' in output, output)

output = client.shell('nslookup %s' % SHARED_NAME, 40)
check('the client resolves a name through the router\'s DNS forwarder', '10.0.2.2' in output and
      'Address' in output, output)
check('the forwarder asked the host\'s DNS server', len(dns_queries) > 0, str(len(dns_queries)))

output = client.shell('wget -q -O /tmp/page http://%s:%d/ && cat /tmp/page' % (SHARED_NAME, http_port), 60)
check('the client fetches a page over HTTP from the host by name', PAGE.decode().strip() in output, output)

output = router.shell('netshare connections')
# The DNS flows (UDP to port 53) are kept 30 s only, so may be gone.
check('the router lists the translated flows', '10.42.0.100' in output and 'tcp' in output and
      'icmp' in output and '10.0.2.15:' in output, output)
output = router.shell('netshare')
check('the router\'s status counts them', 'flows' in output and 'datagrams out' in output, output)
output = router.shell('netstat -s | grep -i forward')
check('the router counts forwarded datagrams', 'orward' in output, output)

output = router.shell('netshare stop eth1', 60)
check('sharing stops', 'nothing shared' in output, output)
output = client.shell('ping -c 2 -W 3 10.0.2.2', 30)
check('after it the client reaches nothing beyond the router', '100% packet loss' in output or
      '0 received' in output, output)

router.stop()
client.stop()
failed = [name for name, passed in checks if not passed]
if failed:
    print('SHARING QEMU TEST FAILED: %d of %d checks (serial logs in %s)' % (len(failed), len(checks), work))
    sys.exit(1)
print('SHARING QEMU TEST PASSED: %d checks' % len(checks))
