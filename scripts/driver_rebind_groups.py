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
The driver rebind test's later parts (scripts/test-driver-rebind.py runs
them): the wireless layer's unregister path on the simulated radio's
node, the ACPI platform drivers on the test SSDT's devices, and the PCI
devices QEMU has for the drivers converted with them (the 6300ESB
watchdog), and the displays (bochs, the console's, and virtio-gpu) with
the display server keeping them open.

Each part gets the test's helpers (`t`: run, action, check, started,
removal_check, resolved, wait_for, collect, received, type_line) and returns
nothing; its checks go to t.check.
"""
import os
import re
import shutil
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def compile_table(work):
    """The parts' SSDT (tools/DriverRebindTest/rebind-devices.asl),
    compiled with iasl; None without iasl."""
    source = os.path.join(ROOT, 'tools', 'DriverRebindTest', 'rebind-devices.asl')
    if shutil.which('iasl') is None:
        return None
    output = os.path.join(work, 'rebind-devices')
    subprocess.run(['iasl', '-p', output, source], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return output + '.aml'


def until(t, command, text, seconds):
    """Runs command until its output has text (seconds at most)."""
    output = ''
    for _ in range(max(1, seconds // 2)):
        output, _ = t.run(command, 30)
        if text in output:
            return True, output
        t.collect(2)
    return False, output


def lifecycle(t, what, device, works, extra_checks=None, rebind_driver=None, cycles=3):
    """restart, rebind, unbind, bind and cycle of device, each with
    nothing left in the ledger; works() says whether its users go on
    (and, unbound, that they do not: works(False))."""
    for command in ('restart', 'rebind'):
        start = len(t.received)
        if command == 'rebind' and rebind_driver is not None:
            text, ok = t.run('devices rebind %s %s --yes' % (device, rebind_driver), 120)
            t.collect(2)
            t.check('%s: devices rebind done' % what, ok and ': done' in text)
        else:
            t.action(command, device, what)
        t.removal_check('%s %s' % (what, command), start)
        t.check('%s: started again after the %s' % (what, command), t.started(device))
        t.check('%s: works after the %s' % (what, command), works(True))
        if extra_checks is not None:
            extra_checks(command, start)
    start = len(t.received)
    t.action('unbind', device, what)
    t.removal_check(what + ' unbind', start)
    text, _ = t.run('devices show ' + device)
    t.check(what + ': unbound', 'unbound' in text.lower())
    t.check(what + ': its users fail while unbound', works(False))
    t.action('bind', device, what)
    t.check(what + ': started after the bind', t.started(device))
    t.check(what + ': works after the bind', works(True))
    if cycles:
        text, ok = t.run('devices cycle %s %d --yes' % (device, cycles), 300)
        t.check('%s: %d cycles with 0 leaks' % (what, cycles),
                ok and re.search(r'cycle: done, %d cycles, 0 leaks' % cycles, text) is not None)


# --- wireless --------------------------------------------------------------------

ACCESS_POINT = 'ssid=RebindNet,security=wpa2,password=rebind password,channel=6,signal=-50,subnet=91'


def wireless_part(t):
    """The simulated radio's node (FPOS0003): connected to wifisim's
    access point, restarted, rebound, unbound and bound; wlan0 stays,
    the station leaves and joins again, the router answers."""
    output, _ = t.run('wifi adapters')
    t.check('wireless: wlan0 is the simulated radio\'s node', 'wlan0: Simulated radio' in output)
    t.type_line('wifisim "%s" > /tmp/wifisim.log &' % ACCESS_POINT)
    t.collect(1)
    ready, _ = until(t, 'tail -n 4 /tmp/wifisim.log', 'wifisim: ready', 30)
    t.check('wireless: wifisim plays the access point', ready)
    device = t.resolved('FPOS0003:00')

    def connected():
        found, _ = until(t, 'wifi scan', 'RebindNet', 30)
        if not found:
            return False
        output, _ = t.run("wifi connect RebindNet 'rebind password'", 90)
        if 'connected to "RebindNet"' not in output:
            return False
        got, _ = until(t, 'ifconfig wlan0', '192.168.91.100', 40)
        ping, _ = t.run('ping -c 2 192.168.91.1', 30)
        return got and ('2 received' in ping or ' 0% packet loss' in ping)

    def works(expected):
        if not expected:
            output, _ = t.run('wifi adapters')
            refused, _ = t.run("wifi connect RebindNet 'rebind password'", 60)
            return 'wlan0' in output and 'the adapter failed' in output and 'connected to' not in refused
        output, _ = t.run('wifi adapters')
        return 'wlan0: Simulated radio' in output and 'radio on' in output and connected()

    t.check('wireless: joins RebindNet and pings its router', works(True))

    def left(command, start):
        t.check('wireless: the station left its network on the ' + command,
                t.wait_for('wlan0: its driver is gone', 10, start))
        t.check('wireless: the adapter came back to its driver after the ' + command,
                t.wait_for('wlan0: back with its driver', 10, start))
    lifecycle(t, 'wireless', device, works, left, rebind_driver='simulated-radio')


# --- platform --------------------------------------------------------------------

PLATFORM_DEVICES = (
    # (what, hardware id, its driver)
    ('gpio-sim', 'FPOS0002:00', 'gpio-sim'),
    ('acpi-fan', 'PNP0C0B:00', 'acpi-fan'),
    ('intel-vbtn', 'INT33D6:00', 'intel-vbtn'),
)


def platform_part(t):
    """The test SSDT's platform devices: each restarted, rebound, unbound
    and bound, then cycled, with nothing left after each stop."""
    for what, name, driver in PLATFORM_DEVICES:
        device = t.resolved(name)
        t.check(what + ': started', t.started(device))

        def works(expected, device=device, driver=driver):
            text, _ = t.run('devices show ' + device)
            return ('started by ' + driver in text) == expected
        lifecycle(t, what, device, works, rebind_driver=driver)


# --- PCI -------------------------------------------------------------------------

PCI_DEVICES = ['-device', 'i6300esb']


def pci_part(t):
    """QEMU's PCI devices for the drivers converted with the wireless
    ones: the 6300ESB watchdog (handed over across its restart)."""
    device = '8086:25ab'
    t.check('i6300esb: started', t.started(device))

    def works(expected):
        text, _ = t.run('devices show ' + device)
        return ('started by i6300esb' in text) == expected
    lifecycle(t, 'i6300esb', device, works)


# --- displays --------------------------------------------------------------------

# The standard VGA (bochs, 1234:1111) is QEMU's own: the console's
# display. A virtio GPU is the second.
DISPLAY_DEVICES = ['-device', 'virtio-gpu-pci,id=video1,xres=1024,yres=768']
BOCHS = '1234:1111'
VIRTIO_GPU = '1af4:1050'
# The classic theme's plain desktop, and wintest's window colour.
DESKTOP = '2f5f7a'
WINDOW = '80c0f0'


def settled_screen(t, device, good, seconds=20):
    """Screen dumps of device until good(dump) (seconds at most)."""
    dump = t.take_screen(device)
    for _ in range(seconds):
        if good(dump):
            return True, dump
        t.collect(1)
        dump = t.take_screen(device)
    return good(dump), dump


def console_shows(dump):
    """The text console's picture: the firmware's mode with text on it."""
    return dump.size[0] >= 640 and dump.colours >= 2


def display_part(t):
    """The displays' stop (the display hold, Drivers.DisplayHolds; the
    graphics device unplug, Graphics.DeviceUnplug): bochs with the text
    console on it, then bochs and virtio-gpu with the display server
    keeping both open - restarted, rebound, unbound and bound, then
    cycled 3 times, nothing left after each removal."""
    t.check('bochs: started', t.started(BOCHS))
    t.check('virtio-gpu: started', t.started(VIRTIO_GPU))
    t.run('echo console before the display tests')
    shown, _ = settled_screen(t, '', console_shows)
    t.check('bochs: the console shows text', shown)

    def console_works(expected):
        t.run('echo console after the action')
        if expected:
            return settled_screen(t, '', console_shows)[0]
        # Unbound: blanked (bochs_hw_blank), nothing drawn.
        return settled_screen(t, '', lambda dump: dump.colours <= 1, 5)[0]

    def console_back(command, start):
        t.check('bochs: the console\'s display taken back after the ' + command,
                t.wait_for('display: its driver is back', 10, start))
    lifecycle(t, 'bochs (console)', BOCHS, console_works, console_back)

    # The display server on both: the desktop and a window on each.
    t.run('settings set -s Appearance/Theme classic')
    start = len(t.received)
    t.type_line('displayserver &')
    ready = t.wait_for('displayserver: ready', 40, start)
    placed = re.search(rb'displayserver: display 1: (\d+)x(\d+) at (\d+),0, \d+ DPI, scale (\d+)%',
                       bytes(t.received[start:]))
    t.check('the display server opens both displays', ready and placed is not None)
    first = re.search(rb'displayserver: ready \((\d+)x(\d+), \d+ DPI, scale (\d+)%', bytes(t.received[start:]))
    first_scale = int(first.group(3)) if first else 100
    second_left = int(placed.group(3)) if placed else 1280
    second_scale = int(placed.group(4)) if placed else 100
    t.collect(2)
    t.type_line('wintest -t First -x 100 -y 100 -c 80C0F0 > /tmp/first.log &')
    t.collect(2)
    logical_left = second_left * 100 // first_scale
    t.type_line('wintest -t Second -x %d -y 100 -c 80C0F0 > /tmp/second.log &' % (logical_left + 100))
    t.collect(3)
    # Each window's middle (300x200 logical units) in its display's pixels.
    first_window = ((100 + 150) * first_scale // 100, (100 + 100) * first_scale // 100)
    second_window = ((100 + 150) * second_scale // 100, (100 + 100) * second_scale // 100)

    def desktop_on(window, corner):
        def good(dump):
            return dump(*corner) == DESKTOP and dump(*window) == WINDOW
        return good

    first_good = desktop_on(first_window, (1200, 400))
    second_good = desktop_on(second_window, (1000, 600))
    t.check('bochs: the desktop and its window', settled_screen(t, '', first_good)[0])
    t.check('virtio-gpu: the desktop and its window', settled_screen(t, 'video1', second_good)[0])

    def server_alive():
        text, ok = t.run('ps')
        return ok and 'displayserver' in text and text.count('wintest') >= 2

    for what, device, number, qemu_id, good in (('bochs', BOCHS, 0, '', first_good),
                                                 ('virtio-gpu', VIRTIO_GPU, 1, 'video1', second_good)):
        def works(expected, qemu_id=qemu_id, good=good):
            if expected:
                back = settled_screen(t, qemu_id, good)[0]
                return back and server_alive()
            # Unbound: the desktop is shown nowhere, the server still runs.
            gone = settled_screen(t, qemu_id, lambda dump: not good(dump), 5)[0]
            return gone and server_alive()

        def followed(command, start, number=number, what=what):
            t.check('%s: the display server saw its display go and come back after the %s' % (what, command),
                    t.wait_for('displayserver: display %d back' % number, 20, start))
        lifecycle(t, what + ' (display server)', device, works, followed)

