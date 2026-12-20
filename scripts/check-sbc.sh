#!/usr/bin/env bash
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

#
# The SBC encoder (kernel/bluetooth/Bluetooth.Sbc) checked by decoders
# that are not ours: the Bluetooth test writes its 48 kHz joint stereo
# stream, sbcinfo (BlueZ's sbc tools) checks every frame's header and
# CRC, and ffmpeg's SBC decoder turns it back into samples, which must
# match what was encoded (scripts/compare-sbc.py: level and signal to
# noise). Skipped, with a word, when a tool is not installed.
#
#   check-sbc.sh BLUETOOTH_TEST
set -euo pipefail

test_program="$1"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sbc-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

"$test_program" "" "$scratch/stream.sbc" > "$scratch/test.out"
echo "encoded $(stat -c %s "$scratch/stream.sbc") bytes"
if command -v sbcinfo > /dev/null; then
    sbcinfo "$scratch/stream.sbc" | sed -n '1,12p'
else
    echo "sbcinfo not installed: frame check skipped"
fi
if command -v ffmpeg > /dev/null; then
    ffmpeg -hide_banner -loglevel error -f sbc -i "$scratch/stream.sbc" -f s16le -ac 2 "$scratch/decoded.raw"
    python3 -I "$(dirname "$0")/compare-sbc.py" "$scratch/stream.sbc.pcm" "$scratch/decoded.raw"
else
    echo "ffmpeg not installed: decoding check skipped"
fi
