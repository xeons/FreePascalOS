#!/bin/sh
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
# Runs LibraryFuzz on each target named, under a memory cap and a time
# limit, with that target's corpus: the host tests' fixtures under
# build/tools and suites downloaded into ~/Downloads/sources, whichever
# are there. Findings and logs go to <work>/<target>.
#
#   run-fuzz.sh <fuzzer> <work> <iterations> <seed> <target>...

set -u
Fuzzer=$1
Work=$2
Iterations=$3
Seed=$4
shift 4
Sources=${FUZZ_SOURCES:-$HOME/Downloads/sources}
# Each run's address space (KiB) and wall time (seconds).
ulimit -v "${FUZZ_MEMORY_KIB:-6000000}"
TimeLimit=${FUZZ_SECONDS:-2400}
Status=0
for Target in "$@"; do
  case $Target in
    image) Corpus="build/tools/image-fixtures";;
    compression) Corpus="build/tools/compression-fixtures build/tools/decompression-fixtures";;
    json) Corpus="$Sources/JSONTestSuite $Sources/json-patch-tests";;
    xml) Corpus="$Sources/xmlconf";;
    svg) Corpus="$Sources/wpt/svg tools/SvgTest";;
    pdf) Corpus="$Sources/pdfjs-samples tools/PdfTest/files";;
    font) Corpus="build/tools/font-fixtures userland/data/fonts";;
    archive) Corpus="build/tools/archive-fixtures";;
    wasm) Corpus="$Sources/wpt/wasm";;
    media) Corpus="build/tools/media-fixtures build/tools/av1-fixtures";;
    protocols)
      Corpus="$Work/protocol-seeds"
      python3 -I tools/LibraryFuzz/make-protocol-seeds.py "$Corpus" build/tools/tls-fixtures > /dev/null || exit 1;;
    *) echo "unknown target $Target"; exit 2;;
  esac
  Existing=""
  for Directory in $Corpus; do
    [ -d "$Directory" ] && Existing="$Existing $Directory"
  done
  mkdir -p "$Work/$Target"
  Log="$Work/$Target/log-$Seed.txt"
  # shellcheck disable=SC2086
  timeout "$TimeLimit" "$Fuzzer" "$Target" "$Work/$Target" "$Iterations" "$Seed" $Existing > "$Log" 2>&1
  Code=$?
  echo "exit $Code" >> "$Log"
  echo "$Target: $(grep -v 'inputs$' "$Log" | tail -n 2 | tr '\n' ' ')"
  [ $Code -ne 0 ] && Status=1
done
exit $Status
