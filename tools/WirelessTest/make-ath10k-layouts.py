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
Writes tools/WirelessTest/WirelessTest.AtherosLinux.inc: what Linux's
ath10k says about the wire and the chip, as the C compiler reads it from
Linux's own sources (drivers/net/wireless/ath/ath10k): the size of
every structure in the headers and the offset of each of its fields,
the value of every enumerator and numeric macro, the QCA6174 family's
register tables of hw.c (qca6174_regs, qca6174_values, qcax_ce_regs,
qca6174_clk) and pci.c's copy engine tables with
ath10k_pci_override_ce_config applied. The host test
(WirelessTest.AtherosAudit) checks the port's layouts and constants
against them, field by field.

    make-ath10k-layouts.py [ATH10K_DIRECTORY]

The headers are compiled with the stand-ins of ath10k-stubs/ for the
kernel's types. Every name is tried; one the compiler refuses (a macro
that is not a number, a bit field) is left out. The output holds
numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser(
    '~/Downloads/sources/linux/linux-7.3.7/drivers/net/wireless/ath/ath10k')
OUTPUT = os.path.join(HERE, 'WirelessTest.AtherosLinux.inc')
STUBS = os.path.join(HERE, 'ath10k-stubs')

HEADERS = ['htc.h', 'hw.h', 'targaddrs.h', 'rx_desc.h', 'wmi.h', 'wmi-tlv.h', 'htt.h', 'bmi.h', 'ce.h',
           'pci.h']

PRELUDE = '''#include <linux/types.h>
#include <stdio.h>
#define _CORE_H_
#define _HIF_H_
#define _DEBUG_H_
#define _AHB_H_
struct ath10k;
struct ath10k_hif_sg_item;
struct ath10k_ahb { int unused; };
#include "htc.h"
#include "hw.h"
#include "targaddrs.h"
struct ath10k { void *ce_priv; const struct ath10k_hw_regs *regs; const struct ath10k_hw_values *hw_values; u8 drv_priv[8]; };
#include "rx_desc.h"
#include "wmi.h"
#include "wmi-tlv.h"
#include "htt.h"
#include "bmi.h"
#include "ce.h"
#include "pci.h"
'''

# Enums and structures of core.h (which pulls in the whole kernel),
# copied out of its text.
CORE_ENUMS = ['ath10k_fw_features']
CORE_MACROS = ['ATH10K_SCAN_ID', 'ATH10K_MAX_NUM_PEER_IDS',
               'ATH10K_DEFAULT_NOISE_FLOOR', 'ATH10K_FLUSH_TIMEOUT_HZ', 'ATH10K_SMBIOS_BDF_EXT_TYPE',
               'ATH10K_SMBIOS_BDF_EXT_LENGTH', 'ATH10K_SMBIOS_BDF_EXT_OFFSET', 'ATH10K_SMBIOS_BDF_EXT_STR_LENGTH',
               'ATH10K_KEEPALIVE_MIN_IDLE', 'ATH10K_KEEPALIVE_MAX_IDLE', 'ATH10K_KEEPALIVE_MAX_UNRESPONSIVE']

# hw.c's and pci.c's tables, copied out of the sources.
HW_TABLES = ['qca6174_regs', 'qca6174_values', 'qcax_src_ring', 'qcax_dst_ring', 'qcax_dmax', 'qcax_ctrl1',
             'qcax_cmd_halt_status', 'qcax_cmd_halt', 'qcax_host_ie_cc', 'qcax_host_ie', 'qcax_wm_reg',
             'qcax_misc_reg', 'qcax_src_wm_low', 'qcax_src_wm_high', 'qcax_wm_src_ring', 'qcax_dst_wm_low',
             'qcax_dst_wm_high', 'qcax_wm_dst_ring', 'qcax_ce_regs', 'qca6174_clk']
# Fields inside nested and anonymous structures: (struct, dotted path).
NESTED = '''
bmi_cmd: read_mem.addr read_mem.len write_mem.addr write_mem.len write_mem.payload execute.addr execute.param set_app_start.addr read_soc_reg.addr write_soc_reg.addr write_soc_reg.value lz_start.addr lz_data.len lz_data.payload
htt_cmd: ver_req mgmt_tx.msdu_paddr mgmt_tx.desc_id mgmt_tx.len mgmt_tx.vdev_id mgmt_tx.hdr data_tx.flags0 data_tx.flags1 data_tx.len data_tx.id data_tx.frags_paddr data_tx.peerid data_tx.offchan_tx.peerid data_tx.offchan_tx.freq data_tx.prefetch rx_setup_32.hdr.num_rings rx_setup_32.rings aggr_conf.max_num_ampdu_subframes aggr_conf.max_num_amsdu_subframes
htt_resp: ver_resp.minor ver_resp.major data_tx_completion.flags data_tx_completion.num_msdus data_tx_completion.flags2 data_tx_completion.msdus rx_ind.hdr rx_ind.ppdu rx_ind.prefix rx_ind.mpdu_ranges rx_in_ord_ind.info rx_in_ord_ind.peer_id rx_in_ord_ind.vdev_id rx_in_ord_ind.msdu_count rx_in_ord_ind.msdu_descs32 peer_map.vdev_id peer_map.peer_id peer_map.addr peer_unmap.peer_id mgmt_tx_completion.desc_id mgmt_tx_completion.status rx_ind.hdr.info0 rx_ind.hdr.peer_id rx_ind.hdr.info1 rx_ind.prefix.fw_rx_desc_bytes rx_ind.hdr.num_mpdu_ranges
ath10k_htc_hdr: trailer_len seq_no pad_len
wmi_channel: flags mode reginfo0 min_power max_power reg_power reg_classid reginfo1 antenna_max max_tx_power
htt_rx_desc_v1: attention frag_info mpdu_start msdu_start msdu_end mpdu_end ppdu_start ppdu_end
'''
# Sizes of nested parts: (name, expression).
NESTED_SIZES = [('bmi_cmd_id', 'sizeof(((struct bmi_cmd *)0)->id)'),
                ('bmi_cmd_read_mem', 'sizeof(((struct bmi_cmd *)0)->read_mem)'),
                ('bmi_cmd_write_mem', 'sizeof(((struct bmi_cmd *)0)->write_mem)'),
                ('bmi_cmd_execute', 'sizeof(((struct bmi_cmd *)0)->execute)'),
                ('bmi_cmd_set_app_start', 'sizeof(((struct bmi_cmd *)0)->set_app_start)'),
                ('bmi_cmd_read_soc_reg', 'sizeof(((struct bmi_cmd *)0)->read_soc_reg)'),
                ('bmi_cmd_write_soc_reg', 'sizeof(((struct bmi_cmd *)0)->write_soc_reg)'),
                ('bmi_cmd_lz_start', 'sizeof(((struct bmi_cmd *)0)->lz_start)'),
                ('bmi_cmd_lz_data', 'sizeof(((struct bmi_cmd *)0)->lz_data)'),
                ('bmi_cmd_done', 'sizeof(((struct bmi_cmd *)0)->done)'),
                ('bmi_cmd_get_target_info', 'sizeof(((struct bmi_cmd *)0)->get_target_info)'),
                ('bmi_resp_get_target_info', 'sizeof(((union bmi_resp *)0)->get_target_info)'),
                ('bmi_resp_get_target_info_version', 'offsetof(union bmi_resp, get_target_info.version)'),
                ('bmi_resp_get_target_info_type', 'offsetof(union bmi_resp, get_target_info.type)'),
                ('bmi_resp_read_soc_reg', 'sizeof(((union bmi_resp *)0)->read_soc_reg)'),
                ('bmi_resp_execute', 'sizeof(((union bmi_resp *)0)->execute)')]
# Macros private to a .c file, copied out of it.
SOURCE_MACROS = [('pci.c', ['ATH10K_PCI_TARGET_WAIT', 'ATH10K_PCI_NUM_WARM_RESET_ATTEMPTS',
                            'ATH10K_PCI_RX_POST_RETRY_MS']),
                 ('wmi.c', ['ATH10K_WMI_BARRIER_ECHO_ID', 'ATH10K_WMI_BARRIER_TIMEOUT_HZ']),
                 ('wmi-tlv.c', ['WMI_TLV_ABI_VER_NS0', 'WMI_TLV_ABI_VER_NS1', 'WMI_TLV_ABI_VER_NS2',
                                'WMI_TLV_ABI_VER_NS3', 'WMI_TLV_ABI_VER0_MAJOR', 'WMI_TLV_ABI_VER0_MINOR',
                                'WMI_TLV_ABI_VER0', 'WMI_TLV_ABI_VER1'])]
# hw_params of these chips (core.c's ath10k_hw_params_list).
HW_PARAMS_STRINGS = ['name', 'fw.dir', 'fw.board', 'fw.eboard']
HW_PARAMS_NUMBERS = ['fw.board_size', 'fw.board_ext_size', 'fw.board_ext_data_addr']
STRING_MACROS = ['ATH10K_FIRMWARE_MAGIC', 'ATH10K_BOARD_MAGIC', 'ATH10K_FW_API6_FILE', 'ATH10K_FW_API5_FILE',
                 'ATH10K_FW_API4_FILE', 'ATH10K_FW_API3_FILE', 'ATH10K_FW_API2_FILE', 'ATH10K_BOARD_DATA_FILE',
                 'ATH10K_BOARD_API2_FILE', 'ATH10K_FW_DIR', 'QCA6174_HW_2_1_FW_DIR', 'QCA6174_HW_3_0_FW_DIR',
                 'QCA9377_HW_1_0_FW_DIR']
PCI_TABLES = ['pci_host_ce_config_wlan', 'pci_target_ce_config_wlan', 'pci_target_service_to_ce_map_wlan',
              'ath10k_pci_supp_chips']


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    return re.sub(r'//[^\n]*', ' ', text)


def block(text, start):
    """The text from start to the brace that closes the first one."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                end = text.index(';', index)
                return text[start:end + 1]
    raise ValueError('unclosed block')


def table(text, name):
    match = re.search(r'^(?:static )?const struct \w+ ' + name + r'\s*(\[[^\]]*\])?\s*=', text, re.M)
    if not match:
        raise ValueError('no table ' + name)
    return block(text, match.start())


def enum_block(text, name):
    match = re.search(r'^enum ' + name + r'\s*\{', text, re.M)
    if not match:
        raise ValueError('no enum ' + name)
    return block(text, match.start())


def enumerators(body):
    inner = body[body.index('{') + 1:body.rindex('}')]
    # Macros defined among the enumerators are read as macros.
    inner = re.sub(r'^\s*#[^\n]*$', '', inner, flags=re.M)
    names = []
    for item in inner.split(','):
        item = item.strip()
        if not item or item.startswith('#'):
            continue
        match = re.match(r'([A-Za-z_]\w*)', item)
        if match:
            names.append(match.group(1))
    return names


def header_items(text):
    """Enumerators, numeric-looking macros and structures with their
    top-level fields."""
    text = strip_comments(text)
    names = []
    for match in re.finditer(r'^\s*enum\s+\w*\s*\{', text, re.M):
        names += enumerators(block(text, match.start()))
    macros = []
    for match in re.finditer(r'^#define\s+([A-Za-z_]\w*)[ \t]+(\S[^\n]*)$', text, re.M):
        name, value = match.group(1), match.group(2)
        if '(' in name:
            continue
        macros.append(name)
    structs = {}
    for match in re.finditer(r'^struct\s+(\w+)\s*\{', text, re.M):
        body = block(text, match.start())
        inner = body[body.index('{') + 1:body.rindex('}')]
        fields = []
        depth = 0
        statement = ''
        for char in inner:
            if char == '{':
                depth += 1
            elif char == '}':
                depth -= 1
            if char == ';' and depth == 0:
                fields.append(statement)
                statement = ''
            else:
                statement += char
        members = []
        for field in fields:
            field = field.strip()
            if not field or field.startswith('#'):
                continue
            if ':' in field.split('}')[-1]:
                continue
            tail = field.split('}')[-1]
            tail = re.sub(r'__attribute__\s*\(\(.*?\)\)|__packed|__aligned\s*\(\w+\)|__counted_by\s*\(\w+\)', '',
                          tail)
            if 'DECLARE_FLEX_ARRAY' in field:
                found = re.search(r'DECLARE_FLEX_ARRAY\s*\(\s*[^,]+,\s*(\w+)\s*\)', field)
                if found:
                    members.append(found.group(1))
                continue
            for part in tail.split(','):
                found = re.search(r'\**\s*([A-Za-z_]\w*)\s*(\[[^\]]*\])*\s*$', part.strip())
                if found and found.group(1) not in ('struct', 'union', 'enum'):
                    members.append(found.group(1))
        structs[match.group(1)] = members
    return names, macros, structs


def pascal_name(text):
    return re.sub(r'\W', '_', text)


def build_program(entries, extra):
    lines = [PRELUDE, extra, 'int main(void)\n{']
    for kind, name, expression in entries:
        if kind == 'AthText':
            lines.append('\tprintf("%%s %%s %%s\\n", "%s", "%s", (const char *)(%s) ? (const char *)(%s) : "");'
                         % (kind, name, expression, expression))
            continue
        # Pointers (the tables' links to each other) are not numbers.
        lines.append('\tif (__builtin_classify_type(%s) != 5) printf("%%s %%s %%lld\\n", "%s", "%s", '
                     '(long long)(%s));' % (expression, kind, name, expression))
    lines.append('\treturn 0;\n}\n')
    return '\n'.join(lines)


def compile_dropping(source_directory, entries, extra, work):
    """Compiles the program, leaving out the lines the compiler refuses,
    until it builds."""
    while True:
        program = build_program(entries, extra)
        path = os.path.join(work, 'layouts.c')
        with open(path, 'w') as handle:
            handle.write(program)
        first_line = program[:program.index('int main(void)')].count('\n') + 3
        result = subprocess.run(['gcc', '-w', '-I' + STUBS, '-I' + source_directory, '-o',
                                 os.path.join(work, 'layouts'), path], capture_output=True, text=True)
        if result.returncode == 0:
            return entries
        bad = set()
        # An error, then the notes that say where in the program it was
        # (a macro's expansion).
        pending = False
        for text in result.stderr.splitlines():
            if ': error:' in text:
                pending = True
            match = re.search(r'layouts\.c:(\d+):\d+:', text)
            if pending and match:
                line = int(match.group(1))
                if line >= first_line:
                    bad.add(line - first_line)
                    pending = False
        if not bad:
            sys.exit('make-ath10k-layouts: the headers do not compile:\n' + result.stderr[:4000])
        entries = [entry for index, entry in enumerate(entries) if index not in bad]


def main():
    source_directory = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    entries = []
    seen = set()

    def add(kind, name, expression):
        key = (kind + '_' + pascal_name(name)).lower()
        if key in seen:
            return
        seen.add(key)
        entries.append((kind, pascal_name(name), expression))

    for header in HEADERS:
        with open(os.path.join(source_directory, header)) as handle:
            names, macros, structs = header_items(handle.read())
        for name in names:
            add('AthValue', name, name)
        for name in macros:
            add('AthValue', name, name)
        for struct, members in structs.items():
            add('AthSize', struct, 'sizeof(struct %s)' % struct)
            for member in members:
                add('AthAt', struct + '_' + member, 'offsetof(struct %s, %s)' % (struct, member))

    for line in NESTED.strip().splitlines():
        struct, paths = line.split(':')
        for path in paths.split():
            add('AthAt', struct + '_' + path.replace('.', '_'), 'offsetof(struct %s, %s)' % (struct, path))
    for name, expression in NESTED_SIZES:
        add('AthSize', name, expression)
    # The stand-in's HZ, to turn the _HZ timeouts into time.
    add('AthValue', 'HZ', 'HZ')

    with open(os.path.join(source_directory, 'core.h')) as handle:
        core = strip_comments(handle.read())
    extra = []
    for name in CORE_ENUMS:
        body = enum_block(core, name)
        extra.append(body)
        for item in enumerators(body):
            add('AthValue', item, item)
    for name in CORE_MACROS:
        match = re.search(r'^#define\s+' + name + r'\s+([^\n]*)$', core, re.M)
        if match:
            extra.append('#define %s %s' % (name, match.group(1)))
            add('AthValue', name, name)

    with open(os.path.join(source_directory, 'hw.c')) as handle:
        hw = strip_comments(handle.read())
    for name in HW_TABLES:
        extra.append(table(hw, name))
    with open(os.path.join(source_directory, 'pci.c')) as handle:
        pci = strip_comments(handle.read())
    for name in PCI_TABLES:
        text = table(pci, name).replace('static const', 'static')
        extra.append(re.sub(r'\.(send_cb|recv_cb)\s*=\s*\w+,', '', text))

    for file_name, names in SOURCE_MACROS:
        with open(os.path.join(source_directory, file_name)) as handle:
            text = handle.read().replace('\\\n', ' ')
        for name in names:
            match = re.search(r'^#define\s+' + name + r'\s+([^\n]*)$', text, re.M)
            if match:
                extra.append('#define %s %s' % (name, match.group(1)))
                add('AthValue', name, name)
    for name in STRING_MACROS:
        add('AthText', name, name)

    with open(os.path.join(source_directory, 'core.c')) as handle:
        core_c = strip_comments(handle.read())
    extra.append('''const struct ath10k_hw_ops qca988x_ops, qca6174_ops, qca6174_sdio_ops, qca99x0_ops, wcn3990_ops;
const struct ath10k_htt_rx_desc_ops qca988x_rx_desc_ops, qca99x0_rx_desc_ops, wcn3990_rx_desc_ops;''')
    extra.append(table(core_c, 'ath10k_hw_params_list'))

    with open(os.path.join(source_directory, 'hw.h')) as handle:
        _, _, hw_structs = header_items(handle.read())
    add('AthTable', 'ath10k_hw_params_list_count', 'ARRAY_SIZE(ath10k_hw_params_list)')
    for index in range(24):
        guard = '%d < ARRAY_SIZE(ath10k_hw_params_list)' % index
        entry = 'ath10k_hw_params_list[%d]' % index
        for field in hw_structs['ath10k_hw_params'] + HW_PARAMS_NUMBERS:
            if field in ('name', 'fw', 'hw_ops', 'hw_clk', 'rx_desc_ops', 'bus'):
                continue
            add('AthTable', 'ath10k_hw_params_list_%d_%s' % (index, field),
                '(%s ? %s.%s : -1)' % (guard, entry, field))
        add('AthTable', 'ath10k_hw_params_list_%d_bus' % index, '(%s ? (int)%s.bus : -1)' % (guard, entry))
        add('AthTable', 'ath10k_hw_params_list_%d_uses_qca6174_ops' % index,
            '(%s ? %s.hw_ops == &qca6174_ops : -1)' % (guard, entry))
        add('AthTable', 'ath10k_hw_params_list_%d_uses_qca6174_clk' % index,
            '(%s ? %s.hw_clk == qca6174_clk : -1)' % (guard, entry))
        for field in HW_PARAMS_STRINGS:
            add('AthText', 'ath10k_hw_params_list_%d_%s' % (index, field), '(%s ? %s.%s : "")' % (guard, entry, field))
    for field in hw_structs['ath10k_hw_regs']:
        add('AthReg', 'qca6174_regs_' + field, 'qca6174_regs.' + field)
    for field in hw_structs['ath10k_hw_values']:
        add('AthReg', 'qca6174_values_' + field, 'qca6174_values.' + field)
    for field in hw_structs['ath10k_hw_ce_regs']:
        add('AthReg', 'qcax_ce_regs_' + field, 'qcax_ce_regs.' + field)
    for pointer, struct in [('ctrl1_regs', 'ath10k_hw_ce_ctrl1'), ('cmd_halt', 'ath10k_hw_ce_cmd_halt'),
                            ('host_ie', 'ath10k_hw_ce_host_ie'), ('wm_regs', 'ath10k_hw_ce_host_wm_regs'),
                            ('misc_regs', 'ath10k_hw_ce_misc_regs'), ('upd', 'ath10k_hw_ce_ctrl1_upd')]:
        for field in hw_structs.get(struct, []):
            add('AthReg', 'qcax_ce_regs_%s_%s' % (pointer, field),
                '(qcax_ce_regs.%s ? qcax_ce_regs.%s->%s : -1)' % (pointer, pointer, field))
    for pointer in ['src_ring', 'dst_ring', 'dmax']:
        for field in hw_structs['ath10k_hw_ce_regs_addr_map']:
            add('AthReg', 'qcax_ce_regs_ctrl1_regs_%s_%s' % (pointer, field),
                'qcax_ce_regs.ctrl1_regs->%s->%s' % (pointer, field))
    for pointer in ['wm_srcr', 'wm_dstr']:
        for field in hw_structs['ath10k_hw_ce_dst_src_wm_regs']:
            add('AthReg', 'qcax_ce_regs_%s_%s' % (pointer, field),
                '(qcax_ce_regs.%s ? qcax_ce_regs.%s->%s : -1)' % (pointer, pointer, field))
        for mark in ['wm_low', 'wm_high']:
            for field in hw_structs['ath10k_hw_ce_regs_addr_map']:
                add('AthReg', 'qcax_ce_regs_%s_%s_%s' % (pointer, mark, field),
                    '(qcax_ce_regs.%s && qcax_ce_regs.%s->%s ? qcax_ce_regs.%s->%s->%s : -1)'
                    % (pointer, pointer, mark, pointer, mark, field))
    for index in range(8):
        for field in hw_structs['ath10k_hw_clk_params']:
            add('AthReg', 'qca6174_clk_%d_%s' % (index, field), 'qca6174_clk[%d].%s' % (index, field))

    # pci.c's tables after ath10k_pci_override_ce_config.
    extra.append('''static void override_ce_config(void)
{
	pci_host_ce_config_wlan[5].src_sz_max = 0;
	pci_host_ce_config_wlan[5].dest_nentries = 0;
	pci_target_ce_config_wlan[5].pipedir = __cpu_to_le32(PIPEDIR_OUT);
	pci_target_ce_config_wlan[5].nbytes_max = __cpu_to_le32(2048);
	pci_target_service_to_ce_map_wlan[15].pipenum = __cpu_to_le32(1);
}
static int overridden = (0);''')
    add('AthTable', 'pci_host_ce_config_wlan_count', 'ARRAY_SIZE(pci_host_ce_config_wlan)')
    for index in range(12):
        for field in ['flags', 'src_nentries', 'src_sz_max', 'dest_nentries']:
            add('AthTable', 'pci_host_ce_config_wlan_%d_%s' % (index, field),
                '(override_ce_config(), %d < ARRAY_SIZE(pci_host_ce_config_wlan) ? '
                'pci_host_ce_config_wlan[%d].%s : -1)' % (index, index, field))
    add('AthTable', 'pci_target_ce_config_wlan_count', 'ARRAY_SIZE(pci_target_ce_config_wlan)')
    for index in range(12):
        for field in ['pipenum', 'pipedir', 'nentries', 'nbytes_max', 'flags', 'reserved']:
            add('AthTable', 'pci_target_ce_config_wlan_%d_%s' % (index, field),
                '(override_ce_config(), %d < ARRAY_SIZE(pci_target_ce_config_wlan) ? '
                'pci_target_ce_config_wlan[%d].%s : -1)' % (index, index, field))
    add('AthTable', 'pci_target_service_to_ce_map_wlan_count', 'ARRAY_SIZE(pci_target_service_to_ce_map_wlan)')
    for index in range(24):
        for field in ['service_id', 'pipedir', 'pipenum']:
            add('AthTable', 'pci_target_service_to_ce_map_wlan_%d_%s' % (index, field),
                '(override_ce_config(), %d < ARRAY_SIZE(pci_target_service_to_ce_map_wlan) ? '
                'pci_target_service_to_ce_map_wlan[%d].%s : -1)' % (index, index, field))
    add('AthTable', 'ath10k_pci_supp_chips_count', 'ARRAY_SIZE(ath10k_pci_supp_chips)')
    for index in range(16):
        for field in ['dev_id', 'rev_id']:
            add('AthTable', 'ath10k_pci_supp_chips_%d_%s' % (index, field),
                '(%d < ARRAY_SIZE(ath10k_pci_supp_chips) ? ath10k_pci_supp_chips[%d].%s : -1)'
                % (index, index, field))

    with tempfile.TemporaryDirectory() as work:
        entries = compile_dropping(source_directory, entries, '\n'.join(extra), work)
        result = subprocess.run([os.path.join(work, 'layouts')], capture_output=True, text=True, check=True)
    lines = ['{ Generated by tools/WirelessTest/make-ath10k-layouts.py from Linux 7.3.7\'s ath10k',
             '  (drivers/net/wireless/ath/ath10k): structure sizes (AthSize_), field offsets',
             '  (AthAt_struct_field), enumerators and numeric macros (AthValue_), hw.c\'s',
             '  register tables (AthReg_) and pci.c\'s copy engine tables after',
             '  ath10k_pci_override_ce_config (AthTable_), as the C compiler reads them.',
             '  Do not edit; run the script again. }', 'const']
    for line in result.stdout.splitlines():
        kind, name, value = (line.split(' ', 2) + [''])[:3]
        if kind == 'AthText':
            lines.append("  %s_%s = '%s';" % (kind, name, value.replace("'", "''")))
            continue
        number = int(value)
        if number < 0:
            text = str(number)
        else:
            text = '$%X' % number if number > 9 else str(number)
        lines.append('  %s_%s = %s;' % (kind, name, text))
    with open(OUTPUT, 'w') as handle:
        handle.write('\n'.join(lines) + '\n')
    print('make-ath10k-layouts: %d values written to %s' % (len(result.stdout.splitlines()), OUTPUT))


main()
