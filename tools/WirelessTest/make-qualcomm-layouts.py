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
Writes tools/WirelessTest/WirelessTest.QualcommLayouts.inc: the sizes and
field offsets of the structures the MHI bus, QRTR, QMI and ath11k share
with the device, and the values of their constants, as the C compiler
lays them out from Linux's own source (drivers/bus/mhi, net/qrtr,
drivers/soc/qcom, drivers/net/wireless/ath/ath11k). The host test
(WirelessTest.Qualcomm) checks the driver's records and constants
against them, so nothing is taken from convention.

    make-qualcomm-layouts.py [LINUX_DIRECTORY]

LINUX_DIRECTORY defaults to ~/Downloads/sources/linux-ath11k/linux-7.3.7.
The structures and #defines are copied out of the headers (which need
the whole kernel to include) into one C file with a prelude of the
kernel's types; the output holds numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-ath11k/linux-7.3.7')

PRELUDE = r'''
#include <stddef.h>
#include <stdio.h>
#include <stdint.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64;
typedef u16 __le16; typedef u32 __le32; typedef u64 __le64; typedef u16 __be16; typedef u32 __be32;
typedef u64 dma_addr_t;
#include <stdbool.h>
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define GENMASK_ULL(h, l) GENMASK(h, l)
#define __bf_shf(x) (__builtin_ffsll(x) - 1)
#define FIELD_PREP(m, v) (((u64)(v) << __bf_shf(m)) & (m))
#define FIELD_GET(m, v) (((v) & (m)) >> __bf_shf(m))
#define cpu_to_le32(x) (x)
#define cpu_to_le64(x) (x)
#define le32_to_cpu(x) (x)
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define SZ_512K 0x80000
#define SZ_1K 0x400
#define SZ_4K 0x1000
#define ETH_ALEN 6
#define DECLARE_FLEX_ARRAY(t, n) t n[0]
#define __counted_by(x)
#define __struct_group(TAG, NAME, ATTRS, MEMBERS...) union { struct { MEMBERS } ATTRS; struct TAG { MEMBERS } ATTRS NAME; } ATTRS
'''

# (file, #define names, struct names, enum names)
EXTRACTS = [
    ('include/linux/dma-direction.h', [], [], ['dma_data_direction']),
    ('drivers/bus/mhi/common.h',
     ['MHIREGLEN', 'MHIVER', 'MHICFG', 'CHDBOFF', 'ERDBOFF', 'BHIOFF', 'BHIEOFF', 'DEBUGOFF', 'MHICTRL',
      'MHISTATUS', 'CCABAP_LOWER', 'CCABAP_HIGHER', 'ECABAP_LOWER', 'ECABAP_HIGHER', 'CRCBAP_LOWER',
      'CRCBAP_HIGHER', 'CRDB_LOWER', 'CRDB_HIGHER', 'MHICTRLBASE_LOWER', 'MHICTRLBASE_HIGHER',
      'MHICTRLLIMIT_LOWER', 'MHICTRLLIMIT_HIGHER', 'MHIDATABASE_LOWER', 'MHIDATABASE_HIGHER',
      'MHIDATALIMIT_LOWER', 'MHIDATALIMIT_HIGHER', 'BHI_BHIVERSION_MINOR', 'BHI_BHIVERSION_MAJOR',
      'BHI_IMGADDR_LOW', 'BHI_IMGADDR_HIGH', 'BHI_IMGSIZE', 'BHI_IMGTXDB', 'BHI_INTVEC', 'BHI_EXECENV',
      'BHI_STATUS', 'BHI_ERRCODE', 'BHI_ERRDBG1', 'BHI_ERRDBG2', 'BHI_ERRDBG3', 'BHI_SERIALNU',
      'BHI_SBLANTIROLLVER', 'BHI_NUMSEG', 'BHI_TXDB_SEQNUM_BMSK', 'BHI_STATUS_MASK', 'BHI_STATUS_ERROR',
      'BHI_STATUS_SUCCESS', 'BHI_STATUS_RESET', 'BHIE_MSMSOCID_OFFS', 'BHIE_TXVECADDR_LOW_OFFS',
      'BHIE_TXVECADDR_HIGH_OFFS', 'BHIE_TXVECSIZE_OFFS', 'BHIE_TXVECDB_OFFS', 'BHIE_TXVECSTATUS_OFFS',
      'BHIE_RXVECADDR_LOW_OFFS', 'BHIE_RXVECADDR_HIGH_OFFS', 'BHIE_RXVECSIZE_OFFS', 'BHIE_RXVECDB_OFFS',
      'BHIE_RXVECSTATUS_OFFS', 'BHIE_TXVECDB_SEQNUM_BMSK', 'BHIE_TXVECSTATUS_STATUS_BMSK',
      'BHIE_TXVECSTATUS_STATUS_SHFT', 'BHIE_TXVECSTATUS_STATUS_XFER_COMPL', 'BHIE_TXVECSTATUS_STATUS_ERROR',
      'MHICFG_NHWER_MASK', 'MHICFG_NER_MASK', 'MHICFG_NHWCH_MASK', 'MHICFG_NCH_MASK', 'MHICTRL_MHISTATE_MASK',
      'MHICTRL_RESET_MASK', 'MHISTATUS_MHISTATE_MASK', 'MHISTATUS_SYSERR_MASK', 'MHISTATUS_READY_MASK',
      'EV_CTX_INTMODC_MASK', 'EV_CTX_INTMODT_MASK', 'CHAN_CTX_CHSTATE_MASK', 'CHAN_CTX_BRSTMODE_MASK',
      'CHAN_CTX_POLLCFG_MASK', 'MHI_TRE_TYPE_TRANSFER',
      'MHI_TRE_CMD_START_DWORD1', 'MHI_TRE_CMD_RESET_DWORD1', 'MHI_TRE_CMD_STOP_DWORD1',
      'MHI_TRE_DATA_DWORD0', 'MHI_TRE_DATA_DWORD1'],
     ['mhi_event_ctxt', 'mhi_chan_ctxt', 'mhi_cmd_ctxt', 'mhi_ring_element'],
     ['mhi_pkt_type', 'mhi_ev_ccs', 'mhi_ch_state', 'mhi_cmd_type']),
    ('drivers/bus/mhi/host/internal.h',
     ['MHI_SOC_RESET_REQ_OFFSET', 'MHI_SOC_RESET_REQ', 'MHI_PM_DISABLE', 'MHI_PM_POR', 'MHI_PM_M0', 'MHI_PM_M2',
      'MHI_PM_M3_ENTER', 'MHI_PM_M3', 'MHI_PM_M3_EXIT', 'MHI_PM_FW_DL_ERR', 'MHI_PM_SYS_ERR_DETECT',
      'MHI_PM_SYS_ERR_PROCESS', 'MHI_PM_SYS_ERR_FAIL', 'MHI_PM_SHUTDOWN_PROCESS', 'MHI_PM_LD_ERR_FATAL_DETECT',
      'NR_OF_CMD_RINGS', 'CMD_EL_PER_RING', 'PRIMARY_CMD_RING', 'MHI_DEV_WAKE_DB', 'MHI_MAX_MTU'],
     ['bhi_vec_entry'],
     ['dev_st_transition', 'mhi_er_type']),
    ('include/linux/mhi.h', [], [],
     ['mhi_callback', 'mhi_ee_type', 'mhi_state', 'mhi_ch_type', 'mhi_er_data_type', 'mhi_db_brst_mode']),
    ('include/uapi/linux/qrtr.h', ['QRTR_NODE_BCAST', 'QRTR_PORT_CTRL'], ['qrtr_ctrl_pkt'], ['qrtr_pkt_type']),
    ('net/qrtr/af_qrtr.c',
     ['QRTR_PROTO_VER_1', 'QRTR_PROTO_VER_2', 'QRTR_MIN_EPH_SOCKET', 'QRTR_MAX_EPH_SOCKET', 'QRTR_PORT_CTRL_LEGACY',
      'QRTR_FLAGS_CONFIRM_RX', 'QRTR_TX_FLOW_HIGH', 'QRTR_TX_FLOW_LOW'],
     ['qrtr_hdr_v1', 'qrtr_hdr_v2'], []),
    ('net/qrtr/qrtr.h', ['QRTR_EP_NID_AUTO'], [], []),
    ('include/linux/mhi.h', [], ['mhi_channel_config', 'mhi_event_config', 'mhi_controller_config'], []),
]

# Whole definitions (tables) copied as they are: file, names.
TABLES = [
    ('drivers/net/wireless/ath/ath11k/mhi.c',
     ['ath11k_mhi_channels_qca6390', 'ath11k_mhi_events_qca6390', 'ath11k_mhi_config_qca6390',
      'ath11k_mhi_channels_qcn9074', 'ath11k_mhi_events_qcn9074', 'ath11k_mhi_config_qcn9074']),
]

MHI_CONFIGS = ['qca6390', 'qcn9074']

# Sizes and offsets: struct name, fields.
LAYOUTS = '''
mhi_event_ctxt: intmod ertype msivec rbase rlen rp wp
mhi_chan_ctxt: chcfg chtype erindex rbase rlen rp wp
mhi_cmd_ctxt: reserved0 reserved1 reserved2 rbase rlen rp wp
mhi_ring_element: ptr dword
bhi_vec_entry: dma_addr size
qrtr_hdr_v1: version type src_node_id src_port_id confirm_rx size dst_node_id dst_port_id
qrtr_hdr_v2: version type flags optlen size src_node_id src_port_id dst_node_id dst_port_id
qrtr_ctrl_pkt: cmd server.service server.instance server.node server.port client.node client.port
'''

# Values: Pascal name suffix = C expression.
VALUES = '''
MHI_TRE_CMD_START_DWORD1_20 = MHI_TRE_CMD_START_DWORD1(20)
MHI_TRE_CMD_RESET_DWORD1_21 = MHI_TRE_CMD_RESET_DWORD1(21)
MHI_TRE_CMD_STOP_DWORD1_127 = MHI_TRE_CMD_STOP_DWORD1(127)
MHI_TRE_DATA_DWORD0_8192 = MHI_TRE_DATA_DWORD0(8192)
MHI_TRE_DATA_DWORD1_EOT = MHI_TRE_DATA_DWORD1(0, 1, 0, 0)
MHI_TRE_DATA_DWORD1_ALL = MHI_TRE_DATA_DWORD1(1, 1, 1, 1)
'''

ENUM_ONLY_VALUES = []


def pascal_name(text):
    return re.sub(r'[^A-Za-z0-9]', '_', text).replace('__', '_').strip('_')


def define_block(text, name):
    match = re.search(r'^#define\s+%s\b(?:\\\n|.)*?(?<!\\)$' % re.escape(name), text, re.M)
    if not match:
        sys.exit('no #define %s' % name)
    return match.group(0)


def struct_block(text, name):
    match = re.search(r'^struct %s \{.*?^\}[^;]*;' % re.escape(name), text, re.M | re.S)
    if not match:
        sys.exit('no struct %s' % name)
    return match.group(0)


def enum_block(text, name):
    match = re.search(r'^enum %s \{(.*?)^\};' % re.escape(name), text, re.M | re.S)
    if not match:
        sys.exit('no enum %s' % name)
    return match.group(0), match.group(1)


def enum_members(body):
    body = re.sub(r'/\*.*?\*/', '', body, flags=re.S)
    body = re.sub(r'//.*', '', body)
    names = []
    for item in body.split(','):
        item = item.strip()
        if not item:
            continue
        names.append(item.split('=')[0].strip())
    return names


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    if not os.path.isdir(os.path.join(linux, 'drivers', 'bus', 'mhi')):
        sys.exit('no Linux source at ' + linux)
    program = [PRELUDE]
    values = []
    for name, defines, structs, enums in EXTRACTS:
        with open(os.path.join(linux, name)) as source:
            text = source.read()
        for define in defines:
            program.append(define_block(text, define))
            if not re.search(r'^#define\s+%s\(' % define, text, re.M):
                values.append((define, define))
        for enum in enums:
            block, body = enum_block(text, enum)
            program.append(block)
            for member in enum_members(body):
                values.append((member, member))
        for struct in structs:
            program.append(struct_block(text, struct))
    for name, tables in TABLES:
        with open(os.path.join(linux, name)) as source:
            text = source.read()
        for table in tables:
            match = re.search(r'^(?:static )?(?:const )?struct \w+ %s(?:\[\])? = \{.*?^\};' % table, text,
                              re.M | re.S)
            if not match:
                sys.exit('no table ' + table)
            program.append(match.group(0))
    for chip in MHI_CONFIGS:
        config = 'ath11k_mhi_config_' + chip
        for field in ['max_channels', 'timeout_ms', 'buf_len', 'num_channels', 'num_events']:
            values.append(('%s_%s' % (config, field), '%s.%s' % (config, field)))
        for index in range(2):
            for field in ['num', 'num_elements', 'event_ring', 'dir', 'type', 'ee_mask', 'pollcfg', 'doorbell',
                          'lpm_notify', 'offload_channel', 'doorbell_mode_switch', 'wake_capable']:
                values.append(('ath11k_mhi_channels_%s_%d_%s' % (chip, index, field),
                               '%s.ch_cfg[%d].%s' % (config, index, field)))
            for field in ['num_elements', 'irq_moderation_ms', 'irq', 'channel', 'mode', 'data_type',
                          'hardware_event', 'client_managed', 'offload_channel']:
                values.append(('ath11k_mhi_events_%s_%d_%s' % (chip, index, field),
                               '%s.event_cfg[%d].%s' % (config, index, field)))
    for line in filter(str.strip, VALUES.strip().splitlines()):
        name, expression = [part.strip() for part in line.split('=', 1)]
        values.append((name, expression))
    program.append('int main(void) {')
    for line in filter(str.strip, LAYOUTS.strip().splitlines()):
        struct, fields = line.split(':', 1)
        struct = struct.strip()
        program.append('printf("  QcomSize_%s = %%zu;\\n", sizeof(struct %s));' % (pascal_name(struct), struct))
        for field in fields.split():
            program.append('printf("  QcomAt_%s_%s = %%zu;\\n", offsetof(struct %s, %s));' % (
                pascal_name(struct), pascal_name(field), struct, field))
    for name, expression in values:
        program.append('printf("  QcomValue_%s = %%lld;\\n", (long long)(%s));' % (pascal_name(name), expression))
    program.append('return 0; }')
    with tempfile.TemporaryDirectory() as scratch:
        source = os.path.join(scratch, 'layouts.c')
        binary = os.path.join(scratch, 'layouts')
        with open(source, 'w') as output:
            output.write('\n'.join(program) + '\n')
        result = subprocess.run(['gcc', '-w', '-o', binary, source])
        if result.returncode:
            sys.exit('the extracted definitions did not compile (%s)' % source)
        output_text = subprocess.run([binary], check=True, capture_output=True, text=True).stdout
    target = os.path.join(HERE, 'WirelessTest.QualcommLayouts.inc')
    with open(target, 'w') as output:
        output.write('{ Generated by tools/WirelessTest/make-qualcomm-layouts.py from Linux 7.3.7\'s\n'
                     '  MHI, QRTR, QMI and ath11k sources: sizes, field offsets and constant values\n'
                     '  as the C compiler has them. Do not edit; run the script again. }\n')
        output.write('const\n')
        output.write(output_text)
    print('wrote', target)


if __name__ == '__main__':
    main()
