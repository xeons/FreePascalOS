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
Writes tools/WirelessTest/WirelessTest.MediatekLayouts.inc: the sizes of
mt76's MCU messages and descriptors and the offsets of their fields, as
the C compiler lays them out from Linux's own sources
(drivers/net/wireless/mediatek/mt76). The host test
(WirelessTest.MediatekCommands) checks the driver's builders against
them.

    make-mt76-layouts.py [MT76_DIRECTORY]

mt76's headers pull in most of the kernel, so they are not included:
the structures are copied out of the sources' text instead - the named
ones from the headers, the anonymous requests from the functions that
build them (each compiled in a block of its own, as their nested tags
repeat) - and the few constants they use are read from the sources too.
The output holds numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser(
    '~/Downloads/sources/linux-wireless-drivers/linux-7.3.7/drivers/net/wireless/mediatek/mt76')

CONSTANTS = [('mt76_connac.h', 'MT76_CONNAC_SCAN_IE_LEN'),
             ('mt76_connac_mcu.h', 'MT76_CONNAC_SCAN_DONE_EVENT_MAX_CHANNEL_NUM'),
             ('mt76_connac_mcu.h', 'HT_MCS_MASK_NUM'),
             ('mt76_connac.h', 'MT_HW_TXP_MAX_MSDU_NUM'),
             ('mt76_connac.h', 'MT_HW_TXP_MAX_BUF_NUM'),
             ('mt76_connac_mcu.h', 'MT_SKU_POWER_LIMIT'),
             ('mt7921/mt7921.h', 'MT7921_EEPROM_BLOCK_SIZE')]

# Named structures: (file, struct, fields). Dependencies first.
NAMED = '''
mt76_connac_mcu.h mt76_connac2_mcu_txd: len pq_id cid pkt_type set_query seq uc_d2b0_rev ext_cid s2d_index ext_cid_ack
mt76_connac_mcu.h mt76_connac2_mcu_uni_txd: len cid pkt_type frag_n seq checksum s2d_index option
mt76_connac_mcu.h mt76_connac2_mcu_rxd: hdr.len hdr.pkt_type_id hdr.eid hdr.seq hdr.option hdr.ext_eid hdr.s2d_index tlv
mt76_connac_mcu.h sta_req_hdr: bss_idx wlan_idx_lo tlv_num is_tlv_append muar_idx wlan_idx_hi
mt76_connac_mcu.h wtbl_req_hdr: wlan_idx_lo operation tlv_num wlan_idx_hi
mt76_connac_mcu.h sta_rec_basic: tag len conn_type conn_state qos aid peer_addr extra_info
mt76_connac_mcu.h sta_rec_ht: ht_cap
mt76_connac_mcu.h sta_rec_vht: vht_cap vht_rx_mcs_map vht_tx_mcs_map rts_bw_sig
mt76_connac_mcu.h sta_rec_phy: basic_rate phy_type ampdu rts_policy rcpi
mt76_connac_mcu.h sta_rec_ra_info: legacy rx_mcs_bitmask
mt76_connac_mcu.h sta_rec_state: flags state vht_opmode action
mt76_connac_mcu.h sta_rec_he: he_cap t_frame_dur max_ampdu_exp bw_set device_class dcm_tx_mode dcm_tx_max_nss dcm_rx_mode dcm_rx_max_nss dcm_max_ru punc_pream_rx pkt_ext max_nss_mcs max_nss_mcs[1] max_nss_mcs[2]
mt76_connac_mcu.h sta_rec_he_v2: he_mac_cap he_phy_cap pkt_ext max_nss_mcs max_nss_mcs[1] max_nss_mcs[2]
mt76_connac_mcu.h sta_rec_he_6g_capa: capa
mt76_connac_mcu.h bss_info_uni_bss_color: enable bss_color
mt76_connac_mcu.h bss_info_uni_he: he_rts_thres he_pe_duration su_disable max_nss_mcs max_nss_mcs[1] max_nss_mcs[2]
mt76_connac_mcu.h sta_rec_ba: tid ba_type amsdu ba_en ssn winsize
mt76_connac_mcu.h wtbl_ba: tid ba_type sn ba_en ba_winsize peer_addr rst_ba_tid rst_ba_sel rst_ba_sb
mt76_connac_mcu.h wtbl_generic: peer_addr muar_idx skip_tx cf_ack qos mesh adm partial_aid baf_en aad_om
mt76_connac_mcu.h wtbl_rx: rcid rca1 rca2 rv
mt76_connac_mcu.h wtbl_hdr_trans: to_ds from_ds no_rx_trans
mt76_connac_mcu.h wtbl_ht: ht ldpc af mm
mt76_connac_mcu.h wtbl_vht: ldpc dyn_bw vht txop_ps
mt76_connac_mcu.h wtbl_smps: smps
mt76_connac_mcu.h mt76_connac_bss_basic_tlv: active omac_idx hw_bss_idx band_idx conn_type conn_state wmm_idx bssid bmc_tx_wlan_idx bcn_interval dtim_period phymode sta_idx nonht_basic_phy phymode_ext link_idx
mt76_connac_mcu.h mt76_connac_bss_qos_tlv: qos
mt76_connac_mcu.h sec_key: cipher_id cipher_len key_id key_len key
mt76_connac_mcu.h sta_rec_sec: add n_cipher key key[1]
mt76_connac_mcu.h mt76_connac_mcu_scan_ssid: ssid_len ssid
mt76_connac_mcu.h mt76_connac_mcu_scan_channel: band channel_num
mt76_connac_mcu.h mt76_connac_hw_scan_req: seq_num bss_idx scan_type ssid_type ssids_num probe_req_num scan_func version ssids probe_delay_time channel_dwell_time timeout_value channel_type channels_num channels ies_len ies ext_channels_num ext_ssids_num channel_min_dwell_time ext_channels ext_ssids bssid random_mac ssid_type_ext
mt76_connac_mcu.h mt76_connac_hw_scan_done: seq_num sparse_channel_num complete_channel_num beacon_scan_num sparse_channel_valid_num alpha2 channel_num
mt76_connac_mcu.h mt76_connac_config: id type resp_type data_size data
mt76_connac.h mt76_connac_txp_ptr: buf0 len0 len1 buf1
mt76_connac.h mt76_connac_hw_txp: msdu_id ptr ptr[0].buf0 ptr[0].len0
mt76_connac.h mt76_connac_tx_free: rx_byte_cnt ctrl txd
mt76_connac_mcu.h mt76_connac2_fw_trailer: chip_id eco_code n_region fw_ver build_date crc
mt76_connac_mcu.h mt76_connac2_fw_region: addr len feature_set type
mt76_connac_mcu.h mt76_connac_sku_tlv: channel pwr_limit
mt76_connac_mcu.h mt76_connac_tx_power_limit_tlv: ver len n_chan band last_msg alpha2 pad2
mt7921/mt7921.h mt7921_clc_rule: alpha2 type len data
mt7921/mt7921.h mt7921_clc: len idx ver nr_country type data
mt7921/mcu.h mt7921_clc_info_tlv: tag len chan_conf
mt7921/mcu.h mt7921_mcu_eeprom_info: addr valid data
mt76_connac_mcu.h mt76_connac_suspend_tlv: enable mdtim wow_suspend
mt76_connac_mcu.h mt76_connac_wow_ctrl_tlv: cmd trigger wakeup_hif
mt76_connac_mcu.h mt76_connac_wow_gpio_param_tlv: gpio_pin trigger_lvl gpio_interval
mt7921/mt7921.h mt7921_roc_grant_tlv: tag bss_idx tokenid status reqtype max_interval
'''

# Requests built inside functions: (file, function, variable, fields).
LOCAL = '''
mt76_connac_mcu.c mt76_connac_mcu_start_firmware req: option addr
mt76_connac_mcu.c mt76_connac_mcu_patch_sem_ctrl req: op
mt76_connac_mcu.c mt76_connac_mcu_init_download req: addr len mode
mt76_connac_mcu.c mt76_connac_mcu_set_channel_domain hdr: alpha2 bw_2g bw_5g bw_6g n_2ch n_5ch n_6ch
mt76_connac_mcu.c mt76_connac_mcu_set_channel_domain channel: hw_value flags
mt76_connac_mcu.c mt76_connac_mcu_set_mac_enable req_mac: enable band
mt76_connac_mcu.c mt76_connac_mcu_set_rts_thresh req: prot_idx band len_thresh pkt_thresh
mt76_connac_mcu.c mt76_connac_mcu_uni_add_dev dev_req: hdr.omac_idx hdr.band_idx tlv.tag tlv.len tlv.active tlv.link_idx tlv.omac_addr
mt76_connac_mcu.c mt76_connac_mcu_uni_add_dev basic_req: hdr.bss_idx basic
mt76_connac_mcu.c mt76_connac_mcu_uni_add_bss basic_req: hdr.bss_idx basic qos
mt76_connac_mcu.c mt76_connac_mcu_uni_add_bss he_req: hdr.bss_idx he he.he_pe_duration bss_color bss_color.enable bss_color.bss_color
mt76_connac_mcu.c mt76_connac_mcu_uni_set_chctx rlm_req: rlm rlm.control_channel rlm.center_chan rlm.bw rlm.tx_streams rlm.rx_streams rlm.short_st rlm.ht_op_info rlm.sco rlm.band
mt76_connac_mcu.c mt76_connac_mcu_cancel_hw_scan req: seq_num
mt76_connac_mcu.c mt76_connac_mcu_restart req: power_mode
mt7921/mcu.c mt7921_mcu_set_chan_info req: control_ch center_ch bw tx_streams_num rx_streams switch_reason band_idx center_ch2 cac_case channel_band outband_freq txpower_drop
mt7921/mcu.c __mt7921_mcu_set_clc req: ver len idx env acpi_conf cap alpha2 type env_6g mtcl_conf
mt76_connac_mcu.c mt76_connac_mcu_set_suspend_mode req: hdr.bss_idx suspend_tlv suspend_tlv.enable suspend_tlv.mdtim suspend_tlv.wow_suspend
mt76_connac_mcu.c mt76_connac_mcu_set_wow_ctrl req: hdr.bss_idx wow_ctrl_tlv wow_ctrl_tlv.cmd wow_ctrl_tlv.trigger wow_ctrl_tlv.wakeup_hif gpio_tlv gpio_tlv.gpio_pin
mt76_connac_mcu.c mt76_connac_mcu_set_hif_suspend req: hdr.hif_type hif_suspend hif_suspend.suspend
mt7921/mcu.c mt7921_mcu_uni_add_beacon_offload req: hdr.bss_idx beacon_tlv beacon_tlv.tim_ie_pos beacon_tlv.csa_ie_pos beacon_tlv.enable beacon_tlv.type beacon_tlv.pkt_len beacon_tlv.pkt
mt7921/mcu.c mt7921_mcu_set_roc req: roc roc.bss_idx roc.tokenid roc.control_channel roc.sco roc.band roc.bw roc.center_chan roc.bw_from_ap roc.center_chan_from_ap roc.reqtype roc.maxinterval roc.dbdcband
mt7921/mcu.c mt7921_mcu_abort_roc req: abort abort.bss_idx abort.tokenid abort.dbdcband
mt7921/mcu.c mt7921_mcu_uni_bss_ps ps_req: ps ps.ps_state
mt7921/mcu.c mt7921_mcu_uni_bss_bcnft bcnft_req: bcnft bcnft.bcn_interval bcnft.dtim_period
mt7921/mcu.c mt7921_mcu_set_bss_pm req: bss_idx dtim_period aid bcn_interval atim_window uapsd
mt7921/mcu.c mt7921_mcu_set_tx req: edca edca[1] bss_idx qos wmm_idx
mt7921/mcu.c mt7921_mcu_set_rxfilter data: mode fif bit_map bit_op
mt7921/mcu.c mt7921_mcu_set_eeprom req: buffer_mode format len
mt7921/mcu.c mt7921_mcu_fw_log_2_host data: ctrl_val
mt7921/mcu.c mt7921_mcu_radio_led_ctrl req: ctrlid
'''

PREAMBLE = r'''
#include <stdio.h>
#include <stddef.h>
typedef unsigned char u8;
typedef signed char s8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;
typedef u16 __le16;
typedef u32 __le32;
typedef u64 __le64;
typedef u32 __be32;
typedef u16 __be16;
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define BIT(n) (1u << (n))
#define ETH_ALEN 6
#define IEEE80211_MAX_SSID_LEN 32
#define IEEE80211_NUM_ACS 4
#define CMD_HE_MCS_BW_NUM 3
#define struct_group_tagged(TAG, NAME, ...) struct { __VA_ARGS__ } NAME
'''


def pascal_name(text):
    return re.sub(r'[^A-Za-z0-9]', '_', text).replace('__', '_').strip('_')


def read(base, name):
    with open(os.path.join(base, name)) as source:
        return source.read()


def constant(base, name, macro):
    match = re.search(r'#define\s+' + macro + r'\s+(\d+)', read(base, name))
    if not match:
        sys.exit('no %s in %s' % (macro, name))
    return '#define %s %s' % (macro, match.group(1))


def named_struct(text, name):
    match = re.search(r'struct ' + name + r' \{', text)
    if not match:
        sys.exit('no struct ' + name)
    depth, index = 0, match.end() - 1
    while True:
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                break
        index += 1
    end = text.index(';', index)
    return text[match.start():end + 1]


def local_struct(text, function, variable):
    start = re.search(r'\b' + function + r'\(', text)
    if not start:
        sys.exit('no function ' + function)
    body = text[start.end():]
    close = re.search(r'\}\s*(__packed\s*)?' + variable + r'\s*(=|;)', body)
    if not close:
        sys.exit('no %s in %s' % (variable, function))
    index, depth = close.start(), 0
    while True:
        if body[index] == '}':
            depth += 1
        elif body[index] == '{':
            depth -= 1
            if depth == 0:
                break
        index -= 1
    head = body.rfind('struct', 0, index)
    packed = ' __packed' if close.group(1) else ''
    return helper_structs(body[:head]) + 'typedef ' + body[head:close.start() + 1] + packed + ' T;'


def helper_structs(text):
    # Named structures the function defines on their own before the
    # request (mt7921_mcu_set_tx's struct edca).
    found = []
    for match in re.finditer(r'struct (\w+) \{', text):
        depth, index = 0, match.end() - 1
        while index < len(text):
            if text[index] == '{':
                depth += 1
            elif text[index] == '}':
                depth -= 1
                if depth == 0:
                    break
            index += 1
        tail = re.match(r'\}\s*(__packed)?\s*;', text[index:])
        if tail:
            found.append(text[match.start():index + tail.end()])
    return '\n'.join(found) + '\n'


def main():
    mt76 = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    if not os.path.isfile(os.path.join(mt76, 'mt76_connac_mcu.h')):
        sys.exit('no mt76 source at ' + mt76)
    program = [PREAMBLE]
    program += [constant(mt76, name, macro) for name, macro in CONSTANTS]
    body = ['int main(void) {']
    for line in filter(str.strip, NAMED.strip().splitlines()):
        head, fields = line.split(':', 1)
        name, struct = head.split()
        program.append(named_struct(read(mt76, name), struct))
        body.append('printf("  MtkSize_%s = %%zu;\\n", sizeof(struct %s));' % (pascal_name(struct), struct))
        for field in fields.split():
            body.append('printf("  MtkAt_%s_%s = %%zu;\\n", offsetof(struct %s, %s));' %
                        (pascal_name(struct), pascal_name(field), struct, field))
    for line in filter(str.strip, LOCAL.strip().splitlines()):
        head, fields = line.split(':', 1)
        name, function, variable = head.split()
        key = pascal_name(function + '_' + variable)
        body.append('{ ' + local_struct(read(mt76, name), function, variable))
        body.append('printf("  MtkSize_%s = %%zu;\\n", sizeof(T));' % key)
        for field in fields.split():
            body.append('printf("  MtkAt_%s_%s = %%zu;\\n", offsetof(T, %s));' % (key, pascal_name(field), field))
        body.append('}')
    body.append('return 0; }')
    with tempfile.TemporaryDirectory() as scratch:
        source = os.path.join(scratch, 'layouts.c')
        binary = os.path.join(scratch, 'layouts')
        with open(source, 'w') as output:
            output.write('\n'.join(program + body) + '\n')
        subprocess.run(['gcc', '-w', '-o', binary, source], check=True)
        values = subprocess.run([binary], check=True, capture_output=True, text=True).stdout
    target = os.path.join(HERE, 'WirelessTest.MediatekLayouts.inc')
    with open(target, 'w') as output:
        output.write('{ Generated by tools/WirelessTest/make-mt76-layouts.py from mt76\'s\n'
                     '  sources (Linux 7.3): the sizes of the MCU messages and descriptors and\n'
                     '  the offsets of their fields as the C compiler lays them out. Do not\n'
                     '  edit; run the script again. }\n')
        output.write('const\n')
        output.write(values)
    print('wrote', target)


if __name__ == '__main__':
    main()
