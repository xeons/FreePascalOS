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
Writes tools/WirelessTest/captures/intel-sample.bin: a synthetic capture
in the format of IntelWireless.Capture (what `wifi capture save` writes),
its RX descriptors laid out from WirelessTest.IntelLayouts.inc (the
offsets and flag values the C compiler gave for Linux's iwlwifi headers),
for the host test that replays a capture through the receive checks
(WirelessTest.IntelCapture). The packets:

  1. a beacon (group-addressed, no protection);
  2. a protected QoS data frame from the AP, decrypted (CCM, MIC OK): its
     26-byte header, the CCMP header, the 2 bytes of padding (MFLG2_PAD;
     the firmware puts them after the IV), 8 bytes of data;
  3. the same frame again with the Retry bit: a duplicate;
  4. the same frame with a bad CRC;
  5. a protected frame whose MIC failed;
  6. a TX response: one frame, TX_STATUS_SUCCESS, queue 5, SSN 1;
  7. a TX response: one frame, TX_STATUS_FAIL_SHORT_LIMIT, queue 5, SSN 2;
  8. a compressed block-ack notification for one TFD.

    make-intel-capture-sample.py
"""

import os
import re
import struct

HERE = os.path.dirname(os.path.abspath(__file__))


def layouts():
    values = {}
    with open(os.path.join(HERE, 'WirelessTest.IntelLayouts.inc')) as source:
        for name, value in re.findall(r'^\s*(Iwl\w+) = (-?\d+);', source.read(), re.M):
            values[name] = int(value)
    return values


L = layouts()
AP = bytes([0x02, 0x11, 0x22, 0x33, 0x44, 0x55])
US = bytes([0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
BROADCAST = b'\xff' * 6


def record(group, command, sequence, payload, uptime):
    return struct.pack('<HBBHHII', 16 + len(payload), group, command, sequence, len(payload), uptime, 0) + payload


def rx_mpdu(frame, status, mac_flags2=0):
    size = L['IwlSize_iwl_rx_mpdu_desc']
    descriptor = bytearray(size)
    struct.pack_into('<H', descriptor, L['IwlAt_iwl_rx_mpdu_desc_mpdu_len'], len(frame))
    descriptor[L['IwlAt_iwl_rx_mpdu_desc_mac_flags2']] = mac_flags2
    struct.pack_into('<I', descriptor, L['IwlAt_iwl_rx_mpdu_desc_status'], status)
    # No block-ack session: the invalid BAID.
    struct.pack_into('<I', descriptor, L['IwlAt_iwl_rx_mpdu_desc_reorder_data'],
                     L['IwlValue_IWL_RX_REORDER_DATA_INVALID_BAID'] << L['IwlValue_IWL_RX_MPDU_REORDER_BAID_SHIFT'])
    descriptor[L['IwlAt_iwl_rx_mpdu_desc_v3_energy_a']] = 45
    descriptor[L['IwlAt_iwl_rx_mpdu_desc_v3_channel']] = 6
    return bytes(descriptor) + frame


def qos_data(sequence, retry=False):
    flags = 0x02 | 0x40 | (0x08 if retry else 0)
    header = bytes([0x88, flags, 0, 0]) + US + AP + AP + struct.pack('<H', sequence << 4) + bytes([0, 0])
    pad = bytes(2)
    ccmp = bytes([0x05, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00])
    data = bytes([0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00, 0x08, 0x06])
    # iwl_mvm_create_skb: "The padding is inserted after the IV."
    return header + ccmp + pad + data


def main():
    ok = L['IwlValue_IWL_RX_MPDU_STATUS_CRC_OK'] | L['IwlValue_IWL_RX_MPDU_STATUS_OVERRUN_OK']
    decrypted = (ok | L['IwlValue_IWL_RX_MPDU_STATUS_SEC_CCM'] | L['IwlValue_IWL_RX_MPDU_STATUS_MIC_OK'] |
                 L['IwlValue_IWL_RX_MPDU_STATUS_DECRYPTED'])
    pad = L['IwlValue_IWL_RX_MPDU_MFLG2_PAD']
    beacon = bytes([0x80, 0, 0, 0]) + BROADCAST + AP + AP + struct.pack('<H', 7 << 4) + bytes(12) + \
        struct.pack('<HH', 100, 0x0411) + bytes([0, 4]) + b'Test'
    rx = L['IwlValue_REPLY_RX_MPDU_CMD']
    records = [
        record(0, rx, 0, rx_mpdu(beacon, ok), 1000),
        record(0, rx, 0, rx_mpdu(qos_data(100), decrypted, pad), 1001),
        record(0, rx, 0, rx_mpdu(qos_data(100, retry=True), decrypted, pad), 1002),
        record(0, rx, 0, rx_mpdu(qos_data(101), L['IwlValue_IWL_RX_MPDU_STATUS_OVERRUN_OK'], pad), 1003),
        record(0, rx, 0, rx_mpdu(qos_data(102), ok | L['IwlValue_IWL_RX_MPDU_STATUS_SEC_CCM'] |
                                 L['IwlValue_IWL_RX_MPDU_STATUS_DECRYPTED'], pad), 1004),
    ]
    for status, ssn, uptime in ((L['IwlValue_TX_STATUS_SUCCESS'], 1, 1005),
                                (L['IwlValue_TX_STATUS_FAIL_SHORT_LIMIT'], 2, 1006)):
        response = bytearray(L['IwlSize_iwl_tx_resp'] + 4)
        response[L['IwlAt_iwl_tx_resp_frame_count']] = 1
        struct.pack_into('<H', response, L['IwlAt_iwl_tx_resp_tx_queue'], 5)
        struct.pack_into('<H', response, L['IwlAt_iwl_tx_resp_status'], status)
        struct.pack_into('<I', response, L['IwlSize_iwl_tx_resp'], ssn)
        records.append(record(1, L['IwlValue_TX_CMD'], 0x0500 | ssn, bytes(response), uptime))
    ba = bytearray(L['IwlSize_iwl_compressed_ba_notif'] + L['IwlSize_iwl_compressed_ba_tfd'])
    struct.pack_into('<H', ba, L['IwlAt_iwl_compressed_ba_notif_tfd_cnt'], 1)
    tfd = L['IwlSize_iwl_compressed_ba_notif']
    struct.pack_into('<H', ba, tfd + L['IwlAt_iwl_compressed_ba_tfd_q_num'], 5)
    struct.pack_into('<H', ba, tfd + L['IwlAt_iwl_compressed_ba_tfd_tfd_index'], 9)
    records.append(record(0, L['IwlValue_BA_NOTIF'], 0, bytes(ba), 1007))
    output = os.path.join(HERE, 'captures', 'intel-sample.bin')
    with open(output, 'wb') as target:
        target.write(b'IWLCAP01' + struct.pack('<II', 1, len(records)))
        for item in records:
            target.write(item)
    print('wrote', output)


if __name__ == '__main__':
    main()
