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
Wireless test: boots the system in text mode with the simulated radio
(boot option simradio) and plays eight access points with wifisim, then
drives the whole stack - the kernel's 802.11 layer, the wireless service
(the supplicant) and the network service's DHCP over wlan0 - with the
wifi command on the serial console:

  - the adapter is there (wlan0, "Simulated radio"), wifi scan lists the
    networks with their security, a hidden one stays hidden;
  - joining an open network, WPA2-Personal, WPA3-Personal (SAE with hash
    to element), a WPA2/WPA3 transition network (SAE by hunting and
    pecking), Enhanced Open (OWE) and a hidden WPA2 network: each gets
    192.168.N.100 by DHCP through the access point and pings its router;
  - a wrong password fails (WPA2 and WPA3) and is logged on the Security
    channel;
  - roaming: the access point joined grows weak and the station moves to
    the stronger one of the same network (reassociation, a new 4-way
    handshake) keeping its address; the access point vanishes (no more
    beacons) and the station joins the other;
  - the stored networks, forgetting one, the radio off and on.

    test-wireless.py <esp-directory> <system-disk-image>

Prints "WIRELESS TEST PASSED" and exits with 0 when every check passed.
"""
import os
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'wireless-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('test-exit mode=text autologin=root simradio\n')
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

accelerated = os.environ.get('ACCEL') == 'kvm'
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '512M', '-smp', '2',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-device', 'isa-debug-exit,iobase=0xf4,iosize=0x04',
    '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none', '-no-reboot'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
received = bytearray()


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def give_up(message):
    save_log()
    print('WIRELESS TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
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
    return False


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.01)
    except BrokenPipeError:
        give_up('QEMU ended during the test')


marker_number = [0]


def shell(command, seconds=60):
    """Runs command on the serial shell; what it printed after the typing."""
    marker_number[0] += 1
    marker = 'WMARK%d' % marker_number[0]
    start = len(received)
    separator = b' ' if command.rstrip().endswith('&') else b'; '
    type_on_serial(command.encode() + separator + b'm=DONE; echo ' + marker.encode() + b' $m\r')
    wait_for(marker + ' DONE', seconds, start)
    return bytes(received[start:]).decode(errors='replace')


checks = []


def check(name, condition, detail=''):
    checks.append((name, bool(condition)))
    print(('ok   ' if condition else 'FAIL ') + name, flush=True)
    if not condition and detail:
        print('  ' + detail.strip()[-1500:])


def until(command, text, seconds):
    """Runs command again and again until its output holds text."""
    deadline = time.time() + seconds
    output = ''
    while time.time() < deadline:
        output = shell(command, 30)
        if text in output:
            return True, output
        time.sleep(1)
    return False, output


if not wait_for('fpos:/$ ', 240):
    give_up('the shell did not start')

output = shell('wifi adapters')
check('wlan0 is the simulated radio', 'wlan0: Simulated radio' in output, output)
check('it does 2.4, 5 and 6 GHz', 'bands 2.4 5 6 GHz' in output, output)

access_points = [
    'ssid=OpenNet,security=open,channel=1,signal=-45,subnet=71',
    'ssid=Wpa2Net,security=wpa2,password=correct horse,channel=6,signal=-50,subnet=72',
    'ssid=Wpa3Net,security=wpa3,password=battery staple,channel=36,signal=-55,subnet=73',
    'ssid=MixedNet,security=transition,password=mixed password,channel=11,signal=-52,subnet=74,h2e=0',
    'ssid=OweNet,security=owe,channel=40,signal=-58,subnet=75',
    'ssid=HiddenNet,security=wpa2,password=hidden password,channel=44,hidden=1,signal=-60,subnet=76',
    'ssid=RoamNet,security=wpa2,password=roaming password,channel=1,signal=-55,subnet=77',
    'ssid=RoamNet,security=wpa2,password=roaming password,channel=149,signal=-78,subnet=77',
    'ssid=GuardNet,security=wpa3,password=guarded frames,channel=48,signal=-57,subnet=78,beaconprot=1,bip=gmac256',
    'ssid=GroupNet,security=wpa3,password=other groups,channel=157,signal=-56,subnet=79,groups=20;21',
    'ssid=ClogNet,security=wpa3,password=busy access point,channel=161,signal=-56,subnet=80,anticlog=1,h2e=0',
    'ssid=ExtNet,security=wpa3ext,password=extended key,channel=165,signal=-56,subnet=81,groups=20',
]
arguments = ' '.join('"%s"' % point for point in access_points)
shell('wifisim %s > /tmp/wifisim.log &' % arguments)
ready, output = until('tail -n 8 /tmp/wifisim.log', 'wifisim: ready', 30)
check('wifisim plays twelve access points', ready, output)

found, output = until('wifi scan', 'RoamNet', 60)
check('wifi scan lists the networks', found and 'OpenNet' in output and 'Wpa3Net' in output, output)
check('their security is told', 'WPA2-Personal' in output and 'WPA3-Personal' in output and
      'WPA2/WPA3-Personal' in output and 'Enhanced Open' in output and 'Open' in output, output)
check('the hidden network shows no name', 'HiddenNet' not in output and '(hidden)' in output, output)
check('5 GHz networks are found', '5 GHz' in output, output)


only = [name for name in os.environ.get('WIRELESS_TEST_ONLY', '').split(',') if name]


def join(ssid, password, subnet, extra=''):
    if only and ssid not in only:
        return True
    command = 'wifi connect %s %s %s' % (ssid, ("'%s'" % password) if password else '', extra)
    output = shell(command, 90)
    joined = 'connected to "%s"' % ssid in output
    check('joins %s' % ssid, joined, output)
    if not joined:
        print(shell('cat /tmp/wifisim.log | tail -n 20; wifi status; tail -n 30 /var/log/wireless.log'))
        return False
    address = '192.168.%d.100' % subnet
    got, ifconfig = until('ifconfig wlan0', address, 40)
    check('%s: wlan0 gets %s by DHCP' % (ssid, address), got, ifconfig)
    ping = shell('ping -c 2 192.168.%d.1' % subnet, 30)
    check('%s: the router answers ping' % ssid, '2 received' in ping or ' 0% packet loss' in ping, ping)
    return True


join('OpenNet', '', 71)
join('Wpa2Net', 'correct horse', 72)
status = shell('wifi status')
check('the status shows WPA2 (PSK, CCMP) on channel 6', 'PSK' in status and 'CCMP' in status and
      'channel 6' in status, status)
join('Wpa3Net', 'battery staple', 73)
log = shell('cat /tmp/wifisim.log')
check('WPA3 ran SAE with hash to element', 'SAE commit (hash to element)' in log and 'SAE done' in log, log)
join('MixedNet', 'mixed password', 74)
log = shell('cat /tmp/wifisim.log')
check('the transition network was joined with SAE by hunting and pecking',
      'SAE commit (hunting and pecking)' in log, log)
join('OweNet', '', 75)
log = shell('cat /tmp/wifisim.log')
check('Enhanced Open ran OWE and a 4-way handshake', '(OWE)' in log, log)
join('HiddenNet', 'hidden password', 76, '--hidden')


def control(line):
    # The control file appears whole (a rename), so wifisim never reads
    # it half written.
    shell('echo "%s" > /tmp/wifisim.next; mv /tmp/wifisim.next /tmp/wifisim.control' % line)


def guard_tests():
    """Management frame protection done by the 802.11 layer itself (the
    simulated radio, like hardware without it, leaves packet numbers and
    BIP to software): replays, BIP-GMAC-256, beacon protection."""
    if not join('GuardNet', 'guarded frames', 78):
        return
    log = shell('cat /tmp/wifisim.log')
    check('GuardNet: the station asked for beacon protection and got the BIGTK',
          'ap 8: beacon protection key sent' in log, log)
    status = shell('wifi status')
    check('GuardNet: management frames and beacons are protected, in software',
          'protection: management frames, beacons' in status and 'BIP in software' in status, status)
    shell('ping -c 1 192.168.78.1', 30)
    control('replay 8')
    dropped, status = until('wifi status', 'dropped: 1 replays', 20)
    check('a replayed data frame is dropped (packet number check)', dropped, status)
    control('forged-beacon 8')
    forged, status = until('wifi status', 'beacons failing protection', 20)
    check('a beacon with a forged MME is refused', forged and ', 0 beacons failing' not in status, status)
    control('unprotected-deauth 8')
    shell('sleep 2')
    status = shell('wifi status')
    check('an unprotected deauthentication is ignored', 'connected "GuardNet"' in status, status)
    control('forged-broadcast-deauth 8')
    forged, status = until('wifi status', '1 management frames failing BIP', 20)
    check('a broadcast deauthentication failing BIP-GMAC-256 is ignored',
          forged and 'connected "GuardNet"' in status, status)
    control('broadcast-deauth 8')
    left, log = until('tail -n 40 /var/log/wireless.log', 'lost "GuardNet"', 30)
    check('a broadcast deauthentication with a valid MME is obeyed', left, log)


if not only or 'GuardNet' in only:
    guard_tests()

# SAE beyond group 19 (constant-time arithmetic on P-384 and P-521).
if join('GroupNet', 'other groups', 79):
    log = shell('grep "ap 9:" /tmp/wifisim.log')
    check('GroupNet: group 19 is refused and the station moves to group 20',
          'SAE group 19 refused' in log and 'SAE group 20 taken' in log, log)
if join('ClogNet', 'busy access point', 80):
    log = shell('grep "ap 10:" /tmp/wifisim.log')
    check('ClogNet: the access point asks for an anti-clogging token and the station brings it',
          'anti-clogging token asked for' in log and 'anti-clogging token checked' in log, log)
if join('ExtNet', 'extended key', 81):
    log = shell('grep "ap 11:" /tmp/wifisim.log')
    check('ExtNet: SAE-EXT-KEY (AKM 24) on group 20, a PMK of 48 bytes and a 24-byte EAPOL MIC',
          'SAE-EXT-KEY, PMK of 48 bytes' in log and '4-way handshake done' in log, log)
    status = shell('wifi status')
    check('ExtNet: the status shows SAE-EXT', 'SAE-EXT' in status, status)

output = shell("wifi connect Wpa2Net 'wrong password!'", 90)
check('a wrong WPA2 password fails', 'wrong password' in output, output)
output = shell("wifi connect Wpa3Net 'wrong password!'", 90)
check('a wrong WPA3 password fails', 'wrong password' in output, output)
output = shell('log -c Security | tail -n 5', 30)
check('the failures are on the Security channel', 'could not join' in output, output)

# Roaming on signal, then on beacon loss.
join('RoamNet', 'roaming password', 77)
status = shell('wifi status')
check('RoamNet is joined on the stronger access point (channel 1)', 'channel 1 ' in status, status)
# The control file appears whole (a rename), so wifisim never reads it
# half written.
shell('echo "signal 6 -88" > /tmp/wifisim.next; mv /tmp/wifisim.next /tmp/wifisim.control')
roamed, log = until('tail -n 8 /tmp/wifisim.log', 'ap 7: reassociated', 60)
check('weak signal: the station roams to the other access point', roamed, log)
handshake, log = until('tail -n 8 /tmp/wifisim.log', 'ap 7: 4-way handshake done', 30)
check('a new 4-way handshake after roaming', handshake, log)
connected, status = until('wifi status', 'connected "RoamNet"', 30)
check('connected after roaming, on channel 149', connected and 'channel 149' in status, status)
ping = shell('ping -c 2 192.168.77.1', 30)
check('the address is kept and the router answers', '2 received' in ping or ' 0% packet loss' in ping, ping)
shell('echo "signal 6 -50" > /tmp/wifisim.next; mv /tmp/wifisim.next /tmp/wifisim.control; '
      'sleep 2; echo "remove 7" > /tmp/wifisim.next; mv /tmp/wifisim.next /tmp/wifisim.control')
back, log = until('tail -n 8 /tmp/wifisim.log', 'ap 6: associated', 60)
check('beacons lost: the station joins the remaining access point', back, log)
connected, status = until('wifi status', 'connected "RoamNet"', 40)
check('connected again after beacon loss', connected and 'channel 1 ' in status, status)

output = shell('wifi networks')
check('the joined networks are stored', 'Wpa2Net' in output and 'HiddenNet' in output and 'hidden' in output, output)
output = shell('ls -l /etc/wireless/networks')
check('the stored networks are root only', '-rw-------' in output, output)
shell('wifi forget OpenNet')
output = shell('wifi networks')
check('a network is forgotten', 'OpenNet' not in output, output)
shell('wifi radio off')
output = shell('wifi status')
check('the radio turns off', 'radio off' in output, output)
shell('wifi radio on')
output = shell('wifi adapters')
check('and on again', 'radio on' in output, output)

save_log()
type_on_serial(b'poweroff\r')
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu.kill()
failed = [name for name, passed in checks if not passed]
if failed:
    print('WIRELESS TEST FAILED: %d of %d checks (serial log in %s)' % (len(failed), len(checks), serial_log))
    sys.exit(1)
print('WIRELESS TEST PASSED: %d checks' % len(checks))
