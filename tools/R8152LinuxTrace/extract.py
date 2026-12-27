#!/usr/bin/env python3
"""Extracts from Linux's drivers/net/usb/r8152.c what the trace harness
compiles: its definitions, types and the functions reachable from the
roots below, without the kernel's headers (fake_kernel.h stands in).

  extract.py LINUX/drivers/net/usb/r8152.c OUTPUT.c

Only used to make the test vectors (make-traces.sh; the design is in
docs/architecture/driver-framework-usb-class-drivers.md)."""
import re
import sys

ROOTS = ['rtl_ops_init', 'rtl_fw_init', 'rtl8152_set_speed', 'set_carrier', 'rtl8152_get_speed',
         'rtl_reset_ocp_base', 'set_ethernet_addr', '_rtl8152_set_rx_mode', '__rtl_get_hw_ver',
         'rtl8152_system_suspend_chip', 'rtl_hw_phy_work_chip', 'rtl8152_supports_lenovo_macpassthru']
# Linux's own routines the harness gives instead (they reach URBs, the
# network stack or ACPI).
STUBBED = {'rtl_start_rx', 'rtl_stop_rx', 'rtl_drop_queued_tx',
           'rtl8152_request_firmware', 'rtl8152_release_firmware', 'r8152_submit_rx', 'r8152_get_eee',
           'r8152_set_eee', 'r8153_get_eee'}
DROPPED_WORDS = ('ETH_GSTRING_LEN',)
DROPPED_TYPES = ('net_device_ops', 'ethtool_ops', 'usb_device_id', 'usb_driver', 'usb_device_driver')


def items(text):
    """Top-level items: (kind, name, text)."""
    lines = text.split('\n')
    position = 0
    while position < len(lines):
        line = lines[position]
        if line.startswith('#'):
            block = [line]
            while block[-1].endswith('\\'):
                position += 1
                block.append(lines[position])
            position += 1
            if line.startswith('#include'):
                continue
            yield 'pre', None, '\n'.join(block)
            continue
        if not line.strip() or line.startswith('//'):
            position += 1
            continue
        if line.startswith('/*'):
            while '*/' not in lines[position]:
                position += 1
            position += 1
            continue
        # A declaration running until a ';' at depth 0 or a body's '}'.
        start = position
        depth = 0
        seen_brace = False
        while True:
            current = lines[position]
            depth += current.count('{') - current.count('}')
            if '{' in current:
                seen_brace = True
            if depth == 0 and (current.rstrip().endswith(';') or (seen_brace and current.startswith('}'))):
                break
            position += 1
        position += 1
        chunk = '\n'.join(lines[start:position])
        head = chunk.split('{', 1)[0]
        match = re.search(r'(\w+)\s*\([^;]*\)\s*$', head.strip(), re.S)
        if seen_brace and match and '=' not in head:
            yield 'function', match.group(1), chunk
        elif not seen_brace and re.search(r'\w+\s*\(', head) and head.strip().endswith(');') and '=' not in head:
            name = re.search(r'(\w+)\s*\(', head.split('(')[0] + '(')
            yield 'prototype', re.findall(r'(\w+)\s*\(', head)[0] if False else re.findall(r'\**(\w+)\s*\(', head)[-1], chunk
        else:
            yield 'other', None, chunk


def main():
    source = open(sys.argv[1]).read()
    parsed = list(items(source))
    functions = {name: chunk for kind, name, chunk in parsed if kind == 'function'}
    wanted = set()
    pending = [root for root in ROOTS if root in functions]
    while pending:
        name = pending.pop()
        if name in wanted or name in STUBBED:
            continue
        wanted.add(name)
        for word in set(re.findall(r'\b\w+\b', functions[name])):
            if word in functions and word not in wanted:
                pending.append(word)
    output = ['/* Extracted from r8152.c by tools/R8152LinuxTrace/extract.py. */', '#include "fake_kernel.h"',
              '#include "linux/usb/r8152.h"']
    for kind, name, chunk in parsed:
        if kind == 'pre':
            if chunk.startswith(('#if', '#endif', '#else', '#elif')):
                continue
            output.append(chunk)
        elif kind == 'function':
            if name in wanted:
                output.append(chunk)
            elif name in STUBBED:
                # harness.c gives the body.
                output.append(chunk.split('{', 1)[0].rstrip() + ';')
        elif kind == 'prototype':
            if name in wanted:
                output.append(chunk)
        else:
            first = chunk.split('\n', 1)[0]
            if any(dropped in first for dropped in DROPPED_TYPES + DROPPED_WORDS) or \
                    first.startswith(('MODULE_', 'module_')):
                continue
            output.append(chunk)
    open(sys.argv[2], 'w').write('\n'.join(output) + '\n')
    print(f'extract: {len(wanted)} functions of {len(functions)}')


main()
