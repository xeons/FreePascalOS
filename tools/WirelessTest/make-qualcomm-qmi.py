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
Makes the QMI messages of a Qualcomm Wi-Fi driver from Linux's source:

- kernel/drivers/network/wireless/<UNIT>.pas: every message structure of
  the driver's qmi.h as a Pascal record laid out as C lays it out, the
  numeric #defines and enum members, and every element table of its
  qmi.c (struct qmi_elem_info, numbers as the C compiler has them);
- tools/WirelessTest/WirelessTest.<UNIT>.inc: for the host test, every
  record field's offset as gcc has it, and for every message table a
  structure filled by walking the table and the bytes Linux's own
  qmi_encdec.c makes of it (compiled here on the host), so the Pascal
  encoder and decoder are checked against Linux's, both ways.

    make-qualcomm-qmi.py DRIVER [LINUX_DIRECTORY]

DRIVER is ath11k or ath12k. LINUX_DIRECTORY defaults to
~/Downloads/sources/linux-ath11k/linux-7.3.7.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-ath11k/linux-7.3.7')

UNITS = {'ath11k': 'QualcommWireless.QmiMessages', 'ath12k': 'QualcommWireless7.QmiMessages'}
LICENCES = {
    'ath11k': 'Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.\n'
              '  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.',
    'ath12k': 'Copyright (c) 2018-2021 The Linux Foundation. All rights reserved.\n'
              '  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.',
}

PRELUDE = r'''
#include <stddef.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <stdbool.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64;
typedef u16 __le16; typedef u32 __le32; typedef u64 __le64; typedef long ssize_t_;
#define __packed __attribute__((packed))
#define U8_MAX 255
#define EINVAL 22
#define ETOOSMALL 525
#define EFAULT 14
#define ENOMEM 12
#define GFP_KERNEL 0
#define kzalloc(size, flags) calloc(1, size)
#define kfree free
#define ERR_PTR(e) ((void *)(long)(e))
#define pr_err(...) do { } while (0)
#define EXPORT_SYMBOL_GPL(x)
#define __cpu_to_le16(x) (x)
#define __cpu_to_le32(x) (x)
#define __cpu_to_le64(x) (x)
#define __le16_to_cpu(x) (x)
#define __le32_to_cpu(x) (x)
#define __le64_to_cpu(x) (x)
#define cpu_to_le16(x) (x)
#define BIT(n) (1UL << (n))
#define SZ_1K 1024
#define HZ 1000
'''

KEYWORDS = {'type': 'Kind', 'end': 'Final', 'file': 'FileValue', 'string': 'Text', 'set': 'SetValue',
            'label': 'LabelValue', 'object': 'ObjectValue', 'array': 'ArrayValue', 'in': 'InValue',
            'record': 'RecordValue', 'case': 'CaseValue', 'of': 'OfValue', 'mod': 'ModValue', 'div': 'DivValue'}

BASIC = {'u8': ('Byte', 1), 'u16': ('Word', 2), 'u32': ('LongWord', 4), 'u64': ('QWord', 8),
         's8': ('ShortInt', 1), 's16': ('SmallInt', 2), 's32': ('LongInt', 4), 's64': ('Int64', 8),
         '__le16': ('Word', 2), '__le32': ('LongWord', 4), '__le64': ('QWord', 8), 'char': ('Char', 1),
         'int': ('LongInt', 4), 'bool': ('Boolean', 1)}


def camel(text):
    return ''.join(part[:1].upper() + part[1:] for part in re.split(r'_+', text) if part)


def field_name(text):
    return KEYWORDS.get(text, camel(text))


def record_name(struct):
    return 'T' + camel(struct)


def table_name(name):
    return camel(re.sub(r'_ei$', '', name)) + 'Elements'


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def main():
    driver = sys.argv[1] if len(sys.argv) > 1 else 'ath11k'
    linux = sys.argv[2] if len(sys.argv) > 2 else DEFAULT
    unit = UNITS[driver]
    soc_qmi = open(os.path.join(linux, 'include/linux/soc/qcom/qmi.h')).read()
    encdec = open(os.path.join(linux, 'drivers/soc/qcom/qmi_encdec.c')).read()
    header = strip_comments(open(os.path.join(linux, 'drivers/net/wireless/ath', driver, 'qmi.h')).read())
    source = strip_comments(open(os.path.join(linux, 'drivers/net/wireless/ath', driver, 'qmi.c')).read())

    program = [PRELUDE]
    # qmi.h: the header, the element types, qmi_elem_info, the response.
    for pattern in [r'^struct qmi_header \{.*?^\} __packed;', r'^enum qmi_elem_type \{.*?^\};',
                    r'^enum qmi_array_type \{.*?^\};', r'^struct qmi_elem_info \{.*?^\};',
                    r'^struct qmi_response_type_v01 \{.*?^\};']:
        program.append(re.search(pattern, soc_qmi, re.M | re.S).group(0))
    program.append('\n'.join(re.findall(r'^#define QMI_(?:REQUEST|RESPONSE|INDICATION|COMMON_TLV_TYPE)\b.*$',
                                        soc_qmi, re.M)))
    start = encdec.index('#define QMI_ENCDEC_ENCODE_TLV')
    end = encdec.index('MODULE_DESCRIPTION')
    program.append(encdec[start:end])

    # The driver's qmi.h: defines with a number, enums, structures.
    defines = []
    for match in re.finditer(r'^#define\s+(\w+)\s+(.+)$', header, re.M):
        name, value = match.group(1), match.group(2).strip()
        if name.endswith('_H') or '"' in value or 'HZ' in value:
            continue
        defines.append(name)
        program.append('#define %s %s' % (name, value))
    enums = []
    for match in re.finditer(r'^enum (\w+) \{(.*?)^\};', header, re.M | re.S):
        if not re.match(r'qmi_|ath1\dk_qmi_(?:file|bdf)', match.group(1)):
            continue
        program.append(match.group(0))
        for item in match.group(2).split(','):
            item = item.strip()
            if item:
                enums.append(item.split('=')[0].strip())
    structs = []
    member = re.compile(r'^\s*(struct \w+|enum \w+|\w+)\s+(\w+)((?:\[[^\]]+\])*)\s*;\s*$')
    for match in re.finditer(r'^struct (\w+) \{(.*?)^\};', header, re.M | re.S):
        name = match.group(1)
        if not (name.startswith('qmi_') or name.startswith('qmi_wlfw')):
            continue
        fields = []
        for line in match.group(2).split(';'):
            line = ' '.join(line.split())
            if not line:
                continue
            found = member.match(line + ';')
            if not found:
                sys.exit('cannot read %s: %r' % (name, line))
            fields.append((found.group(1), found.group(2), bool(found.group(3))))
        structs.append((name, fields))
        program.append(match.group(0))

    # The driver's qmi.c: the element tables.
    tables = []
    for match in re.finditer(r'^static const struct qmi_elem_info (\w+)\[\] = \{.*?^\};', source, re.M | re.S):
        tables.append(match.group(1))
        program.append(match.group(0).replace('static const', 'const'))

    # The test's filler: walks a table as an encoder would, setting every
    # optional flag whose TLV type is not a multiple of 3, data lengths to
    # at most 3, values to a counter's bytes, strings to "s<n>".
    program.append(r'''
static unsigned counter = 1;
static void fill(const struct qmi_elem_info *ei, u8 *base, int level)
{
	u32 count = 0;
	while (ei->data_type != QMI_EOTI) {
		u8 *at = base + ei->offset;
		u32 n, i, k;
		if (ei->array_type == NO_ARRAY) n = 1;
		else if (ei->array_type == STATIC_ARRAY) n = ei->elem_len;
		else n = count;
		switch (ei->data_type) {
		case QMI_OPT_FLAG:
			if (level == 1 && ei->tlv_type % 3 == 0) {
				*at = 0;
				u8 t = ei->tlv_type;
				do { ei++; } while (ei->tlv_type == t);
				continue;
			}
			*at = 1;
			break;
		case QMI_DATA_LEN:
			count = ei[1].elem_len < 3 ? ei[1].elem_len : 3;
			*(u32 *)at = count;
			break;
		case QMI_STRUCT:
			for (i = 0; i < n; i++)
				fill(ei->ei_array, at + i * ei->elem_size, level + 1);
			break;
		case QMI_STRING:
			snprintf((char *)at, ei->elem_len < 8 ? ei->elem_len : 8, "s%u", counter++ % 1000);
			break;
		default:
			for (i = 0; i < n * ei->elem_size; i++)
				at[i] = (u8)(counter++ * 37 + 11);
			if (ei->data_type == QMI_SIGNED_4_BYTE_ENUM || ei->data_type == QMI_SIGNED_2_BYTE_ENUM)
				for (k = 0; k < n; k++)
					at[k * ei->elem_size + ei->elem_size - 1] &= 0x3f;
		}
		ei++;
	}
}
static void hex(const u8 *p, size_t n) { size_t i; for (i = 0; i < n; i++) printf("%02x", p[i]); }
''')
    program.append('struct table { const char *name; const struct qmi_elem_info *ei; };')
    program.append('static const struct table tables[] = {')
    program.append('{"qmi_response_type_v01_ei", qmi_response_type_v01_ei},')
    for name in tables:
        program.append('{"%s", %s},' % (name, name))
    program.append('{0, 0}};')
    program.append(r'''
static const char *name_of(const struct qmi_elem_info *ei)
{
	const struct table *t;
	if (!ei) return "nil";
	for (t = tables; t->name; t++) if (t->ei == ei) return t->name;
	return "?";
}
int main(void) {
	const struct table *t;
	for (t = tables; t->name; t++) {
		const struct qmi_elem_info *ei = t->ei;
		printf("TABLE %s\n", t->name);
		do {
			printf("ELEMENT %u %u %u %u %u %u %s\n", ei->data_type, ei->elem_len, ei->elem_size,
			       ei->array_type, ei->tlv_type, ei->offset, name_of(ei->ei_array));
		} while ((ei++)->data_type != QMI_EOTI);
	}''')
    for name, fields in structs:
        program.append('printf("STRUCT %s %%zu\\n", sizeof(struct %s));' % (name, name))
        for kind, field, array in fields:
            program.append('printf("FIELD %s %%zu %%zu\\n", offsetof(struct %s, %s), sizeof(((struct %s *)0)->%s));'
                           % (field, name, field, name, field))
    for name in defines + enums:
        program.append('printf("VALUE %s %%lld\\n", (long long)(%s));' % (name, name))
    # Samples: every message table (named *_msg_v01_ei, or *_req_v01_ei).
    program.append(r'''
	for (t = tables; t->name; t++) {
		static u8 structure[65536];
		size_t len = 65536, i;
		void *msg;
		if (!strstr(t->name, "msg"))
			continue;
		memset(structure, 0, sizeof(structure));
		counter = 1;
		fill(t->ei, structure, 1);
		msg = qmi_encode_message(QMI_REQUEST, 0x1234, &len, 7, t->ei, structure);
		if ((long)msg < 0 && (long)msg > -4096) { printf("SAMPLEFAIL %s %ld\n", t->name, (long)msg); continue; }
		printf("SAMPLE %s ", t->name);
		hex(msg, len);
		printf(" ");
		for (i = 0; i < sizeof(structure); i++)
			if (structure[i]) {
				size_t j = i;
				while (j < sizeof(structure) && (structure[j] || (j + 1 < sizeof(structure) && structure[j + 1])))
					j++;
				printf("%zu:", i); hex(structure + i, j - i); printf(",");
				i = j;
			}
		printf("\n");
		free(msg);
	}
	return 0;
}''')

    with tempfile.TemporaryDirectory() as scratch:
        c_file = os.path.join(scratch, 'qmi.c')
        binary = os.path.join(scratch, 'qmi')
        with open(c_file, 'w') as output:
            output.write('\n'.join(program) + '\n')
        if subprocess.run(['gcc', '-w', '-O0', '-o', binary, c_file]).returncode:
            keep = os.path.join(ROOT, 'build', 'qmi-generator.c')
            os.makedirs(os.path.dirname(keep), exist_ok=True)
            open(keep, 'w').write(open(c_file).read())
            sys.exit('the extracted QMI source did not compile (kept as %s)' % keep)
        lines = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()

    table_entries = {}
    struct_info = {}
    values = []
    samples = []
    current = None
    for line in lines:
        words = line.split(' ')
        if words[0] == 'TABLE':
            current = words[1]
            table_entries[current] = []
        elif words[0] == 'ELEMENT':
            table_entries[current].append(words[1:])
        elif words[0] == 'STRUCT':
            current = words[1]
            struct_info[current] = (int(words[2]), [])
        elif words[0] == 'FIELD':
            struct_info[current][1].append((words[1], int(words[2]), int(words[3])))
        elif words[0] == 'VALUE':
            values.append((words[1], int(words[2])))
        elif words[0] == 'SAMPLE':
            samples.append((words[1], words[2], words[3] if len(words) > 3 else ''))
        elif words[0] == 'SAMPLEFAIL':
            sys.exit('Linux refused to encode the sample of ' + words[1])

    out = []
    out.append('{\n  FreePascalOS\n  Copyright (C) 2026 Brandon Scott\n\n'
               '  This program is free software: you can redistribute it and/or modify\n'
               '  it under the terms of the GNU General Public License as published by\n'
               '  the Free Software Foundation, either version 3 of the License, or\n'
               '  (at your option) any later version.\n\n'
               '  This program is distributed in the hope that it will be useful,\n'
               '  but WITHOUT ANY WARRANTY; without even the implied warranty of\n'
               '  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the\n'
               '  GNU General Public License for more details.\n\n'
               '  You should have received a copy of the GNU General Public License\n'
               '  along with this program.  If not, see <https://www.gnu.org/licenses/>.\n\n'
               '  Generated from Linux 7.3.7\'s drivers/net/wireless/ath/%s/qmi.h and\n'
               '  qmi.c, licensed BSD-3-Clause-Clear:\n\n  %s\n\n'
               '  Redistribution and use in source and binary forms, with or without\n'
               '  modification, are permitted (subject to the limitations in the\n'
               '  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear\n'
               '  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY\'S PATENT\n'
               '  RIGHTS ARE GRANTED BY THIS LICENSE.\n}\n' % (driver, LICENCES[driver]))
    out.append('{\n  %s\'s QMI messages, made by tools/WirelessTest/make-qualcomm-qmi.py\n'
               '  from Linux\'s source: the message structures laid out as gcc lays them\n'
               '  out, the constants, and the element tables with the numbers the C\n'
               '  compiler has. Do not edit; run the script again.\n}\n' % driver)
    out.append('unit %s;\n\n{$mode objfpc}\n{$packrecords C}\n\ninterface\n\nuses\n  Qualcomm.QmiEncoding;\n' % unit)
    out.append('const')
    seen = set()
    for name, value in values:
        pascal = camel(name.lower())
        if pascal.lower() in seen:
            continue
        seen.add(pascal.lower())
        out.append('  %s = %d;' % (pascal, value))
    out.append('\ntype')
    for name, fields in structs:
        size, layout = struct_info[name]
        out.append('  %s = record' % record_name(name))
        for (kind, field, array), (_, offset, field_size) in zip(fields, layout):
            if kind.startswith('struct '):
                inner = kind.split()[1]
                if inner == 'qmi_response_type_v01':
                    pascal, element = 'TQmiResponseTypeV01', 4
                else:
                    pascal, element = record_name(inner), struct_info[inner][0]
            elif kind.startswith('enum '):
                pascal, element = 'LongInt', 4
            else:
                pascal, element = BASIC[kind]
            count = field_size // element
            if array or count != 1:
                out.append('    %s: array[0..%d] of %s;' % (field_name(field), count - 1, pascal))
            else:
                out.append('    %s: %s;' % (field_name(field), pascal))
        out.append('  end;')
        out.append('  P%s = ^%s;' % (record_name(name)[1:], record_name(name)))
    out.append('\nconst')
    for name in table_names_in_order(table_entries, tables):
        entries = table_entries[name]
        if name == 'qmi_response_type_v01_ei':
            continue
        out.append('  %s: array[0..%d] of TQmiElementInfo = (' % (table_name(name), len(entries) - 1))
        rows = []
        for data_type, elem_len, elem_size, array_type, tlv_type, offset, nested in entries:
            if nested == 'nil':
                reference = 'nil'
            elif nested == 'qmi_response_type_v01_ei':
                reference = '@QmiResponseTypeV01Elements[0]'
            else:
                reference = '@%s[0]' % table_name(nested)
            rows.append('    (DataType: %s; ElementLength: %s; ElementSize: %s; ArrayType: %s; TlvType: $%02X; '
                        'Offset: %s; Elements: %s)' % (data_type, elem_len, elem_size, array_type, int(tlv_type),
                                                       offset, reference))
        out.append(',\n'.join(rows) + ');')
    out.append('\nimplementation\n\nend.')
    target = os.path.join(ROOT, 'kernel', 'drivers', 'network', 'wireless', unit + '.pas')
    with open(target, 'w') as output:
        output.write('\n'.join(out) + '\n')
    print('wrote', target)

    test = ['{ Generated by tools/WirelessTest/make-qualcomm-qmi.py from Linux 7.3.7\'s %s\n'
            '  qmi.h and qmi.c and its qmi_encdec.c compiled on the host. Do not edit. }\n' % driver]
    test.append('procedure Check%sQmiLayouts;\nbegin' % camel(driver))
    for name, fields in structs:
        size, layout = struct_info[name]
        test.append("  Check(SizeOf(%s) = %d, '%s qmi: sizeof(struct %s)');" % (record_name(name), size, driver, name))
        for (kind, field, array), (_, offset, field_size) in zip(fields, layout):
            test.append("  Check(PtrUInt(@P%s(nil)^.%s) = %d, '%s qmi: %s.%s');" % (
                record_name(name)[1:], field_name(field), offset, driver, name, field))
    test.append('end;\n')
    test.append('type\n  T%sQmiSample = record\n    Name: string;\n    Elements: PQmiElementInfo;\n'
                '    Encoded: string;\n    Structure: string;\n  end;\n' % camel(driver))
    test.append('const\n  %sQmiSamples: array[0..%d] of T%sQmiSample = (' % (camel(driver), len(samples) - 1,
                                                                         camel(driver)))
    rows = []
    for name, encoded, structure in samples:
        if name == 'qmi_response_type_v01_ei':
            reference = '@QmiResponseTypeV01Elements[0]'
        else:
            reference = '@%s[0]' % table_name(name)
        rows.append("    (Name: '%s'; Elements: %s;\n      Encoded: %s;\n      Structure: %s)" % (
            name, reference, pascal_string(encoded), pascal_string(structure)))
    test.append(',\n'.join(rows) + ');')
    target = os.path.join(HERE, 'WirelessTest.%s.inc' % unit.replace('.', ''))
    with open(target, 'w') as output:
        output.write('\n'.join(test) + '\n')
    print('wrote', target)


def pascal_string(text):
    if not text:
        return "''"
    parts = [text[i:i + 200] for i in range(0, len(text), 200)]
    return ' +\n        '.join("'%s'" % part for part in parts)


def table_names_in_order(entries, tables):
    return ['qmi_response_type_v01_ei'] + tables


if __name__ == '__main__':
    main()
