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

"""Compares samples another decoder made of our SBC stream with what was
encoded (both 16-bit little endian stereo): the delay, the level (gain)
and the signal to noise. Exit status 1 below 25 dB or off by more than
half a decibel in level.

    compare-sbc.py ORIGINAL.pcm DECODED.raw
"""

import math
import struct
import sys


def read_samples(path):
    with open(path, "rb") as stream:
        data = stream.read()
    return list(struct.unpack("<%dh" % (len(data) // 2), data[: len(data) // 2 * 2]))


def main():
    original = read_samples(sys.argv[1])
    decoded = read_samples(sys.argv[2])
    first, last = 4000, min(len(original), len(decoded)) - 600
    best = None
    for delay in range(0, 400, 2):
        if last + delay >= len(decoded):
            break
        cross = sum(decoded[i + delay] * original[i] for i in range(first, last))
        energy = sum(original[i] * original[i] for i in range(first, last))
        gain = cross / energy
        noise = sum((decoded[i + delay] - original[i]) ** 2 for i in range(first, last))
        if best is None or noise < best[0]:
            best = (noise, delay // 2, gain, energy)
    noise, delay, gain, energy = best
    snr = 10 * math.log10(energy / max(noise, 1e-9))
    level = 20 * math.log10(max(abs(gain), 1e-9))
    print("decoded by another decoder: delay %d frames, level %+.2f dB, signal to noise %.1f dB" % (delay, level, snr))
    if snr < 25 or abs(level) > 0.5:
        print("SBC CHECK FAILED")
        sys.exit(1)
    print("SBC check passed")


if __name__ == "__main__":
    main()
