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

"""Native (device tree) boot test of the AArch64 build in QEMU.

    test-arm64-native.py <fpos.img> <system-disk-image>

QEMU's virt machine loads build/arm64/native/fpos.img as it would load
Linux (-kernel, Linux arm64 Image header), with the system image as the
initial RAM disk (-initrd) and the kernel options as -append; no UEFI
firmware, no ACPI: everything comes from the device tree QEMU makes.

    1. EL1 (the boot stub and kernel entered at EL1, PSCI by HVC), four
       Cortex-A76 processors, a virtio network card and a ramfb screen;
       "test-exit init=/bin/true": the kernel ends QEMU once /bin/true
       ran from the RAM disk.
    2. The same at EL2 (virtualization=on, as the Raspberry Pi's firmware
       enters: PSCI by SMC).
    3. The network over the virtio card: netlog=10.0.2.2:PORT (QEMU's
       user networking hands that to this machine's loopback, where this
       script listens) with the kernel's own DHCP, and the kernel debug
       shell on TCP (netshell=2323, forwarded from a local port), which
       must answer "help": the inbound TCP path an SSH session uses too.

Each boot must show the stub's messages, the device tree's platform
devices, the GIC, timer and PSCI, every processor, the PCI devices with
the BARs the kernel assigned, the framebuffer, and the system volume on
the RAM disk. A compressed system image (.xz or .gz, as make serves it)
must be unpacked by the kernel, which logs the sizes and the time. Serial logs stay next to the image
(test-arm64-native-el1.log, -el2.log, -gic3.log, -network.log). The gic3
case boots on a GICv3 at EL2, all from the tree: the distributor, the
redistributors and the ITS ("arm,gic-v3-its", message interrupts as
LPIs), the PL031 ("arm,pl031") and the PCI I/O window from the host's
"ranges" (an AC'97 card on a line interrupt). The dt-drivers case boots
on a GICv3 with driver.disable=rtc-pl031: the device tree's nodes must
have their drivers bound by compatible (the GIC, the
console's PL011, the ECAM host, the timer, PSCI, the fixed clock), the
virtio network card's function, and the PL031's node disabled, saying by what. The dt-stop
case drives device actions (docs/architecture/stop-and-start.md) through the TCP
debug shell's "device" command: the platform bus restarts (simple-pm-bus) and an
AC'97 card behind the tree's ECAM host restarts, each with nothing left in the
ledger; the fixed clock's plan is refused for its consumer, the console's PL011;
the console, the GIC, PSCI and the ECAM host refuse with their reasons. Not part
of make test; make arm64-native-test runs it.
"""

import os
import socket
import subprocess
import sys
import time

TIMEOUT = int(os.environ.get('TIMEOUT', '300'))


def qemu_command(image, system_image, options, log, el2=False, extra=(), gic=2):
    machine = 'virt,gic-version=%d' % gic + (',virtualization=on' if el2 else '')
    return ['qemu-system-aarch64', '-machine', machine, '-cpu', 'cortex-a76', '-smp', '4', '-m', '2G',
            '-display', 'none', '-monitor', 'none', '-serial', 'file:' + log, '-no-reboot',
            '-semihosting-config', 'enable=on,target=native',
            '-kernel', image, '-initrd', system_image, '-append', options,
            '-device', 'ramfb', *extra]


def read_log(path):
    try:
        with open(path, 'rb') as log:
            return log.read().decode('utf-8', errors='replace')
    except OSError:
        return ''


def check(name, log_path, expectations, status=None):
    text = read_log(log_path)
    missing = [what for what, needle in expectations if needle not in text]
    if status is not None and status != 1:
        missing.append('QEMU exit status 1 (was %s)' % status)
    if missing:
        print('ARM64 NATIVE (%s): failed (%s), missing:' % (name, log_path))
        for what in missing:
            print('    ' + what)
        return False
    print('ARM64 NATIVE (%s): passed (%s)' % (name, log_path))
    return True


COMPRESSED_IMAGE_KINDS = {'.xz': 'xz', '.gz': 'gzip'}


def unpacking_expectations(system_image):
    """The kernel's unpacking of a compressed RAM disk image."""
    kind = COMPRESSED_IMAGE_KINDS.get(os.path.splitext(system_image)[1])
    if kind is None:
        return []
    return [('the %s RAM disk image unpacked' % kind, '[ramdisk] %s image: compressed ' % kind)]


def boot_expectations(psci_conduit):
    return [
        ('the boot stub', 'FreePascalOS native boot'),
        ('the RAM disk found by the stub', 'RAM disk: '),
        ('the ramfb screen', 'Framebuffer: 1024 x 768, 32 bits'),
        ('the kernel started', 'kernel starting'),
        ('the device tree read', '[dt] Device tree of linux,dummy-virt'),
        ('GIC, timer and PSCI from the tree', 'PSCI 1.1 (%s)' % psci_conduit),
        ('four processors', '[smp] 4 processors running'),
        ('PCI BARs assigned', 'BARs assigned from the device tree'),
        ('the virtio network card', 'eth0: virtio network device'),
        ('the system volume on the RAM disk', 'System volume: /ramdisk0p1'),
        ('user mode ran /bin/true', '/bin/true exited with code 0'),
    ]


def run_to_exit(command):
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode
    except subprocess.TimeoutExpired:
        return 'timeout'


def free_port(kind=socket.SOCK_STREAM):
    with socket.socket(socket.AF_INET, kind) as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def network_case(image, system_image, log):
    """netlog and the TCP debug shell over virtio-net."""
    netlog = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    netlog.bind(('127.0.0.1', 0))
    netlog.settimeout(0.5)
    netlog_port = netlog.getsockname()[1]
    shell_port = free_port()
    options = 'init=/bin/true netlog=10.0.2.2:%d netshell=2323' % netlog_port
    extra = ['-netdev', 'user,id=net0,hostfwd=tcp:127.0.0.1:%d-:2323' % shell_port,
             '-device', 'virtio-net-pci,netdev=net0']
    qemu = subprocess.Popen(qemu_command(image, system_image, options, log, extra=extra),
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    lines = []
    shell_answer = b''
    deadline = time.time() + TIMEOUT
    try:
        while time.time() < deadline and qemu.poll() is None:
            try:
                data, _ = netlog.recvfrom(2048)
                lines.append(data.decode('utf-8', errors='replace'))
            except socket.timeout:
                pass
            if any('/bin/true exited' in line for line in lines):
                break
        try:
            with socket.create_connection(('127.0.0.1', shell_port), timeout=10) as shell:
                shell.settimeout(5)
                shell.sendall(b'help\n')
                end = time.time() + 10
                while time.time() < end and b'kshell> ' not in shell_answer[8:]:
                    try:
                        chunk = shell.recv(4096)
                    except socket.timeout:
                        break
                    if not chunk:
                        break
                    shell_answer += chunk
        except OSError:
            pass
    finally:
        qemu.kill()
        qemu.wait()
        netlog.close()
    with open(log + '.netlog', 'w') as received:
        received.write('\n'.join(lines) + '\n')
    text = '\n'.join(lines)
    missing = []
    if 'kernel starting' not in text:
        missing.append('the kernel log over netlog')
    if '/bin/true exited' not in text:
        missing.append('the log up to user mode over netlog')
    if b'kshell> ' not in shell_answer:
        missing.append('an answer from the TCP debug shell')
    if missing:
        print('ARM64 NATIVE (network): failed (%s, %s.netlog), missing:' % (log, log))
        for what in missing:
            print('    ' + what)
        return False
    print('ARM64 NATIVE (network): passed (%d netlog lines, the TCP shell answered)' % len(lines))
    return True


def shell_command(shell, command, seconds=30):
    """Sends command (None: nothing, for the first prompt) to the TCP debug
    shell; what it wrote up to the next prompt."""
    if command is not None:
        shell.sendall(command.encode() + b'\n')
    answer = b''
    end = time.time() + seconds
    while time.time() < end and b'kshell> ' not in answer:
        try:
            chunk = shell.recv(4096)
        except socket.timeout:
            continue
        if not chunk:
            break
        answer += chunk
    return answer.decode('utf-8', errors='replace')


def dt_stop_case(image, system_image, log):
    """Device actions on the device tree's nodes through the TCP shell."""
    netlog = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    netlog.bind(('127.0.0.1', 0))
    netlog.settimeout(0.5)
    netlog_port = netlog.getsockname()[1]
    shell_port = free_port()
    options = 'init=/bin/true netlog=10.0.2.2:%d netshell=2323' % netlog_port
    extra = ['-netdev', 'user,id=net0,hostfwd=tcp:127.0.0.1:%d-:2323' % shell_port,
             '-device', 'virtio-net-pci,netdev=net0',
             '-audiodev', 'none,id=native-sound', '-device', 'AC97,audiodev=native-sound,addr=05.0']
    qemu = subprocess.Popen(qemu_command(image, system_image, options, log, el2=True, extra=extra, gic=3),
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    lines = []
    answers = {}
    commands = [
        ('bus', 'device restart /platform-bus@c000000'),
        ('ac97', 'device restart 0000:00:05.0'),
        ('ac97 cycle', 'device cycle 0000:00:05.0'),
        ('clock', 'device check /apb-pclk'),
        ('console', 'device restart /pl011@9000000'),
        ('gic', 'device restart /intc@8000000'),
        ('psci', 'device restart /psci'),
        ('ecam', 'device restart /pcie@10000000'),
    ]
    deadline = time.time() + TIMEOUT
    try:
        while time.time() < deadline and qemu.poll() is None:
            try:
                data, _ = netlog.recvfrom(2048)
                lines.append(data.decode('utf-8', errors='replace'))
            except socket.timeout:
                pass
            if any('/bin/true exited' in line for line in lines):
                break
        try:
            with socket.create_connection(('127.0.0.1', shell_port), timeout=10) as shell:
                shell.settimeout(1)
                # Its banner and first prompt, then help.
                shell_command(shell, None, 10)
                shell_command(shell, 'help', 10)
                for name, command in commands:
                    answers[name] = shell_command(shell, command, 60)
        except OSError:
            pass
    finally:
        qemu.kill()
        qemu.wait()
        netlog.close()
    with open(log + '.shell', 'w') as written:
        for name, command in commands:
            written.write('>>> %s\n%s\n' % (command, answers.get(name, '(no answer)')))
    expectations = [
        ('the platform bus restarted', 'bus', ': done, 0 left'),
        ('AC\'97 restarted', 'ac97', ': done, 0 left'),
        ('AC\'97 cycled', 'ac97 cycle', ': done, 0 left'),
        ('the fixed clock refused for a consumer', 'clock', ': refused, '),
        ('the console refused', 'console', 'refused: /pl011@9000000 (uart-pl011): the console\'s UART'),
        ('the GIC refused as the kernel\'s', 'gic', '(gic): the kernel\'s own'),
        ('PSCI refused as the kernel\'s', 'psci', '(psci): the kernel\'s own'),
        ('the ECAM host refused', 'ecam', ': refused'),
    ]
    missing = [what for what, name, needle in expectations if needle not in answers.get(name, '')]
    if missing:
        print('ARM64 NATIVE (dt-stop): failed (%s.shell), missing:' % log)
        for what in missing:
            print('    ' + what)
        return False
    print('ARM64 NATIVE (dt-stop): passed (%d device actions through the TCP shell)' % len(commands))
    return True


def main():
    image, system_image = sys.argv[1], sys.argv[2]
    directory = os.path.dirname(os.path.dirname(os.path.abspath(image)))
    cases = os.environ.get('CASES', 'el1 el2 gic3 dt-drivers dt-stop network').split()
    passed = True
    network = ['-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0']
    if 'el1' in cases:
        log = os.path.join(directory, 'test-arm64-native-el1.log')
        status = run_to_exit(qemu_command(image, system_image, 'test-exit init=/bin/true', log, extra=network))
        passed &= check('EL1', log, boot_expectations('HVC') + unpacking_expectations(system_image), status)
    if 'el2' in cases:
        log = os.path.join(directory, 'test-arm64-native-el2.log')
        status = run_to_exit(qemu_command(image, system_image, 'test-exit init=/bin/true', log, el2=True,
                                          extra=network))
        passed &= check('EL2', log, boot_expectations('SMC') + unpacking_expectations(system_image), status)
    if 'gic3' in cases:
        log = os.path.join(directory, 'test-arm64-native-gic3.log')
        ac97 = ['-audiodev', 'none,id=native-sound', '-device', 'AC97,audiodev=native-sound']
        status = run_to_exit(qemu_command(image, system_image, 'test-exit init=/bin/true', log, el2=True,
                                          extra=network + ac97, gic=3))
        passed &= check('GICv3', log, boot_expectations('SMC') + [
            ('a GICv3 from the tree', '[hal] GICv3,'),
            ('message interrupts through the ITS', 'message interrupts as LPIs through the ITS'),
            ('the PL031 from the tree', 'AArch64 platform (GIC, ASIDs, PL031): passed'),
            ('the I/O window from the host\'s ranges', '[pci] I/O ports 0-0xFFFF through the window at'),
            ('AC\'97 on its line', 'AC\'97 8086:2415, interrupts by line'),
        ], status)
    if 'dt-drivers' in cases:
        log = os.path.join(directory, 'test-arm64-native-dt-drivers.log')
        status = run_to_exit(qemu_command(image, system_image, 'test-exit init=/bin/true driver.disable=rtc-pl031',
                                          log, el2=True, extra=network, gic=3))
        passed &= check('device tree drivers', log, [
            ('the GIC bound by compatible', '[devices] /intc@8000000 intc (arm,gic-v3): started, gic'),
            ('the console\'s PL011', '[devices] /pl011@9000000 pl011 (arm,pl011): started, uart-pl011'),
            ('the ECAM host', '[devices] /pcie@10000000 pcie (pci-host-ecam-generic): started, pci-host-generic'),
            ('the generic timer', '[devices] /timer timer (arm,armv8-timer): started, arch-timer'),
            ('PSCI', '[devices] /psci psci (arm,psci-1.0): started, psci'),
            ('the fixed clock', '[devices] /apb-pclk apb-pclk (fixed-clock): started, fixed-clock'),
            ('the PL031 disabled', '[devices] /pl031@9010000 pl031 (arm,pl031): disabled ('),
            ('saying by what', 'its driver is disabled (driver.disable=rtc-pl031)'),
            ('the virtio network card\'s function', '1AF4:1000 Ethernet controller: started, virtio-net'),
            ('a summary of the tree\'s nodes', ' nodes: '),
        ], status)
    if 'dt-stop' in cases:
        passed &= dt_stop_case(image, system_image, os.path.join(directory, 'test-arm64-native-dt-stop.log'))
    if 'network' in cases:
        passed &= network_case(image, system_image, os.path.join(directory, 'test-arm64-native-network.log'))
    sys.exit(0 if passed else 1)


if __name__ == '__main__':
    main()
