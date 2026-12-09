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
    for name in ['txrx.h', 'pci.h', 'core.h', 'fw.h']:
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

    path = os.path.join(HERE, 'WirelessTest.RealtekLayouts.inc')
    with open(path, 'w') as handle:
        handle.write('{ Generated by make-rtw89-layouts.py from rtw89\'s headers; do not edit. }\nconst\n')
        handle.write('\n'.join(out) + '\n')
    print('wrote', path)


if __name__ == '__main__':
    main()
