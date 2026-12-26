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
Writes tools/WirelessTest/WirelessTest.BroadcomLinux.inc: what Linux's
brcmfmac says about the wire and the chip, as the C compiler reads it
from Linux's own sources (drivers/net/wireless/broadcom/brcm80211): the
size of every structure of fwil_types.h, fweh.h, bcdc.c, sdio.h, sdio.c
and chipcommon.h with the offset of each of its fields, and the value of
every enumerator and numeric macro there and in chip.c, bcmsdh.c, fwil.h,
brcm_hw_ids.h, brcmu_wifi.h and mmc/sdio_ids.h. The host test
(WirelessTest.BroadcomAudit) checks the port's layouts and constants
against them.

    make-brcmfmac-layouts.py [LINUX_DIRECTORY]

Headers that pull in the whole kernel are not included: their
structures, enumerations and macros are copied out of the text. Every
name is tried; one the compiler refuses (a macro that is not a number)
is left out. The output holds numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-brcm/linux-7.3.7')
OUTPUT = os.path.join(HERE, 'WirelessTest.BroadcomLinux.inc')
STUBS = os.path.join(HERE, 'ath10k-stubs')
BRCM = 'drivers/net/wireless/broadcom/brcm80211'

# Headers the compiler reads as they are.
INCLUDED = ['include/chipcommon.h', 'brcmfmac/fwil_types.h']
# Files whose structures, enumerations and macros are copied out.
COPIED = ['include/brcm_hw_ids.h', 'include/brcmu_wifi.h', 'brcmfmac/fwil.h', 'brcmfmac/fweh.h',
          'brcmfmac/sdio.h', 'brcmfmac/sdio.c', 'brcmfmac/bcdc.c', 'brcmfmac/chip.c', 'brcmfmac/bcmsdh.c',
          'brcmfmac/fweh.c', 'brcmfmac/core.h', 'brcmfmac/feature.h', 'brcmfmac/common.c', 'include/defs.h',
          'include/brcmu_d11.h']
# Files only some numeric macros and structures are taken from (the rest
# needs the kernel): (file, macros, structures).
SELECTED = [
    ('brcmfmac/cfg80211.h', ['WL_ASSOC_INFO_MAX', 'WL_EXTRA_BUF_MAX', 'WL_ROAM_TRIGGER_LEVEL', 'WL_ROAM_DELTA',
                             'BRCMF_MAX_DEFAULT_KEYS', 'BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_ON',
                             'BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_OFF', 'DOT11_MGMT_HDR_LEN', 'WL_ESCAN_ACTION_START'],
     ['brcmf_cfg80211_assoc_ielen_le']),
    ('brcmfmac/cfg80211.c', ['BRCMF_SCAN_JOIN_ACTIVE_DWELL_TIME_MS', 'BRCMF_SCAN_JOIN_PASSIVE_DWELL_TIME_MS',
                             'BRCMF_SCAN_JOIN_PROBE_INTERVAL_MS'], []),
    ('brcmfmac/feature.c', ['BRCMF_FW_UNSUPPORTED', 'MAX_CAPS_BUFFER_SIZE'], []),
    ('brcmfmac/cyw/core.c', ['BRCMF_CYW_E_EXT_AUTH_REQ', 'BRCMF_CYW_E_EXT_AUTH_FRAME_RX', 'BRCMF_CYW_E_MGMT_FRAME_TXS',
                             'BRCMF_CYW_E_MGMT_FRAME_TXS_OC', 'BRCMF_CYW_E_LAST', 'MGMT_AUTH_FRAME_DWELL_TIME'], []),
    ('brcmfmac/cyw/fwil_types.h', ['EVENTMSGS_VER', 'BRCMF_EXTAUTH_START', 'BRCMF_EXTAUTH_ABORT', 'BRCMF_EXTAUTH_FAIL',
                                   'BRCMF_EXTAUTH_SUCCESS'],
     ['brcmf_auth_req_status_le', 'brcmf_mf_params_le', 'brcmf_eventmsgs_ext']),
]
# Enumerators made by macros the text search does not see.
ENUMERATED = ['BRCMF_FEAT_' + name for name in (
    'MBSS MCHAN PNO WOWL P2P RSDB TDLS SCAN_RANDOM_MAC WOWL_ND WOWL_GTK WOWL_ARP_ND MFP GSCAN FWSUP MONITOR '
    'MONITOR_FLAG MONITOR_FMT_RADIOTAP MONITOR_FMT_HW_RX_HDR DOT11H SAE FWAUTH DUMP_OBSS SCAN_V2 PMKID_V2 '
    'PMKID_V3 SAE_EXT LAST').split()] + ['BRCMF_FEAT_QUIRK_AUTO_AUTH', 'BRCMF_FEAT_QUIRK_NEED_MPC',
                                         'CYW_EVENTMSGS_SET_MASK']
# Structures of the copied files the port does not use and that need
# the kernel's types.
SKIPPED_STRUCTS = {'brcmf_sdio', 'brcmf_sdio_dev', 'brcmf_sdreg', 'brcmf_sdio_count', 'brcmf_console',
                   'brcmf_sdio_hdrinfo', 'brcmf_fweh_queue_item', 'brcmf_fweh_info', 'brcmf_bcdc',
                   'sdiod_drive_str', 'brcmf_core_priv', 'brcmf_chip_priv', 'brcmf_pub', 'brcmf_if',
                   'brcmf_fws_info', 'brcmf_fws_mac_descriptor', 'brcmf_fws_hanger', 'brcmf_fws_hanger_item',
                   'brcmf_fws_macdesc_table', 'brcmf_skbuff_cb', 'brcmf_fws_stats', 'brcmf_skb_reorder_data',
                   'brcmf_mp_device', 'brcmfmac_sdio_pd', 'brcmf_sdiod_freezer', 'brcmf_fweh_event_name',
                   'brcmf_rev_info', 'brcmf_ampdu_rx_reorder', 'brcmf_bus', 'brcmf_fws_mac_descriptor',
                   'brcmf_fws_credit_stats', 'brcmf_trap_info', 'sdpcm_shared', 'rte_log_le', 'rte_console',
                   'brcmf_fws_tlv_info', 'brcmf_fws_mac_desc', 'brcmf_cfg80211_vif'}
# The ieee80211.h values fwil_types.h needs.
IEEE80211_MACROS = ['IEEE80211_MAX_SSID_LEN', 'WLAN_PMKID_LEN', 'WLAN_PMK_LEN', 'WLAN_PMK_LEN_SUITE_B_192', 'WLAN_MAX_KEY_LEN']
# Fields inside nested structures: (struct, dotted paths).
NESTED = '''
brcmf_join_params: ssid_le.SSID_len ssid_le.SSID params_le.bssid params_le.chanspec_num params_le.chanspec_list
brcmf_ext_join_params_le: ssid_le.SSID_len ssid_le.SSID scan_le.scan_type scan_le.nprobes scan_le.active_time scan_le.passive_time scan_le.home_time assoc_le.bssid assoc_le.chanspec_num assoc_le.chanspec_list
brcmf_escan_params_le: params_le.ssid_le params_le.bssid params_le.bss_type params_le.scan_type params_le.nprobes params_le.active_time params_le.passive_time params_le.home_time params_le.channel_num params_le.channel_list
brcmf_event_msg_be: version flags event_type status reason auth_type datalen addr ifname ifidx bsscfgidx
brcmf_event: eth hdr msg
'''
NESTED_SIZES = [('brcmf_escan_params_le_params_le', 'sizeof(((struct brcmf_escan_params_le *)0)->params_le)'),
                ('brcmf_join_params_params_le', 'sizeof(((struct brcmf_join_params *)0)->params_le)')]

PRELUDE = '''#include <linux/types.h>
#include <linux/if_ether.h>
#include <stdio.h>
#include <stddef.h>
'''
# Definitions of the kernel's uapi headers, copied out: (file, macros,
# structures).
UAPI = [('include/uapi/linux/if.h', ['IFNAMSIZ'], []), ('include/uapi/linux/if_ether.h', ['ETH_FRAME_LEN', 'ETH_FCS_LEN', 'ETH_P_LINK_CTL'], ['ethhdr'])]


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    return re.sub(r'//[^\n]*', ' ', text)


def block(text, start):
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


def enumerators(body):
    inner = body[body.index('{') + 1:body.rindex('}')]
    inner = re.sub(r'^\s*#[^\n]*$', '', inner, flags=re.M)
    names = []
    for item in inner.split(','):
        item = item.strip()
        match = re.match(r'([A-Za-z_]\w*)', item)
        if match:
            names.append(match.group(1))
    return names


def members(body):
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
    names = []
    for field in fields:
        field = field.strip()
        if not field or field.startswith('#'):
            continue
        tail = field.split('}')[-1]
        if ':' in tail:
            continue
        tail = re.sub(r'__attribute__\s*\(\(.*?\)\)|__packed|__aligned\s*\(\w+\)|__counted_by(?:_le)?\s*\(\w+\)', '', tail)
        for part in tail.split(','):
            found = re.search(r'\**\s*([A-Za-z_]\w*)\s*(\[[^\]]*\])*\s*$', part.strip())
            if found and found.group(1) not in ('struct', 'union', 'enum'):
                names.append(found.group(1))
    return names


def items(text, copy):
    """Enumerators, macros and structures of a file; with copy, the C
    text that declares them as well."""
    text = strip_comments(text.replace('\\\n', ' '))
    names, macros, structs, declared = [], [], {}, []
    for match in re.finditer(r'^#define\s+([A-Za-z_]\w*)(\([^)]*\))?([ \t]+[^\n]*)?$', text, re.M):
        if copy:
            declared.append(match.group(0))
        if match.group(2) is None and match.group(3):
            macros.append(match.group(1))
    for match in re.finditer(r'^(?:typedef\s+)?enum\s+\w*\s*\{', text, re.M):
        body = block(text, match.start())
        if copy:
            declared.append(body)
        names += enumerators(body)
    # fweh.h's event list: BRCMF_ENUM_DEF(name, value) makes BRCMF_E_name.
    for match in re.finditer(r'\bBRCMF_(?:ABSTRACT_)?ENUM_DEF\((\w+),', text):
        if match.group(1) not in ('id', '_id'):
            names.append('BRCMF_E_' + match.group(1))
    for match in re.finditer(r'^struct\s+(\w+)\s*\{', text, re.M):
        if match.group(1) in SKIPPED_STRUCTS:
            continue
        body = block(text, match.start())
        if copy:
            declared.append(body)
        structs[match.group(1)] = members(body)
    return names, macros, structs, declared


def pascal_name(text):
    return re.sub(r'\W', '_', text)


def build_program(entries, extra):
    lines = [PRELUDE, extra, 'int main(void)\n{']
    for kind, name, expression in entries:
        lines.append('\tprintf("%%s %%s %%lld\\n", "%s", "%s", (long long)(%s));' % (kind, name, expression))
    lines.append('\treturn 0;\n}\n')
    return '\n'.join(lines)


def compile_dropping(include_directories, entries, extra, work):
    while True:
        program = build_program(entries, extra)
        path = os.path.join(work, 'layouts.c')
        with open(path, 'w') as handle:
            handle.write(program)
        first_line = program[:program.index('int main(void)')].count('\n') + 3
        arguments = ['gcc', '-w', '-I' + STUBS]
        for directory in include_directories:
            arguments.append('-I' + directory)
        result = subprocess.run(arguments + ['-o', os.path.join(work, 'layouts'), path], capture_output=True,
                                text=True)
        if result.returncode == 0:
            return entries
        bad = set()
        early = []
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
                elif ': error:' in text:
                    early.append(text)
        if not bad:
            sys.exit('make-brcmfmac-layouts: the declarations do not compile:\n' + '\n'.join(early[:20]) +
                     '\n' + result.stderr[:3000])
        entries = [entry for index, entry in enumerate(entries) if index not in bad]


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    brcm = os.path.join(linux, BRCM)
    entries = []
    seen = set()

    def add(kind, name, expression):
        key = (kind + '_' + pascal_name(name)).lower()
        if key in seen:
            return
        seen.add(key)
        entries.append((kind, pascal_name(name), expression))

    def take(names, macros, structs):
        for name in names + macros:
            add('BrcmValue', name, name)
        for struct, fields in structs.items():
            add('BrcmSize', struct, 'sizeof(struct %s)' % struct)
            for field in fields:
                add('BrcmAt', struct + '_' + field, 'offsetof(struct %s, %s)' % (struct, field))

    extra = []
    with open(os.path.join(linux, 'include/linux/ieee80211.h')) as handle:
        ieee = handle.read()
    for name in IEEE80211_MACROS:
        match = re.search(r'^#define\s+' + name + r'\s+(\d+)', ieee, re.M)
        extra.append('#define %s %s' % (name, match.group(1)))
    for name, macros, structs in UAPI:
        with open(os.path.join(linux, name)) as handle:
            text = strip_comments(handle.read())
        for macro in macros:
            match = re.search(r'^#define\s+' + macro + r'\s+(\S+)', text, re.M)
            extra.append('#define %s %s' % (macro, match.group(1)))
        take([], macros, {})
        for struct in structs:
            match = re.search(r'^struct\s+' + struct + r'\s*\{', text, re.M)
            extra.append(block(text, match.start()))
    # chipcommon.h's PAD and the fixed-endian types of the stand-ins.
    for header in INCLUDED:
        extra.append('#include "%s"' % os.path.join(brcm, header))
        with open(os.path.join(brcm, header)) as handle:
            names, macros, structs, _ = items(handle.read(), False)
        take(names, macros, structs)
    for name in COPIED:
        with open(os.path.join(brcm, name)) as handle:
            text = handle.read()
        names, macros, structs, declared = items(text, True)
        # A macro defined twice (the copied headers repeat some) keeps
        # the first definition.
        kept = []
        for item in declared:
            match = re.match(r'#define\s+(\w+)', item)
            if match:
                if match.group(1) in seen:
                    continue
                kept.append('#ifndef %s\n%s\n#endif' % (match.group(1), item))
            else:
                kept.append(item)
        extra += kept
        take(names, macros, structs)
    for name, macros, structs in SELECTED:
        with open(os.path.join(brcm, name)) as handle:
            text = strip_comments(handle.read().replace('\\\n', ' '))
        for macro in macros:
            match = re.search(r'^#define\s+' + macro + r'\s+([^\n]+)$', text, re.M)
            extra.append('#ifndef %s\n#define %s %s\n#endif' % (macro, macro, match.group(1).strip()))
        take([], macros, {})
        for struct in structs:
            match = re.search(r'^struct\s+' + struct + r'\s*\{', text, re.M)
            body = block(text, match.start())
            extra.append(body)
            take([], [], {struct: members(body)})
        if name.endswith('cyw/fwil_types.h'):
            match = re.search(r'^enum\s+brcmf_event_msgs_ext_command\s*\{', text, re.M)
            extra.append(block(text, match.start()))
    for name in ENUMERATED:
        add('BrcmValue', name, name)
    with open(os.path.join(linux, 'include/linux/mmc/sdio_ids.h')) as handle:
        names, macros, _, declared = items(handle.read(), True)
    extra += [item for item in declared if 'BROADCOM' in item or 'CYPRESS' in item]
    take([], [name for name in macros if 'BROADCOM' in name or 'CYPRESS' in name], {})

    for line in NESTED.strip().splitlines():
        struct, paths = line.split(':')
        for path in paths.split():
            add('BrcmAt', struct + '_' + path.replace('.', '_'), 'offsetof(struct %s, %s)' % (struct, path))
    for name, expression in NESTED_SIZES:
        add('BrcmSize', name, expression)

    with tempfile.TemporaryDirectory() as work:
        entries = compile_dropping([os.path.join(brcm, 'include'), os.path.join(brcm, 'brcmfmac')], entries,
                                   '\n'.join(extra), work)
        result = subprocess.run([os.path.join(work, 'layouts')], capture_output=True, text=True, check=True)
    lines = ['{ Generated by tools/WirelessTest/make-brcmfmac-layouts.py from Linux 7.3.7\'s brcmfmac',
             '  (drivers/net/wireless/broadcom/brcm80211): structure sizes (BrcmSize_), field offsets',
             '  (BrcmAt_struct_field), enumerators and numeric macros (BrcmValue_), as the C',
             '  compiler reads them. Do not edit; run the script again. }', 'const']
    for line in result.stdout.splitlines():
        kind, name, value = line.split(' ', 2)
        number = int(value)
        if number < 0:
            text = str(number)
        else:
            text = '$%X' % number if number > 9 else str(number)
        lines.append('  %s_%s = %s;' % (kind, name, text))
    with open(OUTPUT, 'w') as handle:
        handle.write('\n'.join(lines) + '\n')
    print('make-brcmfmac-layouts: %d values written to %s' % (len(result.stdout.splitlines()), OUTPUT))


main()
