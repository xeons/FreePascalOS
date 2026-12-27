#!/bin/sh
# Remakes tools/UsbDescriptorTest/r8152/*.trace from a Linux source tree:
#   tools/R8152LinuxTrace/make-traces.sh LINUX_SOURCE [WORK_DIRECTORY]
# (Linux 7.3.7's drivers/net/usb/r8152.c made the committed ones.)
set -e
linux=$1
work=${2:-build/tools/r8152-linux-trace}
here=$(dirname "$0")
traces=$here/../UsbDescriptorTest/r8152
mkdir -p "$work"
python3 -I "$here/extract.py" "$linux/drivers/net/usb/r8152.c" "$work/r8152_extract.c"
gcc -std=gnu11 -O0 -w -I"$here" -I"$work" -I"$linux/include" -o "$work/harness" "$here/harness.c"
for chip in 8152 8153 8153b 8153c 8156 8156b 8157 8159; do
	"$work/harness" "$chip" > "$traces/$chip.trace"
done
