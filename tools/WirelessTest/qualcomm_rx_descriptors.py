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
Part of make-qualcomm-wlan.py: hw.c's RX descriptor accessors (the
rx_desc_* and mpdu_info_get_peerid members of struct ath11k_hw_ops, and
tx_mesh_enable) translated into kernel/drivers/network/wireless/
QualcommWireless.RxDescriptors.pas. Each function's body is matched to one
of the shapes hw.c uses (a FIELD_GET of a little-endian word, a mask, a
word, a pointer into the descriptor, the end TLVs' copy, the MSDU length's
store); the offsets and masks are what gcc makes of them, and a body of
any other shape stops the generator. The operations tables of hw.c give
each chip's functions. Linux's own functions, compiled on the host, read
pseudo-random descriptors for the host test
(WirelessTest.QualcommRxDescriptors.inc).
"""

import os
import re
import subprocess
import sys
import tempfile

PREFIX = 'ath11k_hw_'
SEEDS = 4
TEXTS = {}

SHAPES = [
    ('fieldbool', r'return !!FIELD_GET\((\w+), __le(16|32)_to_cpu\(desc->(u\.[\w\.]+)\)\);$'),
    ('field', r'return FIELD_GET\((\w+), __le(16|32)_to_cpu\(desc->(u\.[\w\.]+)\)\);$'),
    ('and', r'return __le(16|32)_to_cpu\(desc->(u\.[\w\.]+)\) & (\w+);$'),
    ('value', r'return __le(16|32)_to_cpu\(desc->(u\.[\w\.]+)\);$'),
    ('pointer', r'return &?desc->(u\.[\w\.]+?)(?:\[0\])?;$'),
    ('peerid', r'(?:u16 peer_id = 0; peer_id = |return )FIELD_GET\((\w+), __le32_to_cpu\(mpdu_info->(u\.[\w\.]+)\)\);(?: return peer_id;)?$'),
    ('mesh', r'tcl_cmd->(info\d) \|= FIELD_PREP\((\w+), true\);$'),
    ('setlen', r'u32 info = __le32_to_cpu\(desc->(u\.[\w\.]+)\); info &= ~(\w+); info \|= FIELD_PREP\(\2, len\); '
               r'desc->\1 = __cpu_to_le32\(info\);$'),
    ('copy', r'((?:memcpy\(\(u8 \*\)&fdesc->u\.\w+\.\w+, \(u8 \*\)&ldesc->u\.\w+\.\w+, sizeof\(struct \w+\)\); ?)+)$'),
]

PASCAL_TYPES = {'bool': 'Boolean', 'u8': 'Byte', 'u16': 'Word', 'u32': 'LongWord', 'u8 *': 'PByte',
                'struct rx_attention *': 'PByte', 'u8*': 'PByte', 'void': None}


def functions(hw_c):
    found = []
    pattern = re.compile(r'^(?:static )?(bool|u8|u16|u32|u8 \*|struct rx_attention \*|void)\s*(%s(\w+?)_'
                         r'(rx_desc_\w+|mpdu_info_get_peerid|tx_mesh_enable))\(([^)]*)\)\s*\{(.*?)^\}' % PREFIX,
                         re.M | re.S)
    for match in pattern.finditer(hw_c):
        result, name, family, member, parameters, body = match.groups()
        body = ' '.join(body.split())
        body = body.replace('( ', '(').replace(' )', ')')
        for kind, shape in SHAPES:
            parts = re.match(shape, body)
            if parts:
                found.append((name, result.strip(), family, member, kind, parts.groups()))
                TEXTS[name] = match.group(0)
                break
        else:
            sys.exit('qualcomm_rx_descriptors: %s has a body of no known shape: %s' % (name, body))
    return found


def program_text(generator, linux, items):
    import qualcomm_dp_trace
    base = os.path.join(linux, generator.BASE)
    lines = [generator.PRELUDE]
    program = generator.Program()
    program.add(None, generator.PRELUDE)
    for name in ['hal_desc.h', 'rx_desc.h', 'hal.h', 'hal_tx.h', 'hal_rx.h']:
        for item in generator.parse_file(os.path.join(base, name), name):
            if item.kind != 'forward':
                program.add(item, item.text)
    return program


def rx_descriptors(generator, linux):
    base = os.path.join(linux, generator.BASE)
    hw_c = generator.strip_comments(open(os.path.join(base, 'hw.c')).read())
    found = functions(hw_c)
    # Each function's struct ath11k_hw_ops member, as the operations tables name it.
    member_of = {}
    for op in re.findall(r'^const struct ath11k_hw_ops (\w+) = ', hw_c, re.M):
        body = generator.block_after(hw_c, hw_c.index('const struct ath11k_hw_ops %s = ' % op))
        for member, function in re.findall(r'\.(\w+)\s*=\s*(\w+)', body):
            member_of[function] = member
    for name in [entry[0] for entry in found]:
        if name not in member_of:
            sys.exit('qualcomm_rx_descriptors: no operations table names %s' % name)
    found = [(name, result, family, member_of[name], kind, parts) for name, result, family, _, kind, parts in found]
    program = generator.Program()
    program.add(None, generator.PRELUDE + r"""
struct ath11k_base;
struct sk_buff;
#define __le32_to_cpu(x) ((u32)(x))
#define __le16_to_cpu(x) ((u16)(x))
#define __cpu_to_le32(x) ((u32)(x))
""")
    for name in ['hal_desc.h', 'rx_desc.h', 'hal.h', 'hal_tx.h', 'hal_rx.h']:
        for item in generator.parse_file(os.path.join(base, name), name):
            if item.kind != 'forward':
                program.add(item, item.text)
    for name, result, family, member, kind, parts in found:
        program.add(None, TEXTS[name])
    # Offsets and masks as gcc has them.
    main = ['static u32 lcg; static u8 next(void) { lcg = lcg * 1103515245u + 12345u; return lcg >> 16; }',
            'static u32 hash(const void *p, u32 n) { const u8 *b = p; u32 h = 2166136261u, i; '
            'for (i = 0; i < n; i++) { h ^= b[i]; h *= 16777619u; } return h; }',
            'union rd { struct hal_rx_desc d; u8 b[512]; }; union tcd { struct hal_tcl_data_cmd t; u8 b[64]; };',
            'int main(void) {', 'static union rd a, c; '
            'static union { struct hal_rx_mpdu_info m; u8 b[64]; } mi; '
            'static union tcd tc; u32 i;',
            'printf("SIZE %zu %zu %zu\\n", sizeof(struct hal_rx_desc), sizeof(struct hal_rx_mpdu_info), '
            'sizeof(struct hal_tcl_data_cmd));']
    for index, (name, result, family, member, kind, parts) in enumerate(found):
        if kind in ('fieldbool', 'field'):
            main.append('printf("NUM %d %%zu %%u\\n", offsetof(struct hal_rx_desc, %s), (u32)(%s));' % (
                index, parts[2], parts[0]))
        elif kind == 'and':
            main.append('printf("NUM %d %%zu %%u\\n", offsetof(struct hal_rx_desc, %s), (u32)(%s));' % (
                index, parts[1], parts[2]))
        elif kind == 'value':
            main.append('printf("NUM %d %%zu 0\\n", offsetof(struct hal_rx_desc, %s));' % (index, parts[1]))
        elif kind == 'pointer':
            main.append('printf("NUM %d %%zu 0\\n", offsetof(struct hal_rx_desc, %s));' % (index, parts[0]))
        elif kind == 'peerid':
            main.append('printf("NUM %d %%zu %%u\\n", offsetof(struct hal_rx_mpdu_info, %s), (u32)(%s));' % (
                index, parts[1], parts[0]))
        elif kind == 'mesh':
            main.append('printf("NUM %d %%zu %%u\\n", offsetof(struct hal_tcl_data_cmd, %s), (u32)(%s));' % (
                index, parts[0], parts[1]))
        elif kind == 'setlen':
            main.append('printf("NUM %d %%zu %%u\\n", offsetof(struct hal_rx_desc, %s), (u32)(%s));' % (
                index, parts[0], parts[1]))
        elif kind == 'copy':
            copies = re.findall(r'&fdesc->(u\.\w+\.\w+), \(u8 \*\)&ldesc->(u\.\w+\.\w+), sizeof\((struct \w+)\)',
                                parts[0])
            for target, source, size in copies:
                if target != source:
                    sys.exit('qualcomm_rx_descriptors: %s copies between different fields' % name)
                main.append('printf("COPY %d %%zu %%zu\\n", offsetof(struct hal_rx_desc, %s), sizeof(%s));' % (
                    index, target, size))
    # Linux's functions on pseudo-random descriptors.
    for seed in range(SEEDS):
        main.append('lcg = %d; for (i = 0; i < sizeof(a.b); i++) a.b[i] = next(); for (i = 0; i < sizeof(c.b); i++) '
                    'c.b[i] = next(); for (i = 0; i < sizeof(mi.b); i++) mi.b[i] = next(); '
                    'for (i = 0; i < sizeof(tc.b); i++) tc.b[i] = next();' % (seed * 7919 + 1))
        for index, (name, result, family, member, kind, parts) in enumerate(found):
            if kind == 'peerid':
                call = 'printf("RUN %d %d %%u\\n", (u32)%s(&mi.m));' % (seed, index, name)
            elif kind == 'mesh':
                call = ('{ static union tcd t2; t2 = tc; %s(NULL, &t2.t); '
                        'printf("RUN %d %d %%u\\n", hash(t2.b, sizeof(t2.b))); }' % (name, seed, index))
            elif kind == 'copy':
                call = ('{ static union rd f; f = c; %s(&f.d, &a.d); '
                        'printf("RUN %d %d %%u\\n", hash(f.b, sizeof(f.b))); }' % (name, seed, index))
            elif kind == 'setlen':
                call = ('{ static union rd f; f = a; %s(&f.d, 0x%x); '
                        'printf("RUN %d %d %%u\\n", hash(f.b, sizeof(f.b))); }' % (name, 0x1357 + seed * 0x2222,
                                                                              seed, index))
            elif kind == 'pointer':
                call = 'printf("RUN %d %d %%u\\n", (u32)((u8 *)%s(&a.d) - a.b));' % (seed, index, name)
            else:
                call = 'printf("RUN %d %d %%u\\n", (u32)%s(&a.d));' % (seed, index, name)
            main.append(call)
    main.append('return 0; }')
    program.add(None, '\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        binary = generator.compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    numbers, copies, runs = {}, {}, {}
    sizes = None
    for line in output:
        words = line.split()
        if words[0] == 'SIZE':
            sizes = [int(w) for w in words[1:]]
        elif words[0] == 'NUM':
            numbers[int(words[1])] = (int(words[2]), int(words[3]))
        elif words[0] == 'COPY':
            copies.setdefault(int(words[1]), []).append((int(words[2]), int(words[3])))
        elif words[0] == 'RUN':
            runs[(int(words[1]), int(words[2]))] = int(words[3])
    camel = generator.camel

    def shift(mask):
        return (mask & -mask).bit_length() - 1

    def pascal_name(name):
        return camel(name[len(PREFIX):])

    unit = ['{', '  FreePascalOS', '  Copyright (C) 2026 Brandon Scott', '',
            '  This program is free software: you can redistribute it and/or modify',
            '  it under the terms of the GNU General Public License as published by',
            '  the Free Software Foundation, either version 3 of the License, or',
            '  (at your option) any later version.', '',
            '  This program is distributed in the hope that it will be useful,',
            '  but WITHOUT ANY WARRANTY; without even the implied warranty of',
            '  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the',
            '  GNU General Public License for more details.', '',
            '  You should have received a copy of the GNU General Public License',
            '  along with this program.  If not, see <https://www.gnu.org/licenses/>.', '', '}', '',
            '{ Generated by tools/WirelessTest/make-qualcomm-wlan.py (qualcomm_rx_descriptors.py) from',
            '  Linux 7.3.7\'s ath11k hw.c: the RX descriptor accessors of struct ath11k_hw_ops (and',
            '  tx_mesh_enable) for each descriptor layout, at the offsets and with the masks gcc has, and',
            '  the functions each operations table names (index Ath11kOperations*). Do not edit. }',
            'unit QualcommWireless.RxDescriptors;', '', '{$mode objfpc}', '{$pointermath on}', '', 'interface', '',
            'const', '  Ath11kRxDescriptorBytes = %d;' % sizes[0], '  Ath11kRxMpduInfoBytes = %d;' % sizes[1],
            '  Ath11kTclDataCommandBytes = %d;' % sizes[2], '', 'type']
    members = []
    for name, result, family, member, kind, parts in found:
        if member not in [m for m, _, _ in members]:
            members.append((member, result, kind))
    signatures = {}
    for member, result, kind in members:
        pascal = PASCAL_TYPES[result]
        if kind == 'peerid':
            args = 'MpduInfo: PByte'
        elif kind == 'mesh':
            args = 'TclCommand: PByte'
        elif kind == 'copy':
            args = 'First, Last: PByte'
        elif kind == 'setlen':
            args = 'Descriptor: PByte; Length: Word'
        else:
            args = 'Descriptor: PByte'
        if pascal:
            signatures[member] = ('function(%s): %s' % (args, pascal), args, pascal)
        else:
            signatures[member] = ('procedure(%s)' % args, args, None)
    unit.append('  { struct ath11k_hw_ops\'s descriptor members. }')
    unit.append('  TAth11kRxDescriptorOperations = record')
    for member, _, _ in members:
        unit.append('    %s: %s;' % (camel(member), signatures[member][0]))
    unit.append('  end;')
    unit.append('  PAth11kRxDescriptorOperations = ^TAth11kRxDescriptorOperations;')
    unit.append('')
    # The operations tables.
    ops = sorted(set(re.findall(r'^const struct ath11k_hw_ops (\w+) = ', hw_c, re.M)))
    tables = {}
    for op in ops:
        body = generator.block_after(hw_c, hw_c.index('const struct ath11k_hw_ops %s = ' % op))
        tables[op] = dict(re.findall(r'\.(\w+)\s*=\s*(\w+)', body))
    unit.append('{ The descriptor functions of hw.c\'s operations table Operation (Ath11kOperations*). }')
    unit.append('function Ath11kRxDescriptorOperations(Operation: LongInt): PAth11kRxDescriptorOperations;')
    unit.append('')
    unit.append('implementation')
    unit.append('')
    unit.append('uses')
    unit.append('  Runtime.Memory;')
    unit.append('')
    for index, (name, result, family, member, kind, parts) in enumerate(found):
        _, args, pascal = signatures[member]
        header = ('function %s(%s): %s;' % (pascal_name(name), args, pascal) if pascal else
                  'procedure %s(%s);' % (pascal_name(name), args))
        unit.append(header)
        unit.append('begin')
        if kind in ('fieldbool', 'field', 'and', 'value'):
            offset, mask = numbers[index]
            width = parts[1] if kind in ('fieldbool', 'field') else parts[0]
            word = '%s(Descriptor + %d)^' % ('PWord' if width == '16' else 'PLongWord', offset)
            if kind == 'value':
                expression = word
            elif kind == 'and':
                expression = '(%s and $%X)' % (word, mask)
            else:
                expression = '((%s and $%X) shr %d)' % (word, mask, shift(mask))
            if pascal == 'Boolean':
                unit.append('  Result := %s <> 0;' % expression)
            else:
                unit.append('  Result := %s(%s);' % (pascal, expression))
        elif kind == 'pointer':
            unit.append('  Result := Descriptor + %d;' % numbers[index][0])
        elif kind == 'peerid':
            offset, mask = numbers[index]
            unit.append('  Result := Word((PLongWord(MpduInfo + %d)^ and $%X) shr %d);' % (offset, mask, shift(mask)))
        elif kind == 'mesh':
            offset, mask = numbers[index]
            unit.append('  PLongWord(TclCommand + %d)^ := PLongWord(TclCommand + %d)^ or ((LongWord(1) shl %d) and $%X);'
                        % (offset, offset, shift(mask), mask))
        elif kind == 'setlen':
            offset, mask = numbers[index]
            unit.append('  PLongWord(Descriptor + %d)^ := (PLongWord(Descriptor + %d)^ and not LongWord($%X)) or '
                        '((LongWord(Length) shl %d) and $%X);' % (offset, offset, mask, shift(mask), mask))
        elif kind == 'copy':
            for offset, size in copies[index]:
                unit.append('  MoveMemory(First + %d, Last + %d, %d);' % (offset, offset, size))
        unit.append('end;')
        unit.append('')
    unit.append('const')
    unit.append('  OperationTables: array[0..%d] of TAth11kRxDescriptorOperations = (' % (len(ops) - 1))
    rows = []
    by_name = {name: (name, result, family, member, kind, parts) for name, result, family, member, kind, parts in found}
    for op in ops:
        fields = []
        for member, _, _ in members:
            function = tables[op].get(member)
            if function is None or function not in by_name:
                fields.append('%s: nil' % camel(member))
            else:
                fields.append('%s: @%s' % (camel(member), pascal_name(function)))
        rows.append('    { %s } (%s)' % (op, ';\n      '.join(fields)))
    unit.append(',\n'.join(rows) + ');')
    unit.append('')
    unit.append('function Ath11kRxDescriptorOperations(Operation: LongInt): PAth11kRxDescriptorOperations;')
    unit.append('begin')
    unit.append('  if (Operation < 0) or (Operation > %d) then' % (len(ops) - 1))
    unit.append('    Exit(nil);')
    unit.append('  Result := @OperationTables[Operation];')
    unit.append('end;')
    unit.append('')
    unit.append('end.')
    generator.write(os.path.join(generator.ROOT, 'kernel', 'drivers', 'network', 'wireless',
                                 'QualcommWireless.RxDescriptors.pas'), unit)
    # The host test's include.
    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py (qualcomm_rx_descriptors.py): what',
           '  Linux 7.3.7\'s hw.c accessors, compiled on the host, read from pseudo-random descriptors',
           '  (the LCG x * 1103515245 + 12345, a byte from bits 16 to 23; the descriptor, a second one, an',
           '  MPDU info and a TCL command in that order); pointers as offsets, the copy, length store and',
           '  mesh enable as FNV-1a hashes of the result. Do not edit. }', '', 'const',
           '  RxDescriptorSeeds = %d;' % SEEDS,
           '  RxDescriptorSeedValues: array[0..%d] of LongWord = (%s);' % (
               SEEDS - 1, ', '.join(str(s * 7919 + 1) for s in range(SEEDS))), '', 'type',
           '  TRxDescriptorCase = record', '    Name: string;', '    Operation: Integer;', '    Member: Integer;',
           '    Kind: Integer;',
           '    Expected: array[0..%d] of LongWord;' % (SEEDS - 1), '  end;', '', 'const',
           '  RxDescriptorCases: array[0..%d] of TRxDescriptorCase = (' % (len(found) - 1)]
    kinds = {'fieldbool': 0, 'field': 0, 'and': 0, 'value': 0, 'pointer': 1, 'peerid': 2, 'mesh': 3, 'copy': 4,
             'setlen': 5}
    rows = []
    for index, (name, result, family, member, kind, parts) in enumerate(found):
        table = [i for i, op in enumerate(ops) if tables[op].get(member) == name]
        if not table:
            sys.exit('qualcomm_rx_descriptors: no operations table names %s' % name)
        rows.append("    (Name: '%s'; Operation: %d; Member: %d; Kind: %d; Expected: (%s))" % (
            name, table[0], [m for m, _, _ in members].index(member), kinds[kind],
            ', '.join(str(runs[(seed, index)]) for seed in range(SEEDS))))
    out.append(',\n'.join(rows) + ');')
    out.append('')
    out.append('{ Member Member of Operations on the four buffers, as the C side prints it. }')
    out.append('function CallRxDescriptorMember(Operations: PAth11kRxDescriptorOperations; Member: Integer;')
    out.append('  Descriptor, Second, MpduInfo, TclCommand: PByte; Length: Word): LongWord;')
    out.append('begin')
    out.append('  Result := 0;')
    out.append('  case Member of')
    for position, (member, result, kind) in enumerate(members):
        field = 'Operations^.%s' % camel(member)
        if kind == 'peerid':
            call = 'Result := %s(MpduInfo);' % field
        elif kind == 'mesh':
            call = '%s(TclCommand);' % field
        elif kind == 'copy':
            call = '%s(Second, Descriptor);' % field
        elif kind == 'setlen':
            call = '%s(Descriptor, Length);' % field
        elif kind == 'pointer':
            call = 'Result := LongWord(%s(Descriptor) - Descriptor);' % field
        elif PASCAL_TYPES[result] == 'Boolean':
            call = 'Result := Ord(%s(Descriptor));' % field
        else:
            call = 'Result := %s(Descriptor);' % field
        out.append('    %d: %s' % (position, call))
    out.append('  end;')
    out.append('end;')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommRxDescriptors.inc'), out)
