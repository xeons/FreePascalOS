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
Makes ath11k's hardware tables from Linux's source: core.c's
ath11k_hw_params[] (the scalar fields the driver uses, the register
table named by .regs) and hw.c's struct ath11k_hw_regs tables, with every
value as gcc evaluates it, into
kernel/drivers/network/wireless/QualcommWireless.HardwareTables.pas.

    make-qualcomm-hardware.py [LINUX_DIRECTORY]
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-ath11k/linux-7.3.7')

# The scalar fields taken from each ath11k_hw_params entry: C path,
# Pascal field, Pascal type.
FIELDS = [
    ('hw_rev', 'HardwareRevision', 'LongWord'),
    ('fw.board_size', 'BoardSize', 'LongWord'),
    ('fw.cal_offset', 'CalibrationOffset', 'LongWord'),
    ('max_radios', 'MaximumRadios', 'LongWord'),
    ('bdf_addr', 'BoardDataAddress', 'LongWord'),
    ('internal_sleep_clock', 'InternalSleepClock', 'Boolean'),
    ('qmi_service_ins_id', 'QmiServiceInstance', 'LongWord'),
    ('ce_count', 'CopyEngineCount', 'LongWord'),
    ('target_ce_count', 'TargetCopyEngineCount', 'LongWord'),
    ('svc_to_ce_map_len', 'ServiceMapLength', 'LongWord'),
    ('single_pdev_only', 'SinglePdevOnly', 'Boolean'),
    ('rxdma1_enable', 'Rxdma1Enable', 'Boolean'),
    ('num_rxdma_per_pdev', 'RxdmaPerPdev', 'LongWord'),
    ('rx_mac_buf_ring', 'RxMacBufferRing', 'Boolean'),
    ('vdev_start_delay', 'VdevStartDelay', 'Boolean'),
    ('htt_peer_map_v2', 'HttPeerMapV2', 'Boolean'),
    ('supports_monitor', 'SupportsMonitor', 'Boolean'),
    ('supports_shadow_regs', 'SupportsShadowRegisters', 'Boolean'),
    ('idle_ps', 'IdlePowerSave', 'Boolean'),
    ('supports_sta_ps', 'SupportsStationPowerSave', 'Boolean'),
    ('coldboot_cal_mm', 'ColdBootCalibrationMissionMode', 'Boolean'),
    ('coldboot_cal_ftm', 'ColdBootCalibrationFactoryMode', 'Boolean'),
    ('cbcal_restart_fw', 'ColdBootCalibrationRestart', 'Boolean'),
    ('fw_mem_mode', 'FirmwareMemoryMode', 'LongWord'),
    ('num_vdevs', 'VdevCount', 'LongWord'),
    ('num_peers', 'PeerCount', 'LongWord'),
    ('supports_suspend', 'SupportsSuspend', 'Boolean'),
    ('supports_regdb', 'SupportsRegulatoryDatabase', 'Boolean'),
    ('fix_l1ss', 'FixL1ss', 'Boolean'),
    ('credit_flow', 'CreditFlow', 'Boolean'),
    ('supports_dynamic_smps_6ghz', 'SupportsDynamicSmps6Ghz', 'Boolean'),
    ('alloc_cacheable_memory', 'AllocateCacheableMemory', 'Boolean'),
    ('supports_rssi_stats', 'SupportsRssiStats', 'Boolean'),
    ('fw_wmi_diag_event', 'FirmwareWmiDiagnosticEvent', 'Boolean'),
    ('current_cc_support', 'CurrentCountryCodeSupport', 'Boolean'),
    ('global_reset', 'GlobalReset', 'Boolean'),
    ('m3_fw_support', 'M3FirmwareSupport', 'Boolean'),
    ('fixed_bdf_addr', 'FixedBoardDataAddress', 'Boolean'),
    ('fixed_mem_region', 'FixedMemoryRegion', 'Boolean'),
    ('static_window_map', 'StaticWindowMap', 'Boolean'),
    ('hybrid_bus_type', 'HybridBusType', 'Boolean'),
    ('fixed_fw_mem', 'FixedFirmwareMemory', 'Boolean'),
    ('support_off_channel_tx', 'SupportsOffChannelTransmit', 'Boolean'),
    ('supports_multi_bssid', 'SupportsMultipleBssid', 'Boolean'),
    ('sram_dump.start', 'SramDumpStart', 'LongWord'),
    ('sram_dump.end', 'SramDumpEnd', 'LongWord'),
    ('tcl_ring_retry', 'TclRingRetry', 'Boolean'),
    ('smp2p_wow_exit', 'Smp2pWowExit', 'Boolean'),
    ('support_fw_mac_sequence', 'SupportsFirmwareMacSequence', 'Boolean'),
    ('support_dual_stations', 'SupportsDualStations', 'Boolean'),
    ('pdev_suspend', 'PdevSuspend', 'Boolean'),
    ('hal_desc_sz', 'HalDescriptorSize', 'LongWord'),
]

HEADER = '''{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/core.c and
  hw.c, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2020 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}
{
  ath11k's hardware tables, made by tools/WirelessTest/make-qualcomm-hardware.py
  from Linux's source with the values gcc has: core.c's ath11k_hw_params
  (the fields the driver uses) and hw.c's register tables. Do not edit;
  run the script again.
}
'''


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def block(text, start):
    """The text from the brace at or after start to its match."""
    open_at = text.index('{', start)
    depth = 0
    for index in range(open_at, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return text[open_at + 1:index], index + 1
    raise ValueError('unbalanced braces')


def split_top(text):
    parts, depth, current = [], 0, ''
    for char in text:
        if char in '{(':
            depth += 1
        elif char in '})':
            depth -= 1
        if char == ',' and depth == 0:
            parts.append(current)
            current = ''
        else:
            current += char
    if current.strip():
        parts.append(current)
    return [part.strip() for part in parts if part.strip()]


def designated(text, prefix=''):
    fields = {}
    for part in split_top(text):
        match = re.match(r'\.(\w+)\s*=\s*(.*)$', part, re.S)
        if not match:
            continue
        name, value = prefix + match.group(1), match.group(2).strip()
        if value.startswith('{'):
            fields.update(designated(value[1:-1], name + '.'))
        else:
            fields[name] = ' '.join(value.split())
    return fields


def camel(text):
    return ''.join(part[:1].upper() + part[1:] for part in re.split(r'_+', text) if part)


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    base = os.path.join(linux, 'drivers/net/wireless/ath/ath11k')
    core_c = strip_comments(open(os.path.join(base, 'core.c')).read())
    core_h = strip_comments(open(os.path.join(base, 'core.h')).read())
    hw_h = strip_comments(open(os.path.join(base, 'hw.h')).read())
    hw_c = strip_comments(open(os.path.join(base, 'hw.c')).read())
    qmi_h = strip_comments(open(os.path.join(base, 'qmi.h')).read())

    body, _ = block(core_c, core_c.index('ath11k_hw_params[] ='))
    entries = []
    for part in split_top(body):
        entries.append(designated(part[1:-1]))

    regs_struct = re.search(r'^struct ath11k_hw_regs \{(.*?)^\};', hw_h, re.M | re.S).group(1)
    regs_fields = re.findall(r'u32 (\w+);', regs_struct)
    regs_tables = re.findall(r'^const struct ath11k_hw_regs (\w+) = ', hw_c, re.M)

    program = ['#include <stdio.h>', '#include <stdint.h>', '#include <stdbool.h>',
               'typedef uint32_t u32;']
    program.append(re.search(r'^enum ath11k_hw_rev \{.*?^\};', core_h, re.M | re.S).group(0))
    program += ['#define %s %s' % m for m in re.findall(r'^#define\s+(ATH11K_QMI_WLFW_SERVICE_INS_ID\w*)\s+(.+)$',
                                                         qmi_h, re.M)]
    for header in ('hal.h', 'hw.h', 'core.h', 'ce.h', 'dp.h'):
        text = strip_comments(open(os.path.join(base, header)).read()).replace('\\\n', ' ')
        for match in re.finditer(r'^#define\s+(\w+)\b(.*)$', text, re.M):
            if match.group(1).startswith('_'):
                continue
            program.append(match.group(0))
    # rx_desc.h's structures, for hal_desc_sz (sizeof(struct hal_rx_desc_*)).
    program += ['typedef uint8_t u8;', 'typedef uint16_t u16;', 'typedef uint64_t u64;', 'typedef uint16_t __le16;',
                'typedef uint32_t __le32;', 'typedef uint64_t __le64;', '#define __packed __attribute__((packed))',
                '#define ETH_ALEN 6']
    rx_desc_h = strip_comments(open(os.path.join(base, 'rx_desc.h')).read())
    program.append('\n'.join(line for line in rx_desc_h.split('\n') if not line.startswith('#include')))
    program.append('struct ath11k_hw_regs {%s};' % regs_struct)
    for name in regs_tables:
        text, _ = block(hw_c, hw_c.index('const struct ath11k_hw_regs %s = ' % name))
        program.append('const struct ath11k_hw_regs %s = {%s};' % (name, text))
    program.append('int main(void) {')
    for index, entry in enumerate(entries):
        program.append('printf("ENTRY %d\\n");' % index)
        program.append('printf("NAME %%s\\n", %s);' % entry['name'])
        program.append('printf("DIR %%s\\n", %s);' % entry['fw.dir'])
        program.append('printf("REGS %s\\n");' % entry['regs'].lstrip('&'))
        for path, _, _ in FIELDS:
            value = entry.get(path, '0')
            program.append('printf("FIELD %s %%lld\\n", (long long)(%s));' % (path, value))
    for name in regs_tables:
        program.append('printf("REGISTERS %s\\n");' % name)
        for field in regs_fields:
            program.append('printf("REGISTER %s %%u\\n", %s.%s);' % (field, name, field))
    program.append('return 0; }')
    with tempfile.TemporaryDirectory() as scratch:
        source = os.path.join(scratch, 'hw.c')
        binary = os.path.join(scratch, 'hw')
        open(source, 'w').write('\n'.join(program) + '\n')
        if subprocess.run(['gcc', '-w', '-o', binary, source]).returncode:
            keep = os.path.join(ROOT, 'build', 'qualcomm-hardware.c')
            os.makedirs(os.path.dirname(keep), exist_ok=True)
            open(keep, 'w').write(open(source).read())
            sys.exit('the extracted tables did not compile (kept as %s)' % keep)
        lines = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()

    parsed, registers, current = [], {}, None
    for line in lines:
        kind, _, rest = line.partition(' ')
        if kind == 'ENTRY':
            current = {'fields': {}}
            parsed.append(current)
        elif kind in ('NAME', 'DIR', 'REGS'):
            current[kind] = rest
        elif kind == 'FIELD':
            path, value = rest.split(' ')
            current['fields'][path] = int(value)
        elif kind == 'REGISTERS':
            current = registers.setdefault(rest, [])
        elif kind == 'REGISTER':
            field, value = rest.split(' ')
            current.append((field, int(value)))

    out = [HEADER, 'unit QualcommWireless.HardwareTables;\n\n{$mode objfpc}\n\ninterface\n']
    out.append('const')
    revisions = re.search(r'^enum ath11k_hw_rev \{(.*?)^\};', core_h, re.M | re.S).group(1)
    for index, name in enumerate(n.strip() for n in revisions.split(',') if n.strip()):
        out.append('  %s = %d;' % (camel(name.lower()).replace('Ath11kHw', 'Ath11kHardware'), index))
    out.append('  Ath11kHardwareParameterCount = %d;' % len(parsed))
    out.append('  Ath11kRegisterTableCount = %d;' % len(regs_tables))
    out.append('\ntype')
    out.append('  { struct ath11k_hw_regs. }')
    out.append('  TAth11kHardwareRegisters = record')
    for field in regs_fields:
        out.append('    %s: LongWord;' % camel(field))
    out.append('  end;')
    out.append('  PAth11kHardwareRegisters = ^TAth11kHardwareRegisters;\n')
    out.append('  { struct ath11k_hw_params, the fields the driver uses. }')
    out.append('  TAth11kHardwareParameters = record')
    out.append('    Name: PChar;')
    out.append('    FirmwareDirectory: PChar;')
    out.append('    RegisterTable: LongWord;')
    for _, field, kind in FIELDS:
        out.append('    %s: %s;' % (field, kind))
    out.append('  end;')
    out.append('  PAth11kHardwareParameters = ^TAth11kHardwareParameters;\n')
    out.append('const')
    out.append('  Ath11kRegisterTableNames: array[0..%d] of PChar = (%s);' % (
        len(regs_tables) - 1, ', '.join("'%s'" % name for name in regs_tables)))
    out.append('  Ath11kRegisterTables: array[0..%d] of TAth11kHardwareRegisters = (' % (len(regs_tables) - 1))
    rows = []
    for name in regs_tables:
        values = ['%s: $%08X' % (camel(field), value) for field, value in registers[name]]
        lines_out, line = [], '    ('
        for value in values:
            if len(line) + len(value) > 110:
                lines_out.append(line.rstrip())
                line = '     '
            line += value + '; '
        rows.append('\n'.join(lines_out + [line.rstrip('; ') + ')']))
    out.append(',\n'.join(rows) + ');')
    out.append('  Ath11kHardwareParameterTable: array[0..%d] of TAth11kHardwareParameters = (' % (len(parsed) - 1))
    rows = []
    for entry in parsed:
        values = ["Name: '%s'" % entry['NAME'], "FirmwareDirectory: '%s'" % entry['DIR'],
                  'RegisterTable: %d' % regs_tables.index(entry['REGS'])]
        for path, field, kind in FIELDS:
            value = entry['fields'][path]
            if kind == 'Boolean':
                values.append('%s: %s' % (field, 'True' if value else 'False'))
            else:
                values.append('%s: $%X' % (field, value))
        lines_out, line = [], '    ('
        for value in values:
            if len(line) + len(value) > 110:
                lines_out.append(line.rstrip())
                line = '     '
            line += value + '; '
        rows.append('\n'.join(lines_out + [line.rstrip('; ') + ')']))
    out.append(',\n'.join(rows) + ');')
    out.append('\nimplementation\n\nend.')
    target = os.path.join(ROOT, 'kernel/drivers/network/wireless/QualcommWireless.HardwareTables.pas')
    open(target, 'w').write('\n'.join(out) + '\n')
    print('wrote', target)


if __name__ == '__main__':
    main()
