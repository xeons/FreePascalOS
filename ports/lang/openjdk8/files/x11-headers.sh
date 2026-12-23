#!/bin/sh
# X.org's headers, no libraries: JDK 8's headless AWT (libawt,
# libawt_headless, libfontmanager) is compiled from its X11 sources with
# HEADLESS defined, which still name Xlib's types (XRectangle, Display,
# ...); nothing of X is linked or installed. The headers come from the
# port's X.org sources (unpacked into SOURCES); XlibConf.h, which
# libX11's configure writes, is written here.
#
#   x11-headers.sh SOURCES OUTPUT
set -eu
sources=$1
output=$2
rm -rf "$output"
mkdir -p "$output/X11/extensions" "$output/no-libraries"
cp -R "$sources"/xorgproto-*/include/X11/. "$output/X11/"
for library in libX11 libXext libXrender libXtst libXi libXt; do
	cp -R "$sources"/$library-*/include/X11/. "$output/X11/"
done
rm -f "$output"/X11/*.in "$output"/X11/extensions/*.in
printf '%s\n' '#ifndef _XLIBCONF_H_' '#define _XLIBCONF_H_' '#define XTHREADS 1' '#define XUSE_MTSAFE_API 1' \
	'#endif' > "$output/X11/XlibConf.h"
