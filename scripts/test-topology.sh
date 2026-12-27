#!/usr/bin/env bash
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

#
# Boots the kernel (self tests only, test-exit) on a machine of two
# packages of four cores with two hardware threads each, split into two
# memory nodes 20 apart, and checks that the processor layout the
# kernel discovers (Kernel.ProcessorTopology, its "[topology]" lines in
# the boot log) matches the QEMU command line: 2 packages, 8 cores,
# 16 threads, 2 nodes; the SMT siblings of each core in one package and
# node; the nodes' processors where -numa put them.
#
#   test-topology.sh <esp-directory>
#
# ACCEL=kvm runs it on the real processor; QEMU_CPU picks another
# processor model (EPYC for AMD's Zen 1, say).

set -uo pipefail

esp_directory="$1"
build_directory=$(dirname "$esp_directory")
work="$build_directory/topology-test"
serial_log="$work/serial.log"
timeout_seconds=${TEST_TIMEOUT:-300}

rm -rf "$work"
mkdir -p "$work"
cp -r "$esp_directory" "$work/esp"
echo "test-exit" > "$work/esp/FreePascalOS/options.txt"

firmware_code=/usr/share/edk2/x64/OVMF_CODE.4m.fd
firmware_variables_template=/usr/share/edk2/x64/OVMF_VARS.4m.fd
for candidate in /usr/share/OVMF/x64/OVMF_CODE.4m.fd /usr/share/OVMF/OVMF_CODE.fd; do
    [[ -f "$firmware_code" ]] || firmware_code="$candidate"
done
for candidate in /usr/share/OVMF/x64/OVMF_VARS.4m.fd /usr/share/OVMF/OVMF_VARS.fd; do
    [[ -f "$firmware_variables_template" ]] || firmware_variables_template="$candidate"
done
cp -f "$firmware_variables_template" "$work/OVMF_VARS.fd"

if [[ "${ACCEL:-}" == kvm ]]; then
    cpu_arguments=(-accel kvm -cpu "${QEMU_CPU:-host}")
else
    cpu_arguments=(-cpu "${QEMU_CPU:-max}")
fi

timeout "$timeout_seconds" qemu-system-x86_64 \
    -machine q35 "${cpu_arguments[@]}" -m 1G \
    -smp 16,sockets=2,cores=4,threads=2 \
    -object memory-backend-ram,id=memory0,size=512M \
    -object memory-backend-ram,id=memory1,size=512M \
    -numa node,nodeid=0,cpus=0-7,memdev=memory0 \
    -numa node,nodeid=1,cpus=8-15,memdev=memory1 \
    -numa dist,src=0,dst=1,val=20 \
    -drive if=pflash,format=raw,readonly=on,file="$firmware_code" \
    -drive if=pflash,format=raw,file="$work/OVMF_VARS.fd" \
    -drive format=raw,file=fat:rw:"$work/esp" \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial file:"$serial_log" -display none -no-reboot \
    < /dev/null > /dev/null 2>&1
qemu_status=$?

log=$(sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' -e 's/\r//g' "$serial_log")
rm -rf "$work/esp"
failures=0
check() {
    if [[ "$2" == 0 ]]; then
        echo "pass: $1"
    else
        echo "FAIL: $1"
        failures=$((failures + 1))
    fi
}

echo "$log" | grep -A17 '\[topology\]'
echo "$log" | grep -q '\[topology\] 2 packages, 8 cores, 16 threads, 2 memory nodes'
check "2 packages, 8 cores, 16 threads, 2 memory nodes" $?

# Processor lines: "processor N: id X package P core C thread T node M ...".
lines=$(echo "$log" | grep -E '^ *processor [0-9]+: id ')
count=$(echo "$lines" | grep -c . || true)
[[ "$count" == 16 ]]
check "every processor described ($count)" $?

# Each core: two threads, numbered 0 and 1, in one package and node; the
# node of a package is the one -numa gave its processors (QEMU numbers
# processors package by package, so package 0 holds APIC ids 0-7).
python3 -I - "$lines" <<'PYTHON'
import re, sys
cores = {}
problems = []
for line in sys.argv[1].splitlines():
    m = re.search(r'id (\w+) package (\d+) core (\d+) thread (\d+) node (\d+)', line)
    if not m:
        problems.append("unreadable: " + line)
        continue
    apic = int(m.group(1), 16)
    package, core, thread, node = map(int, m.group(2, 3, 4, 5))
    cores.setdefault(core, []).append((package, thread, node))
    if node != apic // 8:
        problems.append(f"APIC id {apic:#x} in node {node}, -numa put it in {apic // 8}")
    if package != apic // 8:
        problems.append(f"APIC id {apic:#x} in package {package}")
for core, members in cores.items():
    if sorted(t for _, t, _ in members) != [0, 1]:
        problems.append(f"core {core} has threads {members}")
    if len({(p, n) for p, _, n in members}) != 1:
        problems.append(f"core {core} spans packages or nodes: {members}")
if len(cores) != 8:
    problems.append(f"{len(cores)} cores")
for problem in problems:
    print("  " + problem)
sys.exit(1 if problems else 0)
PYTHON
check "SMT siblings share a core, package and node; nodes as -numa set them" $?

[[ $qemu_status == 1 ]]
check "the kernel self tests passed on this machine (QEMU exit $qemu_status)" $?

if [[ $failures -gt 0 ]]; then
    echo "TOPOLOGY TEST FAILED: $failures checks"
    exit 1
fi
echo "TOPOLOGY TEST PASSED"
