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
Writes kernel/io/Io.AudioResamplerTable.inc, the prototype low-pass
filter of the kernel's sample rate converter (Io.AudioResampler), and
kernel/io/Io.AudioVolumeCurve.inc, the volume curve (Io.AudioVolume):
tables the kernel cannot work out itself (it uses no floating point).

The filter is a Kaiser-windowed sinc (beta 7, about 70 dB of stop band)
reaching ZERO_CROSSINGS input samples to either side, its cut-off at
CUTOFF of the input's Nyquist frequency, sampled RESOLUTION times per
input sample (one side: it is symmetric) in Q24 and scaled so that its
taps at whole samples sum to exactly 1 (unity gain for a steady level).
From 44.1 kHz to 48 kHz it passes up to 18 kHz within 0.05 dB and
rejects the images by about 64 dB.

The volume curve is PulseAudio's: the amplitude is the cube of the
fraction, so 100% is 0 dB, 80% -5.8 dB, 50% -18 dB, 10% -60 dB; given
in millibels (hundredths of a decibel) for the drivers' amplifiers.

    scripts/make-audio-resampler-table.py   (from the source tree's top)
"""
import math
import os

ZERO_CROSSINGS = 24
RESOLUTION = 256
CUTOFF = 0.92
BETA = 7.0
SCALE = 1 << 24


def bessel_i0(x):
    total = term = 1.0
    k = 1
    while term > 1e-15 * total:
        term *= (x / (2 * k)) ** 2
        total += term
        k += 1
    return total


def prototype():
    values = []
    for index in range(ZERO_CROSSINGS * RESOLUTION + 1):
        t = index / RESOLUTION
        sinc = CUTOFF if t == 0 else math.sin(math.pi * CUTOFF * t) / (math.pi * t)
        window = bessel_i0(BETA * math.sqrt(max(0.0, 1 - (t / ZERO_CROSSINGS) ** 2))) / bessel_i0(BETA)
        values.append(sinc * window)
    values[-1] = 0.0
    whole = values[0] + 2 * sum(values[k * RESOLUTION] for k in range(1, ZERO_CROSSINGS))
    return [round(value / whole * SCALE) for value in values]


def write_table(name, lines):
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'kernel', 'io', name)
    with open(path, 'w') as output:
        output.write('{ Written by scripts/make-audio-resampler-table.py: do not edit. }\n')
        output.write('\n'.join(lines) + '\n')


def numbers(values):
    lines = []
    for start in range(0, len(values), 10):
        part = values[start:start + 10]
        last = start + 10 >= len(values)
        lines.append('    ' + ', '.join(str(value) for value in part) + ('' if last else ','))
    return lines


def main():
    table = prototype()
    write_table('Io.AudioResamplerTable.inc', [
        'const',
        '  ResamplerZeroCrossings = %d;' % ZERO_CROSSINGS,
        '  ResamplerResolution = %d;' % RESOLUTION,
        '  { Q24, one side of the symmetric filter, Resolution entries an input sample. }',
        '  ResamplerTable: array[0..%d] of LongInt = (' % (len(table) - 1)] + numbers(table) + ['  );'])
    curve = [-12000] + [round(6000 * math.log10(percent / 100)) for percent in range(1, 101)]
    write_table('Io.AudioVolumeCurve.inc', [
        'const',
        '  { Millibels by percent (the amplitude the cube of the fraction); 0%',
        '    is mute, given as 1%. }',
        '  VolumeCurveMillibels: array[0..100] of LongInt = ('] + numbers(curve) + ['  );'])


main()
