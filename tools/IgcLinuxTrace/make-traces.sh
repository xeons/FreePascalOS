#!/bin/sh
# Remakes tools/IgcTest/traces/*.trace from a Linux source tree:
#   tools/IgcLinuxTrace/make-traces.sh LINUX_SOURCE [WORK_DIRECTORY]
# (Linux 7.3.7's drivers/net/ethernet/intel/igc made the committed ones.)
# The five hardware-layer files are compiled unchanged; igc.h is
# replaced (struct igc_adapter is not needed) and the kernel headers are
# fake_kernel.h.
set -e
linux=$1
work=${2:-build/tools/igc-linux-trace}
here=$(cd "$(dirname "$0")" && pwd)
traces=$here/../IgcTest/traces
igc=$linux/drivers/net/ethernet/intel/igc
mkdir -p "$work" "$traces"
for file in igc_mac.c igc_phy.c igc_nvm.c igc_i225.c igc_base.c igc_hw.h igc_mac.h igc_phy.h igc_nvm.h \
	igc_i225.h igc_base.h igc_regs.h igc_defines.h; do
	cp "$igc/$file" "$work/$file"
done
cp "$here/igc.h" "$work/igc.h"
gcc -std=gnu11 -O0 -w -I"$work" -I"$here" -o "$work/harness" "$here/harness.c"
for device in 15f3 125c; do
	"$work/harness" "$device" > "$traces/$device.trace"
done
