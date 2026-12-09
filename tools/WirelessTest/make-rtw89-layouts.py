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
Writes tools/WirelessTest/WirelessTest.RealtekLayouts.inc: what rtw89's
own headers (drivers/net/wireless/realtek/rtw89/{txrx,pci,core,fw}.h)
say about the descriptors the Realtek driver builds and reads - the
structures' sizes (their __le16/__le32 members counted) and, for sample
values, the words the masks of txrx.h and fw.h make as
rtw89_build_txwd_body0..info4, rtw89_h2c_pkt_set_hdr and
rtw89_core_query_rxdesc use them. The host test
(WirelessTest.RealtekDescriptors) checks RealtekWireless.Descriptors
against these numbers.

    make-rtw89-layouts.py [RTW89_DIRECTORY]

RTW89_DIRECTORY defaults to the Linux source in ~/Downloads/sources
(linux-wireless-drivers/linux-7.3.7/drivers/net/wireless/realtek/rtw89).
The headers are only read; the output holds numbers only.
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser(
    '~/Downloads/sources/linux-wireless-drivers/linux-7.3.7/drivers/net/wireless/realtek/rtw89')


def load(directory):
    text = ''
    for name in ['txrx.h', 'pci.h', 'core.h', 'fw.h', 'cam.h']:
        with open(os.path.join(directory, name)) as handle:
            text += handle.read() + '\n'
    return text


def masks(text):
    found = {}
    for match in re.finditer(r'^#define\s+(\w+)\s+(GENMASK\((\d+),\s*(\d+)\)|BIT\((\d+)\))', text, re.M):
        if match.group(3) is not None:
            high, low = int(match.group(3)), int(match.group(4))
            found[match.group(1)] = ((1 << (high + 1)) - 1) & ~((1 << low) - 1)
        else:
            found[match.group(1)] = 1 << int(match.group(5))
    return found


def struct_size(text, name):
    match = re.search(r'struct %s \{(.*?)\} __packed;' % name, text, re.S)
    if not match:
        match = re.search(r'struct %s \{(.*?)\};' % name, text, re.S)
    body = match.group(1)
    size = 0
    for kind, count in re.findall(r'__le(16|32)\s+\w+(?:\[(\d+)\])?;', body):
        size += (int(kind) // 8) * (int(count) if count else 1)
    return size


def prep(mask, value):
    shift = (mask & -mask).bit_length() - 1
    return (value << shift) & mask


def cmac_field(text, name):
    match = re.search(r'static inline void SET_CMC_TBL_%s\(void \*table, u32 val\)\s*\{\s*'
                      r'le32p_replace_bits\(\(__le32 \*\)\(table\) \+ (\d+), val, (GENMASK\((\d+),\s*(\d+)\)|BIT\((\d+)\))'
                      % name, text)
    if match.group(3) is not None:
        high, low = int(match.group(3)), int(match.group(4))
        mask = ((1 << (high + 1)) - 1) & ~((1 << low) - 1)
    else:
        mask = 1 << int(match.group(5))
    return int(match.group(1)), mask


def commands(text, m, out):
    """Sample H2C words as fw.c/cam.c build them, and the CMAC table's
    fields, for RealtekWireless.CommandLayouts."""
    p = prep
    role = (p(m['RTW89_H2C_ROLE_MAINTAIN_W0_MACID'], 5) | p(m['RTW89_H2C_ROLE_MAINTAIN_W0_SELF_ROLE'], 0) |
            p(m['RTW89_H2C_ROLE_MAINTAIN_W0_UPD_MODE'], 3) | p(m['RTW89_H2C_ROLE_MAINTAIN_W0_WIFI_ROLE'], 1) |
            p(m['RTW89_H2C_ROLE_MAINTAIN_W0_BAND'], 0) | p(m['RTW89_H2C_ROLE_MAINTAIN_W0_PORT'], 2))
    out.append('  LinuxSampleRole = $%08X;' % role)
    join = (p(m['RTW89_H2C_JOININFO_W0_MACID'], 5) | p(m['RTW89_H2C_JOININFO_W0_OP'], 1) |
            p(m['RTW89_H2C_JOININFO_W0_BAND'], 0) | p(m['RTW89_H2C_JOININFO_W0_WMM'], 1) |
            p(m['RTW89_H2C_JOININFO_W0_TGR'], 1) | p(m['RTW89_H2C_JOININFO_W0_PORT_ID'], 2) |
            p(m['RTW89_H2C_JOININFO_W0_NET_TYPE'], 2) | p(m['RTW89_H2C_JOININFO_W0_WIFI_ROLE'], 1) |
            p(m['RTW89_H2C_JOININFO_W0_SELF_ROLE'], 0))
    out.append('  LinuxSampleJoin = $%08X;' % join)
    # The address CAM: index 3, valid, infrastructure, MAC ID 5, port 1,
    # BSSID CAM 2, AID 0x123, trigger, colour 9; own 00:11:22:33:44:55,
    # peer 66:77:88:99:aa:bb; security slot 0 (key 1, entry 4) and
    # slot 2 (key 2, entry 6).
    own = [0x00, 0x11, 0x22, 0x33, 0x44, 0x55]
    peer = [0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB]
    sma_hash = tma_hash = 0
    for i in range(6):
        sma_hash ^= own[i]
        tma_hash ^= peer[i]
    w = [0] * 15
    w[1] = p(m['ADDR_CAM_W1_IDX'], 3) | p(m['ADDR_CAM_W1_OFFSET'], 0) | p(m['ADDR_CAM_W1_LEN'], 0x40)
    w[2] = (p(m['ADDR_CAM_W2_VALID'], 1) | p(m['ADDR_CAM_W2_NET_TYPE'], 2) | p(m['ADDR_CAM_W2_SMA_HASH'], sma_hash) |
            p(m['ADDR_CAM_W2_TMA_HASH'], tma_hash))
    w[3] = p(m['ADDR_CAM_W3_BSSID_CAM_IDX'], 2)
    w[4] = own[0] | own[1] << 8 | own[2] << 16 | own[3] << 24
    w[5] = own[4] | own[5] << 8 | peer[0] << 16 | peer[1] << 24
    w[6] = peer[2] | peer[3] << 8 | peer[4] << 16 | peer[5] << 24
    w[8] = (p(m['ADDR_CAM_W8_PORT_INT'], 1) | p(m['ADDR_CAM_W8_TSF_SYNC'], 1) | p(m['ADDR_CAM_W8_TF_TRS'], 1) |
            p(m['ADDR_CAM_W8_MACID'], 5))
    w[9] = (p(m['ADDR_CAM_W9_AID12'], 0x123) | p(m['ADDR_CAM_W9_SEC_ENT0_KEYID'], 1) |
            p(m['ADDR_CAM_W9_SEC_ENT2_KEYID'], 2))
    w[10] = p(m['ADDR_CAM_W10_SEC_ENT_VALID'], 0x05) | p(m['ADDR_CAM_W10_SEC_ENT0'], 4) | p(m['ADDR_CAM_W10_SEC_ENT2'], 6)
    w[12] = p(m['ADDR_CAM_W12_BSSID_IDX'], 2) | p(m['ADDR_CAM_W12_BSSID_LEN'], 8)
    w[13] = (p(m['ADDR_CAM_W13_BSSID_VALID'], 1) | p(m['ADDR_CAM_W13_BSSID_MASK'], m['RTW89_BSSID_MATCH_ALL']) |
             p(m['ADDR_CAM_W13_BSSID_BSS_COLOR'], 9) | p(m['ADDR_CAM_W13_BSSID_BSSID0'], peer[0]) |
             p(m['ADDR_CAM_W13_BSSID_BSSID1'], peer[1]))
    w[14] = peer[2] | peer[3] << 8 | peer[4] << 16 | peer[5] << 24
    out.append('  LinuxSampleAddressCam: array[0..14] of LongWord = (%s);' % ', '.join('$%08X' % x for x in w))
    # The CMAC table's fields (word index, mask).
    names = ['TXPWR_MODE', 'NTX_PATH_EN', 'PATH_MAP_A', 'PATH_MAP_B', 'PATH_MAP_C', 'PATH_MAP_D', 'ANTSEL_A',
             'ANTSEL_B', 'ANTSEL_C', 'ANTSEL_D', 'MGQ_RPT_EN', 'DOPPLER_CTRL', 'TXPWR_TOLERENCE', 'DISRTSFB',
             'DISDATAFB', 'RTS_RTY_LOWEST_RATE', 'RTS_TXCNT_LMT_SEL', 'DATA_TXCNT_LMT_SEL', 'ULDL', 'MULTI_PORT_ID',
             'NOMINAL_PKT_PADDING', 'NOMINAL_PKT_PADDING40', 'NOMINAL_PKT_PADDING80', 'NOMINAL_PKT_PADDING160',
             'BSR_QUEUE_SIZE_FORMAT', 'DATA_DCM']
    fields = [cmac_field(text, n) for n in names]
    out.append('  LinuxCmacFieldCount = %d;' % len(fields))
    out.append('  LinuxCmacFields: array[0..%d, 0..1] of LongWord = (%s);' % (
        len(fields) - 1, ', '.join('(%d, $%X)' % f for f in fields)))
    # A scan channel: period 105, dwell 20, channel 52, band 1, 20 MHz,
    # notify 0x1F, 2 probes (3, 4), TX, pause data, DFS.
    w0 = (p(m['RTW89_H2C_CHINFO_W0_PERIOD'], 105) | p(m['RTW89_H2C_CHINFO_W0_DWELL'], 20) |
          p(m['RTW89_H2C_CHINFO_W0_CENTER_CH'], 52) | p(m['RTW89_H2C_CHINFO_W0_PRI_CH'], 52))
    w1 = (p(m['RTW89_H2C_CHINFO_W1_BW'], 0) | p(m['RTW89_H2C_CHINFO_W1_ACTION'], 0x1F) |
          p(m['RTW89_H2C_CHINFO_W1_NUM_PKT'], 2) | p(m['RTW89_H2C_CHINFO_W1_TX'], 1) |
          p(m['RTW89_H2C_CHINFO_W1_PAUSE_DATA'], 1) | p(m['RTW89_H2C_CHINFO_W1_BAND'], 1) |
          p(m['RTW89_H2C_CHINFO_W1_PKT_ID'], 0xFF) | p(m['RTW89_H2C_CHINFO_W1_DFS'], 1))
    w2 = p(m['RTW89_H2C_CHINFO_W2_PKT0'], 3) | p(m['RTW89_H2C_CHINFO_W2_PKT1'], 4) | 0xFFFF0000
    out.append('  LinuxSampleScanChannel: array[0..3] of LongWord = ($%08X, $%08X, $%08X, $FFFFFFFF);' % (w0, w1, w2))
    out.append('  LinuxScanChannelBytes = %d;' % struct_size(text, 'rtw89_h2c_chinfo_elem'))
    out.append('  LinuxScanOffloadBytes = %d;' % struct_size(text, 'rtw89_h2c_scanofld'))
    out.append('  LinuxAddressCamBytes = %d;' % struct_size(text, 'rtw89_h2c_addr_cam_v0'))
    # The scan offload: MAC ID 0, port 0, enabled, back to channel 36/20 on 5 GHz.
    s0 = (p(m['RTW89_H2C_SCANOFLD_W0_MACID'], 0) | p(m['RTW89_H2C_SCANOFLD_W0_PORT_ID'], 0) |
          p(m['RTW89_H2C_SCANOFLD_W0_OPERATION'], 1) | p(m['RTW89_H2C_SCANOFLD_W0_TARGET_CH_BAND'], 1))
    s1 = (p(m['RTW89_H2C_SCANOFLD_W1_NOTIFY_END'], 1) | p(m['RTW89_H2C_SCANOFLD_W1_TARGET_CH_MODE'], 1) |
          p(m['RTW89_H2C_SCANOFLD_W1_TARGET_CH_BW'], 0) | p(m['RTW89_H2C_SCANOFLD_W1_TARGET_PRI_CH'], 36) |
          p(m['RTW89_H2C_SCANOFLD_W1_TARGET_CENTRAL_CH'], 36))
    out.append('  LinuxSampleScanOffload0 = $%08X;' % s0)
    out.append('  LinuxSampleScanOffload1 = $%08X;' % s1)
    # Rate adaptation: HE|OFDM, 80 MHz, MAC ID 0, update all, SGI, LDPC,
    # STBC, 2 streams, mask 0xFFF000FFF0.
    ra = (p(m['RTW89_H2C_RA_W0_MODE'], 0x12) | p(m['RTW89_H2C_RA_W0_BW_CAP'], 2) | p(m['RTW89_H2C_RA_W0_MACID'], 0) |
          p(m['RTW89_H2C_RA_W0_UPD_ALL'], 1) | p(m['RTW89_H2C_RA_W0_SGI'], 1) | p(m['RTW89_H2C_RA_W0_LDPC'], 1) |
          p(m['RTW89_H2C_RA_W0_STBC'], 1) | p(m['RTW89_H2C_RA_W0_SS_NUM'], 1))
    out.append('  LinuxSampleRate = $%08X;' % ra)
    ba = (p(m['RTW89_H2C_BA_CAM_W0_VALID'], 1) | p(m['RTW89_H2C_BA_CAM_W0_INIT_REQ'], 1) |
          p(m['RTW89_H2C_BA_CAM_W0_ENTRY_IDX'], 1) | p(m['RTW89_H2C_BA_CAM_W0_TID'], 6) |
          p(m['RTW89_H2C_BA_CAM_W0_MACID'], 5) | p(m['RTW89_H2C_BA_CAM_W0_BMAP_SIZE'], 4) |
          p(m['RTW89_H2C_BA_CAM_W0_SSN'], 0x234))
    out.append('  LinuxSampleBaCam = $%08X;' % ba)
    # The scan report C2H's fields.
    out.append('  LinuxScanReportChannelMask = $%X;' % m['RTW89_C2H_SCANOFLD_W2_PRI_CH'])
    out.append('  LinuxScanReportReasonMask = $%X;' % m['RTW89_C2H_SCANOFLD_W2_RSN'])
    out.append('  LinuxScanReportBandMask = $%X;' % m['RTW89_C2H_SCANOFLD_W5_BAND'])


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    text = load(directory)
    m = masks(text)
    out = []
    sizes = {
        'TxwdBody': 'rtw89_txwd_body', 'TxwdBodyV1': 'rtw89_txwd_body_v1', 'TxwdInfo': 'rtw89_txwd_info',
        'TxBd': 'rtw89_pci_tx_bd_32', 'RxBd': 'rtw89_pci_rx_bd_32', 'WpInfo': 'rtw89_pci_tx_wp_info',
        'AddressInfo': 'rtw89_pci_tx_addr_info_32', 'RxdShort': 'rtw89_rxdesc_short', 'RxdLong': 'rtw89_rxdesc_long',
        'C2hHeader': 'rtw89_c2h_hdr',
    }
    for key, struct in sizes.items():
        out.append('  LinuxSize%s = %d;' % (key, struct_size(text, struct)))

    # The sample TX description of WirelessTest.RealtekDescriptors.
    t = dict(wp_offset=3, en_wd_info=1, ch_dma=8, hdr_llc_len=12, wd_page=1, fw_dl=0, hw_ssn_sel=2,
             hw_seq_mode=1, tid_indicate=1, qsel=0x12, pkt_size=1234, mac_id=5, seq=0x345, agg_en=1,
             use_rate=1, data_bw=2, gi_ltf=3, data_rate=0x1A5, dis_data_fb=1, port=2, ampdu_num=17,
             sec_type=4, sec_en=1, sec_cam_idx=9, report=1, is_bmc=0, sn=6)
    body0 = (prep(m['RTW89_TXWD_BODY0_WP_OFFSET'], t['wp_offset']) | prep(m['RTW89_TXWD_BODY0_WD_INFO_EN'], 1) |
             prep(m['RTW89_TXWD_BODY0_CHANNEL_DMA'], t['ch_dma']) |
             prep(m['RTW89_TXWD_BODY0_HDR_LLC_LEN'], t['hdr_llc_len']) |
             prep(m['RTW89_TXWD_BODY0_WD_PAGE'], 1) | prep(m['RTW89_TXWD_BODY0_FW_DL'], t['fw_dl']) |
             prep(m['RTW89_TXWD_BODY0_HW_SSN_SEL'], t['hw_ssn_sel']) |
             prep(m['RTW89_TXWD_BODY0_HW_SSN_MODE'], t['hw_seq_mode']))
    body2 = (prep(m['RTW89_TXWD_BODY2_TID_INDICATE'], 1) | prep(m['RTW89_TXWD_BODY2_QSEL'], t['qsel']) |
             prep(m['RTW89_TXWD_BODY2_TXPKT_SIZE'], t['pkt_size']) | prep(m['RTW89_TXWD_BODY2_MACID'], t['mac_id']))
    body3 = prep(m['RTW89_TXWD_BODY3_SW_SEQ'], t['seq']) | prep(m['RTW89_TXWD_BODY3_AGG_EN'], 1)
    info0 = (prep(m['RTW89_TXWD_INFO0_USE_RATE'], 1) | prep(m['RTW89_TXWD_INFO0_DATA_BW'], t['data_bw']) |
             prep(m['RTW89_TXWD_INFO0_GI_LTF'], t['gi_ltf']) | prep(m['RTW89_TXWD_INFO0_DATA_RATE'], t['data_rate']) |
             prep(m['RTW89_TXWD_INFO0_DISDATAFB'], 1) | prep(m['RTW89_TXWD_INFO0_MULTIPORT_ID'], t['port']))
    info1 = prep(m['RTW89_TXWD_INFO1_MAX_AGGNUM'], t['ampdu_num'])
    info2 = (prep(m['RTW89_TXWD_INFO2_SEC_TYPE'], t['sec_type']) | prep(m['RTW89_TXWD_INFO2_SEC_HW_ENC'], 1) |
             prep(m['RTW89_TXWD_INFO2_SEC_CAM_IDX'], t['sec_cam_idx']))
    info3 = prep(m['RTW89_TXWD_INFO3_SPE_RPT'], 1)
    info4 = (prep(m['RTW89_TXWD_INFO4_RTS_EN'], 1) | prep(m['RTW89_TXWD_INFO4_HW_RTS_EN'], 1) |
             prep(m['RTW89_TXWD_INFO4_SW_DEFINE'], t['sn']))
    for name, value in [('Body0', body0), ('Body2', body2), ('Body3', body3), ('Info0', info0), ('Info1', info1),
                        ('Info2', info2), ('Info3', info3), ('Info4', info4)]:
        out.append('  LinuxSample%s = $%08X;' % (name, value))

    # An H2C header: category 2, class 8, function 1, sequence 4,
    # 100 bytes of payload, receive and done acknowledgements.
    hdr0 = (prep(m['H2C_HDR_CAT'], 2) | prep(m['H2C_HDR_CLASS'], 8) | prep(m['H2C_HDR_FUNC'], 1) |
            prep(m['H2C_HDR_DEL_TYPE'], 0) | prep(m['H2C_HDR_H2C_SEQ'], 4))
    hdr1 = prep(m['H2C_HDR_TOTAL_LEN'], 108) | m['H2C_HDR_REC_ACK'] | m['H2C_HDR_DONE_ACK']
    out.append('  LinuxSampleH2c0 = $%08X;' % hdr0)
    out.append('  LinuxSampleH2c1 = $%08X;' % hdr1)

    # A long RX descriptor: a WiFi packet of 1500 bytes, driver info 2,
    # rate 0x1A5, GI/LTF 3, bandwidth 2, PPDU count 5, decrypted, A1
    # matched, frame type 2, MAC ID 7, address CAM 3 valid, security
    # CAM 11, security type 4.
    rx0 = (prep(m['AX_RXD_RPKT_LEN_MASK'], 1500) | prep(m['AX_RXD_RPKT_TYPE_MASK'], 0) |
           prep(m['AX_RXD_DRV_INFO_SIZE_MASK'], 2) | m['AX_RXD_LONG_RXD'] | m['AX_RXD_MAC_INFO_VLD'])
    rx1 = (prep(m['AX_RXD_RX_DATARATE_MASK'], 0x1A5) | prep(m['AX_RXD_RX_GI_LTF_MASK'], 3) |
           prep(m['AX_RXD_BW_MASK'], 2) | prep(m['AX_RXD_PPDU_CNT_MASK'], 5) | prep(m['AX_RXD_PPDU_TYPE_MASK'], 3))
    rx3 = m['AX_RXD_HW_DEC'] | m['AX_RXD_A1_MATCH'] | m['AX_RXD_AMPDU']
    rx4 = prep(m['AX_RXD_TYPE_MASK'], 2)
    rx5 = (prep(m['AX_RXD_MAC_ID_MASK'], 7) | prep(m['AX_RXD_ADDR_CAM_MASK'], 3) | m['AX_RXD_ADDR_CAM_VLD'] |
           prep(m['AX_RXD_SEC_CAM_IDX_MASK'], 11))
    rx7 = prep(m['AX_RXD_SEC_TYPE_MASK'], 4)
    for name, value in [('Rx0', rx0), ('Rx1', rx1), ('Rx3', rx3), ('Rx4', rx4), ('Rx5', rx5), ('Rx7', rx7)]:
        out.append('  LinuxSample%s = $%08X;' % (name, value))

    # A release report: sequence 33, status 1, queue 0x12, MAC ID 5.
    rpp = (prep(m['RTW89_PCI_RPP_SEQ'], 33) | prep(m['RTW89_PCI_RPP_TX_STATUS'], 1) |
           prep(m['RTW89_PCI_RPP_QSEL'], 0x12) | prep(m['RTW89_PCI_RPP_MACID'], 5))
    out.append('  LinuxSampleRpp = $%08X;' % rpp)

    commands(text, m, out)

    path = os.path.join(HERE, 'WirelessTest.RealtekLayouts.inc')
    with open(path, 'w') as handle:
        handle.write('{ Generated by make-rtw89-layouts.py from rtw89\'s headers; do not edit. }\nconst\n')
        handle.write('\n'.join(out) + '\n')
    print('wrote', path)


if __name__ == '__main__':
    main()
