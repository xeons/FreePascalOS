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
Makes ath11k's WLAN definitions from Linux's source, every number as gcc
has it:

- kernel/drivers/network/wireless/QualcommWireless.HalDefinitions.pas:
  every device structure of hal.h, hal_desc.h, hal_rx.h, hal_tx.h,
  rx_desc.h, ce.h, htc.h, dp.h and hw.h as a packed Pascal record whose
  fields sit at the offsets gcc gives (gaps filled), every numeric
  #define and enum member of those headers (and core.h's enums), and
  the tables: hw.c's target copy engine configurations, service maps,
  ring masks and HAL parameters, ce.c's host copy engine attributes,
  the SRNG configuration hal.c's ath11k_hal_srng_create_config makes
  for every register table of hw.c (the function itself compiled), and
  which of them every core.c ath11k_hw_params entry names;
- kernel/drivers/network/wireless/QualcommWireless.WmiDefinitions.pas:
  the same for wmi.h, and wmi.c's TLV policy table (min_len per tag);
- tools/WirelessTest/WirelessTest.QualcommWlanLayouts.inc: for the host
  test, every record's size and every field's offset as gcc has them;
- tools/WirelessTest/WirelessTest.QualcommHalTrace.inc: hal.c itself run
  on the host (qualcomm_hal_trace.py), its register writes traced;
- tools/WirelessTest/WirelessTest.QualcommDpTrace.inc: the data path's
  set-up functions of dp.c, dp_rx.c, dp_tx.c, hal_tx.c, hal_rx.c and
  hw.c run on the host over hal.c (qualcomm_dp_trace.py).

    make-qualcomm-wlan.py [LINUX_DIRECTORY]

The headers need the whole kernel to include; their top-level
definitions are copied into one C file with a prelude of the kernel's
types, compiled, and whatever does not compile on its own (host
structures with locks and pointers, macros of the driver's state) is
left out, one gcc error at a time.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-ath11k/linux-7.3.7')
BASE = 'drivers/net/wireless/ath/ath11k'

PRELUDE = r'''
#include <stddef.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64;
typedef u16 __le16; typedef u32 __le32; typedef u64 __le64; typedef u16 __be16; typedef u32 __be32;
typedef u64 dma_addr_t;
struct ath11k_base; struct sk_buff; struct ath11k; struct ath11k_ce_pipe;
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define __counted_by(x)
#define __counted_by_le(x)
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define GENMASK_ULL(h, l) GENMASK(h, l)
#define __bf_shf(x) (__builtin_ffsll(x) - 1)
#define FIELD_PREP(m, v) (((u64)(v) << __bf_shf(m)) & (m))
#define FIELD_GET(m, v) (((v) & (m)) >> __bf_shf(m))
#define u32_encode_bits(v, m) FIELD_PREP(m, v)
#define le32_encode_bits(v, m) FIELD_PREP(m, v)
#define cpu_to_le32(x) (x)
#define cpu_to_le16(x) (x)
#define cpu_to_le64(x) (x)
#define __cpu_to_le32(x) (x)
#define __cpu_to_le16(x) (x)
#define le32_to_cpu(x) (x)
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define sizeof_field(t, f) (sizeof(((t *)0)->f))
#define SZ_1K 0x400
#define SZ_2K 0x800
#define SZ_4K 0x1000
#define SZ_8K 0x2000
#define SZ_64K 0x10000
#define SZ_512K 0x80000
#define SZ_1M 0x100000
#define SZ_2M 0x200000
#define ETH_ALEN 6
#define IEEE80211_MAX_SSID_LEN 32
#define WLAN_MAX_KEY_LEN 32
#define IEEE80211_HT_MCS_MASK_LEN 10
#define DECLARE_FLEX_ARRAY(t, n) t n[0]
#define DECLARE_BITMAP(n, bits) unsigned long n[((bits) + 63) / 64]
#define GFP_KERNEL 0
#define HZ 1000
#define GFP_ATOMIC 0
#define ENOMEM 12
#define kmemdup(s, n, f) memcpy(malloc(n), s, n)
struct dmi_header { u8 type; u8 length; u16 handle; } __attribute__((packed));
#define __struct_group(TAG, NAME, ATTRS, MEMBERS...) union { struct { MEMBERS } ATTRS; struct TAG { MEMBERS } ATTRS NAME; } ATTRS
'''

# Headers whose definitions go into HalDefinitions (records, numbers).
HAL_HEADERS = ['hal_desc.h', 'hal.h', 'hal_rx.h', 'hal_tx.h', 'rx_desc.h', 'ce.h', 'htc.h', 'dp.h',
               'dp_tx.h', 'dp_rx.h', 'hw.h']
WMI_HEADERS = ['wmi.h']
# Headers only for numbers (enums and #defines; their structures are the host's).
NUMBER_HEADERS = ['core.h', 'reg.h', 'mac.h', 'peer.h', 'debug.h']
NUMBER_HEADER_STRUCTS = [('core.h', ['ath11k_smbios_bdf'])]

KEYWORDS = {'type': 'Kind', 'end': 'Final', 'file': 'FileValue', 'string': 'Text', 'set': 'SetValue',
            'label': 'LabelValue', 'object': 'ObjectValue', 'array': 'ArrayValue', 'in': 'InValue',
            'record': 'RecordValue', 'case': 'CaseValue', 'of': 'OfValue', 'mod': 'ModValue', 'div': 'DivValue',
            'and': 'AndValue', 'or': 'OrValue', 'not': 'NotValue', 'xor': 'XorValue', 'shl': 'ShlValue',
            'shr': 'ShrValue', 'to': 'ToValue', 'do': 'DoValue', 'begin': 'BeginValue', 'then': 'ThenValue',
            'with': 'WithValue', 'packed': 'PackedValue', 'program': 'ProgramValue', 'unit': 'UnitValue',
            'var': 'VarValue', 'const': 'ConstValue', 'function': 'FunctionValue', 'repeat': 'RepeatValue',
            'until': 'UntilValue', 'while': 'WhileValue', 'for': 'ForValue', 'if': 'IfValue', 'else': 'ElseValue',
            'goto': 'GotoValue', 'nil': 'NilValue', 'downto': 'DowntoValue', 'is': 'IsValue', 'as': 'AsValue',
            'result': 'ResultValue', 'self': 'SelfValue', 'interface': 'InterfaceValue', 'on': 'OnValue',
            'out': 'OutValue', 'class': 'ClassValue', 'property': 'PropertyValue', 'index': 'IndexValue'}

BASIC = {'u8': ('Byte', 1), 'u16': ('Word', 2), 'u32': ('LongWord', 4), 'u64': ('QWord', 8),
         's8': ('ShortInt', 1), 's16': ('SmallInt', 2), 's32': ('LongInt', 4), 's64': ('Int64', 8),
         '__le16': ('Word', 2), '__le32': ('LongWord', 4), '__le64': ('QWord', 8), '__be16': ('Word', 2),
         '__be32': ('LongWord', 4), 'char': ('Char', 1), 'int': ('LongInt', 4), 'bool': ('Boolean', 1),
         'unsigned int': ('LongWord', 4), 'unsigned char': ('Byte', 1), 'unsigned short': ('Word', 2),
         'short': ('SmallInt', 2), 'dma_addr_t': ('QWord', 8), 'uint8_t': ('Byte', 1), 'uint32_t': ('LongWord', 4)}

LICENCE = '''{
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

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k (%s),
  licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2020 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}
'''


def camel(text):
    return ''.join(part[:1].upper() + part[1:].lower() if part.isupper() or part.islower() else part[:1].upper() +
                   part[1:] for part in re.split(r'_+', text) if part)


def field_name(text):
    name = camel(text)
    return KEYWORDS.get(name.lower(), name)


def record_name(struct):
    return 'T' + camel(re.sub(r'^ath11k_', 'ath11k_', struct))


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', lambda m: '\n' * m.group(0).count('\n'), text, flags=re.S)
    text = re.sub(r'//[^\n]*', '', text)
    return text.replace('\\\n', ' ')


class Item:
    def __init__(self, kind, name, text, origin, members=None, required=False):
        self.kind, self.name, self.text, self.origin = kind, name, text, origin
        self.members = members or []
        self.required = required
        self.dropped = False


def statements(text):
    """Top-level statements of a C file without its preprocessor lines."""
    result, i, n = [], 0, len(text)
    while i < n:
        if text[i].isspace() or text[i] == ';':
            i += 1
            continue
        depth, j, signature = 0, i, None
        while j < n:
            c = text[j]
            if c in '{(':
                if c == '{' and depth == 0:
                    signature = text[i:j]
                depth += 1
            elif c in '})':
                depth -= 1
                if c == '}' and depth == 0 and signature is not None and '(' in signature and \
                        '=' not in signature:
                    j += 1
                    break
            elif c == ';' and depth == 0:
                j += 1
                break
            j += 1
        result.append(text[i:j].strip())
        i = j
    return result


def parse_file(path, origin, numbers_only=False):
    text = strip_comments(open(path).read())
    defines, rest = [], []
    for line in text.split('\n'):
        stripped = line.strip()
        if stripped.startswith('#'):
            match = re.match(r'#\s*define\s+(\w+)(\()?\s*(.*)$', stripped)
            if match and not match.group(1).startswith('_') and not match.group(1).endswith('_H'):
                defines.append(Item('define', match.group(1), '#define ' + stripped.split('define', 1)[1].strip(),
                                    origin, members=[bool(match.group(2)), match.group(3).strip()]))
            rest.append('')
        else:
            rest.append(line)
    items = list(defines)
    for statement in statements('\n'.join(rest)):
        flat = ' '.join(statement.split())
        match = re.match(r'(struct|union|enum) (\w+) \{', flat)
        anonymous = re.match(r'enum \{', flat)
        if match and flat.endswith(';'):
            kind, name = match.group(1), match.group(2)
            if numbers_only and kind != 'enum':
                continue
            members = enum_members(flat) if kind == 'enum' else struct_members(flat)
            items.append(Item(kind, name, statement, origin, members=members))
        elif anonymous and flat.endswith(';'):
            items.append(Item('enum', '', statement, origin, members=enum_members(flat)))
        elif re.match(r'struct \w+;$', flat):
            items.append(Item('forward', flat, statement, origin))
        elif flat.startswith('typedef') and not numbers_only:
            items.append(Item('typedef', flat, statement, origin))
    return items


def enum_members(flat):
    body = flat[flat.index('{') + 1:flat.rindex('}')]
    names = []
    for part in split_top(body):
        name = part.split('=')[0].strip()
        if re.match(r'^\w+$', name):
            names.append(name)
    return names


def split_top(text, separator=','):
    parts, depth, current = [], 0, ''
    for char in text:
        if char in '{([':
            depth += 1
        elif char in '})]':
            depth -= 1
        if char == separator and depth == 0:
            parts.append(current)
            current = ''
        else:
            current += char
    if current.strip():
        parts.append(current)
    return [part.strip() for part in parts if part.strip()]


MEMBER = re.compile(r'^(?:const\s+)?(struct \w+|enum \w+|union \w+|unsigned \w+|\w+)\s+(\w+)\s*((?:\[[^\]]*\])*)'
                    r'\s*(:\s*\w+)?$')


def struct_members(flat):
    """(ctype, name, dims, bitfield) of a structure's members, anonymous
    unions and structures flattened; a named inner block is a blob."""
    body = flat[flat.index('{') + 1:flat.rindex('}')]
    members = []
    for part in split_top(body, ';'):
        part = re.sub(r'__attribute__\s*\(\(.*?\)\)|\b__packed\b|\b__aligned\(\w+\)|__counted_by(?:_le)?\(\w+\)',
                      '', part).strip()
        if not part:
            continue
        if '{' in part:
            inner = re.match(r'(struct|union)\s*(\w+)?\s*\{(.*)\}\s*(\w*)\s*((?:\[[^\]]*\])*)$', part, re.S)
            if not inner:
                members.append(('?', '', '', ''))
                continue
            if inner.group(4):
                members.append(('blob', inner.group(4), inner.group(5), ''))
            else:
                members += struct_members('{' + inner.group(3) + '}')
            continue
        if '(' in part or '*' in part:
            members.append(('pointer', '', '', ''))
            continue
        flex = re.match(r'DECLARE_FLEX_ARRAY\(([^,]+),\s*(\w+)\)', part)
        if flex:
            members.append((flex.group(1).strip(), flex.group(2), '[0]', ''))
            continue
        declarators = split_top(part)
        found = MEMBER.match(declarators[0])
        if not found:
            members.append(('?', part, '', ''))
            continue
        members.append((found.group(1), found.group(2), found.group(3), found.group(4) or ''))
        for more in declarators[1:]:
            extra = re.match(r'^(\w+)\s*((?:\[[^\]]*\])*)\s*(:\s*\w+)?$', more)
            if extra:
                members.append((found.group(1), extra.group(1), extra.group(2), extra.group(3) or ''))
    return members


def block_after(text, start):
    open_at = text.index('{', start)
    depth = 0
    for index in range(open_at, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                end = text.index(';', index)
                return text[start:end + 1]
    raise ValueError('unbalanced')


def c_tables(linux):
    """The tables of hw.c, ce.c, hal.c and wmi.c, and core.c's references."""
    items, handlers = [], []
    hw_c = strip_comments(open(os.path.join(linux, BASE, 'hw.c')).read())
    ce_c = strip_comments(open(os.path.join(linux, BASE, 'ce.c')).read())
    hal_c = strip_comments(open(os.path.join(linux, BASE, 'hal.c')).read())
    wmi_c = strip_comments(open(os.path.join(linux, BASE, 'wmi.c')).read())
    tables = {}
    for match in re.finditer(r'^#define\s+(ATH11K_\w+_RING_MASK_\d+)\s+(.*)$', hw_c, re.M):
        items.append(Item('define', match.group(1), match.group(0), 'hw.c', members=[False, match.group(2)]))
    for kind in ['ce_pipe_config', 'service_to_pipe', 'ath11k_hw_ring_mask', 'ath11k_hw_tcl2wbm_rbm_map',
                 'ath11k_hw_hal_params', 'ce_ie_addr', 'ce_remap']:
        for match in re.finditer(r'^(?:static )?const struct %s (\w+)(\[\])? = ' % kind, hw_c, re.M):
            text = block_after(hw_c, match.start()).replace('static const', 'const')
            items.append(Item('table', match.group(1), text, 'hw.c', required=True))
            tables.setdefault(kind, []).append(match.group(1))
    for match in re.finditer(r'^const struct ce_attr (\w+)\[\] = ', ce_c, re.M):
        text = block_after(ce_c, match.start())
        for handler in re.findall(r'\.(?:recv_cb|send_cb)\s*=\s*(\w+)', text):
            if handler not in handlers:
                handlers.append(handler)
        items.append(Item('table', match.group(1), text, 'ce.c', required=True))
        tables.setdefault('ce_attr', []).append(match.group(1))
    stubs = '\n'.join('void %s(struct ath11k_base *ab, struct sk_buff *skb) { }' % name for name in handlers)
    items.insert(0, Item('stub', 'handlers', stubs, 'ce.c', required=True))
    template = block_after(hal_c, hal_c.index('static const struct hal_srng_config hw_srng_config_template'))
    items.append(Item('table', 'hw_srng_config_template', template, 'hal.c', required=True))
    start = hal_c.index('static int ath11k_hal_srng_create_config')
    end = hal_c.index('\n}\n', start) + 3
    function = hal_c[start:end].replace('struct ath11k_hal *hal = &ab->hal;', 'typeof(ab->hal) *hal = &ab->hal;')
    base = ('struct ath11k_base { struct { struct hal_srng_config *srng_config; } hal; '
            'struct { const struct ath11k_hw_regs *regs; u32 hw_rev; } hw_params; char *mem, *mem_ce; };')
    items.append(Item('stub', 'ath11k_base', base, 'hal.c', required=True))
    items.append(Item('function', 'ath11k_hal_srng_create_config', function, 'hal.c', required=True))
    regs = re.findall(r'^const struct ath11k_hw_regs (\w+) = ', hw_c, re.M)
    for name in regs:
        items.append(Item('table', name, block_after(hw_c, hw_c.index('const struct ath11k_hw_regs %s = ' % name)),
                          'hw.c', required=True))
    tables['regs'] = regs
    policy = re.search(r'^struct wmi_tlv_policy \{.*?^\};', wmi_c, re.M | re.S).group(0)
    items.append(Item('stub', 'wmi_tlv_policy', policy, 'wmi.c', required=True))
    items.append(Item('table', 'wmi_tlv_policies',
                      block_after(wmi_c, wmi_c.index('static const struct wmi_tlv_policy wmi_tlv_policies')),
                      'wmi.c', required=True))
    return items, tables, handlers


def hw_params_references(linux):
    core_c = strip_comments(open(os.path.join(linux, BASE, 'core.c')).read())
    start = core_c.index('ath11k_hw_params[] =')
    body = block_after(core_c, start)
    body = body[body.index('{') + 1:body.rindex('}')]
    entries = []
    for part in split_top(body):
        fields = {}
        for field in split_top(part.strip()[1:-1]):
            match = re.match(r'\.(\w+)\s*=\s*(.*)$', field, re.S)
            if match:
                fields[match.group(1)] = ' '.join(match.group(2).split())
        entries.append(fields)
    return entries


# Fields of ath11k_hw_params beyond the hardware generator's, with the
# tables they name: C field, Pascal field, kind ('table:<kind>', or a type).
PARAMETER_FIELDS = [
    ('host_ce_config', 'HostCopyEngineTable', 'table:ce_attr'),
    ('target_ce_config', 'TargetCopyEngineTable', 'table:ce_pipe_config'),
    ('svc_to_ce_map', 'ServiceMapTable', 'table:service_to_pipe'),
    ('ring_mask', 'RingMaskTable', 'table:ath11k_hw_ring_mask'),
    ('hal_params', 'HalParametersTable', 'table:ath11k_hw_hal_params'),
    ('hw_ops', 'Operations', 'ops'),
    ('hal_desc_sz', 'HalDescriptorSize', 'LongWord'),
    ('tx_ring_size', 'TransmitRingSize', 'LongWord'),
    ('full_monitor_mode', 'FullMonitorMode', 'Boolean'),
    ('dbr_debug_support', 'DirectBufferDebugSupport', 'Boolean'),
    ('cfr_support', 'ChannelFrequencyResponseSupport', 'Boolean'),
    ('interface_modes', 'InterfaceModes', 'LongWord'),
]


# struct ath11k_hw_ops members whose function each operations entry names.
OPERATION_MEMBERS = ['wmi_init_config']
LINUX_PATH = ['']


class Program:
    def __init__(self):
        self.parts = []  # (item or None, text)

    def add(self, item, text):
        self.parts.append((item, text))

    def build(self):
        lines, owners = [], []
        for item, text in self.parts:
            if item is not None and item.dropped:
                continue
            for line in text.split('\n'):
                lines.append(line)
                owners.append(item)
        return '\n'.join(lines) + '\n', owners


def compile_until_clean(program, scratch):
    source = os.path.join(scratch, 'wlan.c')
    binary = os.path.join(scratch, 'wlan')
    for attempt in range(400):
        text, owners = program.build()
        open(source, 'w').write(text)
        result = subprocess.run(['gcc', '-w', '-fmax-errors=0', '-Wno-error=incompatible-pointer-types',
                                 '-Wno-error=int-conversion', '-o', binary, source],
                                capture_output=True, text=True)
        if result.returncode == 0:
            return binary
        bad, required = set(), False
        for match in re.finditer(r'^%s:(\d+):\d+: error:' % re.escape(source), result.stderr, re.M):
            owner = owners[int(match.group(1)) - 1]
            if owner is None or owner.required:
                required = True
            else:
                bad.add(id(owner))
        if required and not bad:
            keep = os.path.join(ROOT, 'build', 'qualcomm-wlan.c')
            os.makedirs(os.path.dirname(keep), exist_ok=True)
            open(keep, 'w').write(text)
            sys.exit('a required part did not compile (kept as %s):\n%s' % (
                keep, '\n'.join(result.stderr.splitlines()[:40])))
        if not bad:
            sys.exit('gcc failed without an error line:\n' + result.stderr[:3000])
        for item, _ in program.parts:
            if item is not None and id(item) in bad:
                item.dropped = True
    sys.exit('gave up compiling')


def pascal_value(negative, value):
    if negative:
        return str(value - (1 << 64))
    if value < 10:
        return str(value)
    return '$%X' % value


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    if not os.path.isdir(os.path.join(linux, BASE)):
        sys.exit('no Linux source at ' + linux)
    headers = []
    for name in HAL_HEADERS:
        headers += [(item, 'hal') for item in parse_file(os.path.join(linux, BASE, name), name)]
    for name in NUMBER_HEADERS:
        headers += [(item, 'hal') for item in parse_file(os.path.join(linux, BASE, name), name, True)]
    # The device-facing structures of those headers (SMBIOS's board data
    # extension).
    for name, structs in NUMBER_HEADER_STRUCTS:
        headers += [(item, 'hal') for item in parse_file(os.path.join(linux, BASE, name), name)
                    if item.kind == 'struct' and item.name in structs]
    for name in WMI_HEADERS:
        headers += [(item, 'wmi') for item in parse_file(os.path.join(linux, BASE, name), name)]
    # The numbers .c files define for themselves.
    for name in ['dp_tx.c']:
        for item in parse_file(os.path.join(linux, BASE, name), name, True):
            if item.kind == 'define':
                headers.append((item, 'hal'))
    # qmi.h's strings (its numbers are QualcommWireless.QmiMessages').
    for item in parse_file(os.path.join(linux, BASE, 'qmi.h'), 'qmi.h', True):
        if item.kind == 'define' and not item.members[0] and item.members[1].startswith('"'):
            headers.append((item, 'hal'))
    # Enums the tables name, compiled but not written out.
    for path, names in [('include/uapi/linux/nl80211.h', ['nl80211_iftype', 'nl80211_band'])]:
        for item in parse_file(os.path.join(linux, path), path, True):
            if item.kind == 'enum' and item.name in names:
                item.required = True
                # The bands index the host's per-band capabilities.
                headers.insert(0, (item, 'hal' if item.name == 'nl80211_band' else 'none'))
    tables_items, tables, handlers = c_tables(linux)
    entries = hw_params_references(linux)

    program = Program()
    program.add(None, PRELUDE)
    # Defines first: macros may name what comes later.
    for item, _ in headers:
        if item.kind == 'define':
            program.add(item, item.text)
    for item in tables_items:
        if item.kind == 'define':
            program.add(item, item.text)
    # Then enums (a structure may hold one declared further on), then the rest.
    for item, _ in headers:
        if item.kind == 'enum':
            program.add(item, item.text)
    for item, _ in headers:
        if item.kind not in ('define', 'enum'):
            program.add(item, item.text)
    for item in tables_items:
        if item.kind != 'define':
            program.add(item, item.text)
    program.add(None, 'static void hex(const void *p, size_t n) { size_t i; for (i = 0; i < n; i++) '
                      'printf("%02x", ((const u8 *)p)[i]); }')
    program.add(None, 'int main(void) {')

    # Records: structures of the HAL and WMI headers without pointers.
    records = []
    for item, unit in headers:
        if item.kind != 'struct':
            continue
        if any(kind in ('pointer', '?') for kind, _, _, _ in item.members):
            continue
        records.append((item, unit))
        program.add(item, 'printf("STRUCT %s %%zu\\n", sizeof(struct %s));' % (item.name, item.name))
        for kind, field, dims, bitfield in item.members:
            if bitfield or not field:
                continue
            element = 'sizeof(((struct %s *)0)->%s%s)' % (item.name, field, '[0]' * dims.count('['))
            probe = Item('print', item.name + '.' + field, '', item.origin)
            program.add(probe, 'printf("FIELD %s %s %%zu %%zu %%zu\\n", offsetof(struct %s, %s), '
                               'sizeof(((struct %s *)0)->%s), %s);' % (
                                   item.name, field, item.name, field, item.name, field, element))
            item_fields = getattr(item, 'probes', [])
            item_fields.append((probe, kind, field, dims))
            item.probes = item_fields

    # Numbers: object-like #defines and enum members.
    values, seen = [], set()
    for item, unit in headers + [(t, 'hal') for t in tables_items if t.kind == 'define']:
        names = []
        if item.kind == 'define' and not item.members[0] and item.members[1]:
            names = [item.name]
        elif item.kind == 'enum':
            names = item.members
        if unit == 'none':
            names = []
        for name in names:
            if name in seen:
                continue
            seen.add(name)
            probe = Item('value', name, '', item.origin)
            probe.parent = item
            if item.kind == 'define' and item.members[1].startswith('"'):
                program.add(probe, 'printf("STRING %s %%s\\n", %s);' % (name, name))
            else:
                program.add(probe, 'printf("VALUE %s %%d %%llu\\n", (%s) < 0, (unsigned long long)(%s));' % (
                    name, name, name))
            values.append((probe, unit))

    # The tables.
    lines = []
    for name in tables.get('ce_pipe_config', []):
        lines.append('for (size_t i = 0; i < ARRAY_SIZE(%s); i++) printf("PIPE %s %%u %%u %%u %%u %%u %%u\\n", '
                     '%s[i].pipenum, %s[i].pipedir, %s[i].nentries, %s[i].nbytes_max, %s[i].flags, '
                     '%s[i].reserved);' % ((name, name) + (name,) * 6))
    for name in tables.get('service_to_pipe', []):
        lines.append('for (size_t i = 0; i < ARRAY_SIZE(%s); i++) printf("SERVICE %s %%u %%u %%u\\n", '
                     '%s[i].service_id, %s[i].pipedir, %s[i].pipenum);' % ((name, name) + (name,) * 3))
    handler_index = ' '.join('(f) == %s ? %d :' % (name, index + 1) for index, name in enumerate(handlers))
    lines.append('#define HANDLER(f) ((f) == 0 ? 0 : %s 99)' % handler_index)
    for name in tables.get('ce_attr', []):
        lines.append('for (size_t i = 0; i < ARRAY_SIZE(%s); i++) printf("ATTR %s %%u %%u %%u %%u %%d %%d\\n", '
                     '%s[i].flags, %s[i].src_nentries, %s[i].src_sz_max, %s[i].dest_nentries, '
                     'HANDLER(%s[i].recv_cb), HANDLER(%s[i].send_cb));' % ((name, name) + (name,) * 6))
    for name in tables.get('ath11k_hw_ring_mask', []):
        lines.append('printf("MASK %s "); hex(&%s, sizeof(%s)); printf("\\n");' % (name, name, name))
    for name in tables.get('ath11k_hw_tcl2wbm_rbm_map', []):
        lines.append('for (size_t i = 0; i < ARRAY_SIZE(%s); i++) printf("RBMMAP %s %%u %%u %%u\\n", '
                     '%s[i].tcl_ring_num, %s[i].wbm_ring_num, %s[i].rbm_id);' % ((name, name) + (name,) * 3))
    rbm_maps = tables.get('ath11k_hw_tcl2wbm_rbm_map', [])
    for name in tables.get('ath11k_hw_hal_params', []):
        which = ' '.join('%s.tcl2wbm_rbm_map == %s ? %d :' % (name, m, i) for i, m in enumerate(rbm_maps))
        lines.append('printf("HALPARAMS %s %%u %%d %%zu\\n", %s.rx_buf_rbm, %s -1, %s.num_tx_rings);' % (
            name, name, which, name))
    lines.append('{ struct ath11k_base ab; char memory[4];')
    lines.append('ab.mem = ab.mem_ce = memory;')
    for name in tables['regs']:
        lines.append('ab.hw_params.regs = &%s; ath11k_hal_srng_create_config(&ab);' % name)
        lines.append('for (size_t i = 0; i < ARRAY_SIZE(hw_srng_config_template); i++) { '
                     'struct hal_srng_config *s = &ab.hal.srng_config[i]; '
                     'printf("SRNG %s %%zu %%d %%u %%u %%u %%u %%u %%u %%u %%u %%u\\n", i, s->start_ring_id, '
                     's->max_rings, s->entry_size, s->reg_start[0], s->reg_start[1], s->reg_size[0], '
                     's->reg_size[1], s->lmac_ring, s->ring_dir, s->max_size); }' % name)
    lines.append('}')
    # The register macros of the driver's state (one parameter, ab), per register table.
    macros = [item.name for item, unit in headers if item.kind == 'define' and item.members[0] and
              re.match(r'#define\s+\w+\(ab\)', item.text) and item.origin in ('hal.h', 'hw.h')]
    program.add(None, '{ struct ath11k_base abv; char memory[4]; struct ath11k_base *ab = &abv; '
                      'abv.mem = abv.mem_ce = memory;')
    for name in tables['regs']:
        program.add(None, 'abv.hw_params.regs = &%s;' % name)
        for macro in macros:
            program.add(Item('print', macro, '', 'hal.h'),
                        'printf("HALREG %s %s %%u\\n", (u32)(%s(ab)));' % (name, macro, macro))
    program.add(None, '}')
    lines.append('printf("POLICYCOUNT %zu\\n", ARRAY_SIZE(wmi_tlv_policies));')
    lines.append('for (size_t i = 0; i < ARRAY_SIZE(wmi_tlv_policies); i++) if (wmi_tlv_policies[i].min_len) '
                 'printf("POLICY %zu %zu\\n", i, wmi_tlv_policies[i].min_len);')
    for line in lines:
        program.add(Item('print', 'tables', '', 'tables', required=True), line)
    for index, entry in enumerate(entries):
        for c_field, _, kind in PARAMETER_FIELDS:
            value = entry.get(c_field, '0')
            if kind.startswith('table:') or kind == 'ops':
                text = 'printf("PARAMREF %d %s %s\\n");' % (index, c_field, value.lstrip('&') if value != '0'
                                                              else '-')
            else:
                text = 'printf("PARAM %d %s %%lld\\n", (long long)(%s));' % (index, c_field, value)
            program.add(Item('print', 'param', '', 'core.c', required=kind.startswith('table:')), text)
    program.add(None, 'return 0; }')

    with tempfile.TemporaryDirectory() as scratch:
        binary = compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    dropped = sorted('%s %s %s' % (item.origin, item.kind, item.name) for item, _ in headers
                     if item.dropped and item.kind in ('struct', 'enum', 'define'))
    keep = os.path.join(ROOT, 'build', 'qualcomm-wlan-left-out.txt')
    os.makedirs(os.path.dirname(keep), exist_ok=True)
    open(keep, 'w').write('\n'.join(dropped) + '\n')
    print('%d definitions left out (host-only or not compilable alone), listed in %s' % (len(dropped), keep))
    write_units(linux, output, headers, records, values, tables, handlers, entries)


def write_units(linux, output, headers, records, values, tables, handlers, entries):
    LINUX_PATH[0] = linux
    sizes, fields, numbers, strings = {}, {}, {}, {}
    pipes, services, attrs, masks, rbms, hal_params, srngs, policies = {}, {}, {}, {}, {}, {}, {}, {}
    params, refs, halregs = {}, {}, {}
    policy_count = 0
    for line in output:
        kind, _, rest = line.partition(' ')
        parts = rest.split(' ')
        if kind == 'STRUCT':
            sizes[parts[0]] = int(parts[1])
        elif kind == 'FIELD':
            fields[(parts[0], parts[1])] = tuple(int(x) for x in parts[2:5])
        elif kind == 'VALUE':
            numbers[parts[0]] = (parts[1] == '1', int(parts[2]))
        elif kind == 'STRING':
            strings[parts[0]] = rest.split(' ', 1)[1] if ' ' in rest else ''
        elif kind == 'PIPE':
            pipes.setdefault(parts[0], []).append([int(x) for x in parts[1:]])
        elif kind == 'SERVICE':
            services.setdefault(parts[0], []).append([int(x) for x in parts[1:]])
        elif kind == 'ATTR':
            attrs.setdefault(parts[0], []).append([int(x) for x in parts[1:]])
        elif kind == 'MASK':
            masks[parts[0]] = bytes.fromhex(parts[1])
        elif kind == 'RBMMAP':
            rbms.setdefault(parts[0], []).append([int(x) for x in parts[1:]])
        elif kind == 'HALPARAMS':
            hal_params[parts[0]] = [int(x) for x in parts[1:]]
        elif kind == 'SRNG':
            srngs.setdefault(parts[0], []).append([int(x) for x in parts[1:]])
        elif kind == 'POLICYCOUNT':
            policy_count = int(parts[0])
        elif kind == 'POLICY':
            policies[int(parts[0])] = int(parts[1])
        elif kind == 'HALREG':
            halregs.setdefault(parts[0], []).append((parts[1], int(parts[2])))
        elif kind == 'PARAM':
            params[(int(parts[0]), parts[1])] = int(parts[2])
        elif kind == 'PARAMREF':
            refs[(int(parts[0]), parts[1])] = parts[2]

    record_of = {}
    for item, unit in records:
        if item.name in sizes and sizes[item.name] > 0:
            record_of[item.name] = (record_name(item.name), unit)

    units = {'hal': [], 'wmi': []}
    test = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py from Linux 7.3.7\'s ath11k',
            '  headers: every record\'s size and field offsets as gcc has them. Do not edit. }', '',
            'procedure CheckAth11kWlanLayouts;', 'begin']
    taken = {'hal': set(), 'wmi': set()}

    def unique(unit, name):
        key = name.lower()
        while key in taken[unit] or key in taken['hal']:
            name += '_'
            key = name.lower()
        taken[unit].add(key)
        return name

    record_names = {}
    for item, unit in records:
        if item.name not in record_of:
            continue
        name = unique(unit, record_name(item.name))
        unique(unit, 'P' + name[1:])
        record_names[item.name] = name
    for item, unit in records:
        if item.name not in record_names:
            continue
        name = record_names[item.name]
        size = sizes[item.name]
        out = units[unit]
        out.append('  { struct %s (%s), %d bytes. }' % (item.name, item.origin, size))
        out.append('  %s = packed record' % name)
        test.append("  Check(SizeOf(%s) = %d, 'ath11k: sizeof(struct %s)');" % (name, size, item.name))
        position, used = 0, set()
        for probe, kind, field, dims in getattr(item, 'probes', []):
            if probe.dropped or (item.name, field) not in fields:
                continue
            offset, total, element = fields[(item.name, field)]
            if total == 0 or offset < position:
                continue
            if offset > position:
                out.append('    Reserved%d: array[0..%d] of Byte;' % (position, offset - position - 1))
                used.add(('reserved%d' % position))
            pascal = None
            base = kind.replace('const ', '')
            if base in BASIC and BASIC[base][1] == element:
                pascal = BASIC[base][0]
            elif base.startswith('struct ') and base[7:] in record_names and sizes.get(base[7:]) == element:
                pascal = record_names[base[7:]]
            elif base.startswith('enum ') and element == 4:
                pascal = 'LongWord'
            count = total // element if element else 0
            if pascal is None or element * count != total:
                pascal, count = 'Byte', total
            fname = field_name(field)
            while fname.lower() in used:
                fname += '_'
            used.add(fname.lower())
            if count == 1 and not dims:
                out.append('    %s: %s;' % (fname, pascal))
            else:
                out.append('    %s: array[0..%d] of %s;' % (fname, count - 1, pascal))
            test.append("  Check(PtrUInt(@P%s(nil)^.%s) = %d, 'ath11k: %s.%s');" % (
                name[1:], fname, offset, item.name, field))
            position = offset + total
        if position < size:
            out.append('    Reserved%d: array[0..%d] of Byte;' % (position, size - position - 1))
        out.append('  end;')
        out.append('  P%s = ^%s;' % (name[1:], name))
        out.append('')
    test.append('end;')

    constants = {'hal': [], 'wmi': []}
    for probe, unit in values:
        name = probe.name
        if probe.dropped:
            continue
        if name in numbers:
            negative, value = numbers[name]
            constants[unit].append('  %s = %s;' % (unique(unit, camel(name)), pascal_value(negative, value)))
        elif name in strings:
            constants[unit].append("  %s = '%s';" % (unique(unit, camel(name)), strings[name]))

    hal = [LICENCE % 'hw.h, hal*.h, rx_desc.h, ce.h, htc.h, dp*.h, core.h, hw.c, ce.c, hal.c, core.c',
           '{\n  ath11k\'s HAL, copy engine, HTC and HTT definitions, made by\n'
           '  tools/WirelessTest/make-qualcomm-wlan.py from Linux\'s headers with the\n'
           '  numbers gcc has: records laid out at gcc\'s offsets, #defines and enum\n'
           '  members, and hw.c\'s, ce.c\'s and hal.c\'s tables. Do not edit; run the\n'
           '  script again.\n}',
           'unit QualcommWireless.HalDefinitions;\n\n{$mode objfpc}\n\ninterface\n', 'const']
    hal += constants['hal']
    hal.append('\ntype')
    hal += units['hal']
    hal += table_declarations(tables, pipes, services, attrs, masks, rbms, hal_params, srngs, handlers,
                              entries, refs, params)
    hal += register_macros(tables, halregs)
    hal.append('\nimplementation\n\nend.')
    write(os.path.join(ROOT, 'kernel/drivers/network/wireless/QualcommWireless.HalDefinitions.pas'), hal)

    wmi = [LICENCE % 'wmi.h, wmi.c',
           '{\n  ath11k\'s WMI definitions, made by tools/WirelessTest/make-qualcomm-wlan.py\n'
           '  from Linux\'s wmi.h with the numbers gcc has: the tag, command and event\n'
           '  ids and every other enum and #define, the wmi_* structures laid out at\n'
           '  gcc\'s offsets, and wmi.c\'s TLV policy (the least length of each tag).\n'
           '  Do not edit; run the script again.\n}',
           'unit QualcommWireless.WmiDefinitions;\n\n{$mode objfpc}\n\ninterface\n\nuses\n'
           '  QualcommWireless.HalDefinitions;\n', 'const']
    wmi += constants['wmi']
    wmi.append('  Ath11kWmiTlvPolicyCount = %d;' % policy_count)
    wmi.append('\ntype')
    wmi += units['wmi']
    wmi.append('const')
    wmi.append('  { wmi_tlv_policies[].min_len, by tag (0: no least length). }')
    wmi.append('  Ath11kWmiTlvMinimumLengths: array[0..%d] of Word = (' % (policy_count - 1))
    wmi += number_rows([policies.get(index, 0) for index in range(policy_count)], 16)
    wmi.append('\nimplementation\n\nend.')
    write(os.path.join(ROOT, 'kernel/drivers/network/wireless/QualcommWireless.WmiDefinitions.pas'), wmi)
    write(os.path.join(HERE, 'WirelessTest.QualcommWlanLayouts.inc'), test)


def number_rows(numbers, per_line, close=True):
    rows = []
    for start in range(0, len(numbers), per_line):
        rows.append('    ' + ', '.join(str(n) for n in numbers[start:start + per_line]))
    text = ',\n'.join(rows)
    return [text + (');' if close else '')]


def table_declarations(tables, pipes, services, attrs, masks, rbms, hal_params, srngs, handlers, entries, refs,
                       params):
    out = ['  { struct ce_pipe_config (hw.c\'s target tables). }',
           '  TAth11kTargetPipe = record', '    PipeNumber, Direction, Entries, MaximumBytes, Flags, Reserved: LongWord;',
           '  end;', '  { struct service_to_pipe. }',
           '  TAth11kServicePipe = record', '    ServiceId, Direction, PipeNumber: LongWord;', '  end;',
           '  { struct ce_attr (ce.c\'s host tables); the callbacks by Ath11kCopyEngineHandler*. }',
           '  TAth11kCopyEngineAttributes = record',
           '    Flags, SourceEntries, SourceMaximumBytes, DestinationEntries: LongWord;',
           '    ReceiveHandler, SendHandler: LongWord;', '  end;',
           '  { struct hal_srng_config as ath11k_hal_srng_create_config makes it. }',
           '  TAth11kSrngConfiguration = record',
           '    StartRingId: LongInt;', '    MaximumRings, EntrySize: LongWord;',
           '    RegisterStart: array[0..1] of LongWord;', '    RegisterSize: array[0..1] of LongWord;',
           '    LmacRing: Boolean;', '    RingDirection, MaximumSize: LongWord;', '  end;',
           '  { struct ath11k_hw_tcl2wbm_rbm_map. }',
           '  TAth11kTclToWbmMap = record', '    TclRing, WbmRing, ReturnBufferManager: LongWord;', '  end;',
           '  { struct ath11k_hw_hal_params. }',
           '  TAth11kHalParameters = record', '    ReceiveBufferManager: LongWord;', '    MapTable: LongInt;',
           '    TransmitRingCount: LongWord;',
           '  end;',
           '  { The tables an ath11k_hw_params entry names (indexes into the arrays below), with the fields',
           '    QualcommWireless.HardwareTables leaves out. }',
           '  TAth11kParameterTables = record']
    for _, field, kind in PARAMETER_FIELDS:
        out.append('    %s: %s;' % (field, 'LongInt' if kind.startswith('table:') or kind == 'ops' else kind))
    out.append('  end;')
    out.append('\nconst')
    for index, name in enumerate(handlers):
        out.append('  Ath11kCopyEngineHandler%s = %d;' % (camel(re.sub(r'^ath11k_', '', name)), index + 1))
    ops = sorted({refs[key] for key in refs if key[1] == 'hw_ops' and refs[key] != '-'})
    for index, name in enumerate(ops):
        out.append('  Ath11kOperations%s = %d;' % (camel(name.replace('_ops', '')), index))
    # The functions each struct ath11k_hw_ops of hw.c names, by member:
    # Ath11kHardwareOperation<Function> numbers them, the tables give each
    # operations entry's.
    hw_c = strip_comments(open(os.path.join(LINUX_PATH[0], BASE, 'hw.c')).read())
    members = {}
    for name in ops:
        body = block_after(hw_c, hw_c.index('const struct ath11k_hw_ops %s = ' % name))
        for member, function in re.findall(r'\.(\w+)\s*=\s*(\w+)', body):
            members.setdefault(member, {})[name] = function
    for member in OPERATION_MEMBERS:
        functions = sorted(set(members[member].values()))
        for index, function in enumerate(functions):
            out.append('  Ath11kHardwareOperation%s = %d;' % (camel(function.replace('ath11k_', '')), index))
        out.append('  { hw_ops->%s of each operations entry. }' % member)
        out.append('  Ath11kOperations%s: array[0..%d] of Byte = (%s);' % (
            camel(member), len(ops) - 1, ', '.join(str(functions.index(members[member][name])) for name in ops)))

    def table_of(kind, rows_of, width, row_text, type_name, label):
        names = tables.get(kind, [])
        result = []
        for index, name in enumerate(names):
            result.append('  { %s }' % name)
            rows = rows_of[name]
            result.append('  %s%s: array[0..%d] of %s = (' % (label, camel(name.replace('ath11k_', '')),
                                                                len(rows) - 1, type_name))
            result.append(',\n'.join('    ' + row_text(row) for row in rows) + ');')
        return result

    out += table_of('ce_pipe_config', pipes, 6, lambda r: '(PipeNumber: %d; Direction: %d; Entries: %d; '
                    'MaximumBytes: %d; Flags: $%X; Reserved: %d)' % tuple(r), 'TAth11kTargetPipe', 'Ath11k')
    out += table_of('service_to_pipe', services, 3, lambda r: '(ServiceId: $%X; Direction: %d; PipeNumber: %d)'
                    % tuple(r), 'TAth11kServicePipe', 'Ath11k')
    out += table_of('ce_attr', attrs, 6, lambda r: '(Flags: $%X; SourceEntries: %d; SourceMaximumBytes: %d; '
                    'DestinationEntries: %d; ReceiveHandler: %d; SendHandler: %d)' % tuple(r),
                    'TAth11kCopyEngineAttributes', 'Ath11k')
    out += table_of('ath11k_hw_tcl2wbm_rbm_map', rbms, 3, lambda r: '(TclRing: %d; WbmRing: %d; '
                    'ReturnBufferManager: %d)' % tuple(r), 'TAth11kTclToWbmMap', 'Ath11k')
    for name in tables.get('ath11k_hw_ring_mask', []):
        data = masks[name]
        out.append('  { %s: struct ath11k_hw_ring_mask\'s bytes (THwRingMask\'s fields in order) }' % name)
        out.append('  Ath11k%s: array[0..%d] of Byte = (' % (camel(name.replace('ath11k_', '')), len(data) - 1))
        out += number_rows(list(data), 16)
    out.append('  Ath11kHalParameterTables: array[0..%d] of TAth11kHalParameters = (' % (
        len(tables['ath11k_hw_hal_params']) - 1))
    out.append(',\n'.join('    (ReceiveBufferManager: %d; MapTable: %d; TransmitRingCount: %d) { %s }' % (
        hal_params[n][0], hal_params[n][1], hal_params[n][2], n)
                          for n in tables['ath11k_hw_hal_params']) + ');')
    count = len(srngs[tables['regs'][0]])
    out.append('  Ath11kSrngRingTypes = %d;' % count)
    out.append('  { hal.c\'s srng_config for each register table of QualcommWireless.HardwareTables, by ring type. }')
    out.append('  Ath11kSrngConfigurations: array[0..%d, 0..%d] of TAth11kSrngConfiguration = (' % (
        len(tables['regs']) - 1, count - 1))
    groups = []
    for name in tables['regs']:
        rows = []
        for row in srngs[name]:
            rows.append('     (StartRingId: %d; MaximumRings: %d; EntrySize: %d; RegisterStart: ($%X, $%X); '
                        'RegisterSize: ($%X, $%X); LmacRing: %s; RingDirection: %d; MaximumSize: $%X)' % (
                            row[1], row[2], row[3], row[4], row[5], row[6], row[7],
                            'True' if row[8] else 'False', row[9], row[10]))
        groups.append('    ( { %s }\n%s)' % (name, ',\n'.join(rows)))
    out.append(',\n'.join(groups) + ');')
    out.append('  { What every entry of core.c\'s ath11k_hw_params names, in its order. }')
    out.append('  Ath11kParameterTableIndexes: array[0..%d] of TAth11kParameterTables = (' % (len(entries) - 1))
    rows = []
    for index in range(len(entries)):
        values = []
        for c_field, field, kind in PARAMETER_FIELDS:
            if kind.startswith('table:'):
                name = refs[(index, c_field)]
                names = tables.get(kind[6:], [])
                values.append('%s: %d' % (field, names.index(name) if name in names else -1))
            elif kind == 'ops':
                name = refs[(index, c_field)]
                values.append('%s: %d' % (field, ops.index(name) if name in ops else -1))
            elif kind == 'Boolean':
                values.append('%s: %s' % (field, 'True' if params[(index, c_field)] else 'False'))
            else:
                values.append('%s: $%X' % (field, params[(index, c_field)]))
        rows.append('    (' + '; '.join(values) + ')')
    out.append(',\n'.join(rows) + ');')
    out.append('  { The tables by index, as Ath11kParameterTableIndexes counts them. }')
    for kind, label, type_name in [('ce_pipe_config', 'TargetPipeTables', 'PAth11kTargetPipe'),
                                   ('service_to_pipe', 'ServicePipeTables', 'PAth11kServicePipe'),
                                   ('ce_attr', 'CopyEngineAttributeTables', 'PAth11kCopyEngineAttributes'),
                                   ('ath11k_hw_ring_mask', 'RingMaskTables', 'PByte'),
                                   ('ath11k_hw_tcl2wbm_rbm_map', 'TclToWbmMapTables', 'PAth11kTclToWbmMap')]:
        names = tables.get(kind, [])
        out.append('  Ath11k%s: array[0..%d] of %s = (%s);' % (
            label, len(names) - 1, type_name,
            ', '.join('@Ath11k%s[0]' % camel(name.replace('ath11k_', '')) for name in names)))
    out.insert(0, '')
    pointer_types = ['  PAth11kTargetPipe = ^TAth11kTargetPipe;', '  PAth11kServicePipe = ^TAth11kServicePipe;',
                     '  PAth11kCopyEngineAttributes = ^TAth11kCopyEngineAttributes;',
                     '  PAth11kTclToWbmMap = ^TAth11kTclToWbmMap;']
    index = out.index('  TAth11kParameterTables = record')
    out[index:index] = pointer_types
    return out


def register_macros(tables, halregs):
    names = [name for name, _ in halregs[tables['regs'][0]]]
    for table in tables['regs']:
        if [name for name, _ in halregs[table]] != names:
            sys.exit('register macros differ between tables')
    out = ['\ntype', '  { hal.h\'s and hw.h\'s register macros of ab (ab->hw_params.regs), evaluated for a',
           '    register table. }', '  TAth11kHalRegisterMacros = record']
    for name in names:
        out.append('    %s: LongWord;' % camel(name))
    out.append('  end;')
    out.append('  PAth11kHalRegisterMacros = ^TAth11kHalRegisterMacros;')
    out.append('\nconst')
    out.append('  { By register table, as QualcommWireless.HardwareTables orders them. }')
    out.append('  Ath11kHalRegisterMacroTables: array[0..%d] of TAth11kHalRegisterMacros = (' % (
        len(tables['regs']) - 1))
    rows = []
    for table in tables['regs']:
        values = ['%s: $%X' % (camel(name), value) for name, value in halregs[table]]
        lines, line = [], '    ( { %s }\n     ' % table
        for value in values:
            if len(line.split('\n')[-1]) + len(value) > 110:
                lines.append(line.rstrip())
                line = '     '
            line += value + '; '
        rows.append('\n'.join(lines + [line.rstrip('; ') + ')']))
    out.append(',\n'.join(rows) + ');')
    return out


def write(path, lines):
    with open(path, 'w') as output:
        output.write('\n'.join(lines) + '\n')
    print('wrote', path, len(lines), 'lines')


if __name__ == '__main__':
    main()
    sys.path.insert(0, HERE)
    import qualcomm_hal_trace
    qualcomm_hal_trace.hal_trace(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_wmi_trace
    qualcomm_wmi_trace.wmi_trace(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_dp_trace
    qualcomm_dp_trace.dp_trace(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_wmi_command_trace
    qualcomm_wmi_command_trace.command_trace(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_wmi_event_trace
    qualcomm_wmi_event_trace.event_trace(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_rx_descriptors
    qualcomm_rx_descriptors.rx_descriptors(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
    import qualcomm_mac_tables
    qualcomm_mac_tables.mac_tables(sys.modules[__name__], sys.argv[1] if len(sys.argv) > 1 else DEFAULT)
