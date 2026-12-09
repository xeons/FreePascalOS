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
Writes tools/WirelessTest/WirelessTest.RealtekPower.inc: the transmit
power words the Realtek driver must write for a few channels, computed
the way rtw89 computes them - the firmware file's TX power elements
chosen by RFE type (rtw89_fw_recognize_txpwr_from_elm), copied into the
by-rate and limit arrays (rtw89_fw_load_txpwr_byrate/lmt_*), then read
as rtw89_phy_set_txpwr_byrate/offset/limit/limit_ru_ax read them
(worldwide regulatory domain, no SAR, no antenna gain). The driver
looks the values up in the elements instead of copying them; the host
test (WirelessTest.RealtekPower) checks both agree.

    make-rtw89-power.py [LINUX_FIRMWARE_DIRECTORY]

The directory defaults to ~/Downloads/sources/linux-firmware; the file
read is rtw89/rtw8852b_fw-2.bin. The output holds numbers only.
"""

import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-firmware')


def elements(data):
    count = data[1]
    end = 0
    for i in range(count):
        entry = data[16 + 16 * i:32 + 16 * i]
        end = max(end, struct.unpack_from('<I', entry, 4)[0] + struct.unpack_from('<I', entry, 8)[0])
    offset = (end + 15) & ~15
    found = []
    while offset + 32 < len(data):
        ident, size = struct.unpack_from('<II', data, offset)
        if offset + size >= len(data):
            break
        aid = struct.unpack_from('<H', data, offset + 12)[0]
        found.append((ident, aid, data[offset + 24:offset + 32 + size]))
        offset = (offset + 32 + size + 15) & ~15
    return found


def choose(found, rfe):
    """rtw89_fw_recognize_txpwr_from_elm: per ID, RFE match, else RFE 0."""
    conf = {}
    for ident, aid, body in found:
        if ident < 9 or ident > 17 or aid != 0:
            continue
        current = conf.get(ident)
        if body[2] == rfe or (body[2] == 0 and (current is None or current[0] == 0)):
            conf[ident] = (body[2], body[3], struct.unpack_from('<I', body, 4)[0], body[8:])
    return conf


def entries(conf, size):
    rfe, ent_sz, num, content = conf
    for i in range(num):
        raw = content[i * ent_sz:(i + 1) * ent_sz]
        if len(raw) < size:
            raw = raw + bytes(size - len(raw))
        elif any(raw[size:]):
            continue
        yield raw[:size]


def s8(v):
    return v - 256 if v >= 128 else v


def load_byrate(conf):
    # byr[band][bw] = {'cck': [4], 'ofdm': [8], 'mcs': [ofdma][nss][16], 'hedcm': [ofdma][2][4], 'offset': [8]}
    byr = {}
    for raw in entries(conf, 11):
        band, nss, rs, shf, length = raw[0], raw[1], raw[2], raw[3], raw[4]
        data = struct.unpack_from('<I', raw, 5)[0]
        bw, ofdma = raw[9], raw[10]
        if band >= 3 or bw >= 4:
            continue
        limits = {0: 4, 1: 8, 2: 16, 3: 4, 4: 8}
        if rs not in limits or shf + length > limits[rs]:
            continue
        if rs == 2 and (nss >= 4 or ofdma >= 2):
            continue
        if rs == 3 and (nss >= 2 or ofdma >= 2):
            continue
        head = byr.setdefault((band, bw), {})
        for i in range(length):
            idx = shf + i
            if rs in (0, 1, 4):
                key = (rs, 0, 0, idx)
            else:
                key = (rs, ofdma, nss, idx)
            head[key] = s8((data >> (8 * i)) & 0xff)
    return byr


def read_byrate(byr, band, rs, nss, idx):
    if rs == 0:
        band = 0
    head = byr.get((band, 0), {})
    if rs in (0, 1, 4):
        v = head.get((rs, 0, 0, idx), 0)
    else:
        v = head.get((rs, 0, nss, idx), 0)
    return v >> 1


def load_limit(conf, ru):
    table = {}
    size = 5 if ru else 7
    for raw in entries(conf, size):
        table[tuple(raw[:size - 1])] = s8(raw[size - 1])
    return table


def channel_index(ch):
    if 1 <= ch <= 14:
        return ch - 1
    if 36 <= ch <= 64:
        return (ch - 36) // 2
    if 100 <= ch <= 144:
        return (ch - 100) // 2 + 15
    if 149 <= ch <= 177:
        return (ch - 149) // 2 + 38
    return 0


def read_limit(lmt, bw, ntx, rs, bf, ch):
    idx = channel_index(ch)
    v = lmt.get((bw, ntx, rs, bf, 0, idx), 0)
    return min(v >> 1, 63)


def read_limit_ru(lmt, ru, ntx, ch):
    idx = channel_index(ch)
    v = lmt.get((ru, ntx, 0, idx), 0)
    return min(v >> 1, 63)


def pack(values):
    words = []
    for i in range(0, len(values), 4):
        w = 0
        for j in range(4):
            w |= (values[i + j] & 0xff) << (8 * j)
        words.append(w)
    return words


def byrate_words(byr, band):
    values = []
    sections = [(0, 4, 1), (1, 8, 1), (2, 12, 4), (3, 4, 2)]
    for nss in range(2):
        for rs, n, nss_num in sections:
            if nss >= nss_num:
                continue
            for idx in range(n):
                values.append(read_byrate(byr, band, rs, nss, idx))
    return pack(values)


def offset_word(byr, band):
    w = 0
    for i in range(5):
        w |= (read_byrate(byr, band, 4, 0, i) & 0xf) << (4 * i)
    return w


def limit_words(lmt, bw, ch, pri, ntx):
    b = [0] * 40

    def fill(off, w, rs, c):
        for bf in range(2):
            b[off + bf] = read_limit(lmt, w, ntx, rs, bf, c)

    def fill_min(off, lo, hi):
        for bf in range(2):
            b[off + bf] = min(read_limit(lmt, 1, ntx, 2, bf, lo), read_limit(lmt, 1, ntx, 2, bf, hi))

    if bw == 0:
        fill(0, 0, 0, ch)
        fill(2, 1, 0, ch)
        fill(4, 0, 1, ch)
        fill(6, 0, 2, ch)
    elif bw == 1:
        fill(0, 0, 0, ch - 2)
        fill(2, 1, 0, ch)
        fill(4, 0, 1, pri)
        fill(6, 0, 2, ch - 2)
        fill(8, 0, 2, ch + 2)
        fill(22, 1, 2, ch)
    elif bw == 2:
        fill(4, 0, 1, pri)
        fill(6, 0, 2, ch - 6)
        fill(8, 0, 2, ch - 2)
        fill(10, 0, 2, ch + 2)
        fill(12, 0, 2, ch + 6)
        fill(22, 1, 2, ch - 4)
        fill(24, 1, 2, ch + 4)
        fill(30, 2, 2, ch)
        fill_min(36, ch - 4, ch + 4)
    return pack(b)


def limit_ru_words(lmt, bw, ch, ntx):
    b = [0] * 24
    offsets = {0: [0], 1: [-2, 2], 2: [-6, -2, 2, 6]}[bw]
    for ru in range(3):
        for i, o in enumerate(offsets):
            b[ru * 8 + i] = read_limit_ru(lmt, ru, ntx, ch + o)
    return pack(b)


def tx_shape(conf, band, rs):
    if conf is None:
        return 0
    value = 0
    for raw in entries(conf, 5):
        if raw[0] == band and raw[1] == rs and raw[2] == 0 and raw[4] == 0:
            value = raw[3]
    return value


def txpwr_ref(ref, dec):
    pwr = ((ref << 1) + (0x27 << 3) - dec) & 0xffff
    bb = pwr & 7
    rf = (pwr >> 3) & 0x3f
    rf = min(max(rf, 15), 63)
    cw = (rf << 3) | bb
    tssi = (0x12c + (ref << 1) - (16 << 3) - dec) & 0xffffffff
    return ((tssi & 0x1ff) << 18) | ((cw & 0x1ff) << 9) | (ref & 0x1ff)


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    with open(os.path.join(folder, 'rtw89', 'rtw8852b_fw-2.bin'), 'rb') as handle:
        data = handle.read()
    found = elements(data)
    out = []
    # (name, band, bw, center, primary)
    channels = [('Ch6', 0, 0, 6, 6), ('Ch38', 1, 1, 38, 36), ('Ch42', 1, 2, 42, 44), ('Ch149', 1, 0, 149, 149)]
    for rfe in (1, 11):
        conf = choose(found, rfe)
        byr = load_byrate(conf[9])
        prefix = 'Rfe%d' % rfe
        for band, name in ((0, '2Ghz'), (1, '5Ghz')):
            words = byrate_words(byr, band)
            out.append('  %sByRate%s: array[0..%d] of LongWord = (%s);' % (
                prefix, name, len(words) - 1, ', '.join('$%08X' % w for w in words)))
            out.append('  %sOffset%s = $%05X;' % (prefix, name, offset_word(byr, band)))
        for name, band, bw, ch, pri in channels:
            lmt = load_limit(conf[10 + band], False)
            lmt_ru = load_limit(conf[13 + band], True)
            for ntx in range(2):
                words = limit_words(lmt, bw, ch, pri, ntx)
                out.append('  %sLimit%sTx%d: array[0..9] of LongWord = (%s);' % (
                    prefix, name, ntx, ', '.join('$%08X' % w for w in words)))
                words = limit_ru_words(lmt_ru, bw, ch, ntx)
                out.append('  %sLimitRu%sTx%d: array[0..5] of LongWord = (%s);' % (
                    prefix, name, ntx, ', '.join('$%08X' % w for w in words)))
        out.append('  %sShape2GhzCck = %d;' % (prefix, tx_shape(conf.get(16), 0, 0)))
        out.append('  %sShape5GhzOfdm = %d;' % (prefix, tx_shape(conf.get(16), 1, 1)))
    out.append('  TxReference0 = $%08X;' % txpwr_ref(0, 0))
    out.append('  TxReference12 = $%08X;' % txpwr_ref(0, 12))
    path = os.path.join(HERE, 'WirelessTest.RealtekPower.inc')
    with open(path, 'w') as handle:
        handle.write('{ Generated by make-rtw89-power.py from linux-firmware\'s rtw8852b_fw-2.bin; do not edit. }\n'
                     'const\n')
        handle.write('\n'.join(out) + '\n')
    print('wrote', path)


if __name__ == '__main__':
    main()
