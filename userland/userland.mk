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

# Userland build, included by the top level Makefile.
#
# Everything is position independent (-Cg) and linked with GNU ld:
#
#   lib<name>.so   ld -shared over the object files of a library's units:
#                  libsystem <- libcryptography <- libcoreutils <- programs
#                  libsystem <- libaudio (for the sound programs)
#                  libsystem, libmedia <- libav1 (the AV1 video decoder)
#                  libsystem <- libdrawing <- libfont (for graphical programs)
#                  libsystem <- libdrawing, libcompression <- libimage (image files)
#                  libsystem <- libconfiguration (settings, per user and system)
#                  libsystem <- libdrawing <- libfont, libconfiguration <- libwindowing
#                  (programs with windows)
#                  libsystem <- libcryptography <- libtls (TLS 1.3 and 1.2 client; wget)
#                  libsystem <- libcompression (deflate, zlib, gzip; brotli, zstd)
#                  libcompression <- libarchive (zip, tar, tar.gz; the file manager)
#                  libsystem <- libformatting (making ext4, FAT and exFAT file
#                  systems, resize bounds; mkfs, the installer)
#                  libformatting, libpartitions, libconfiguration, libcoreutils
#                  <- libinstallation (installing the system on a disk; setup,
#                  installer)
#                  libsystem <- libxml (XML: reader, SAX, DOM, writer, C14N, XPath; xmltool)
#                  libsystem <- libcryptography <- libssh (SSH; sshd, ssh)
#                  libtls, libcompression <- libhttp (URLs, HTTP/1.1 and HTTP/2; wget)
#                  libtls, libhttp <- libquic (QUIC, QPACK, HTTP/3, and libhttp's
#                  HTTP/3 connections; h3get, wget)
#                  libjavascript, libwasm, libhttp, libcss, libfont, libdrawing, libimage, libsvg <- libweb
#                  (the browser engine; htmldump, webrender)
#                  libsystem <- libjavascript (the ECMAScript engine; js)
#                  libsystem <- libwasm (the WebAssembly engine; libweb's WebAssembly object)
#                  libwindowing, libimage <- libcontrols (controls and dialogs)
#                  libcontrols <- libcards (the card games' cards, table and
#                  card back dialog; Solitaire, Blackjack, Checkers)
#                  libcontrols, libcoreutils <- libsystempanels (the processors'
#                  layout, scheduling groups, affinity and real-time dialogs,
#                  changes as an administrator; Control Panel, task manager)
#                  libsystem <- libcss (the style engine; cssdump, libweb)
#                  libsystem <- libjson (JSON reading and writing; jsonformat)
#                  libcoreutils, libjson <- libdevices (the machine's devices
#                  and the hardware report; devices, hwreport, the Device
#                  Manager)
#                  libcryptography <- libwireless (Wi-Fi security: the 4-way
#                  handshake, SAE, OWE, EAP over libtls; the wireless
#                  service, wifisim)
#                  libcryptography, libjson <- liblogging (the log's journals,
#                  filters, export and the log service's client; logservice,
#                  log, the Log Viewer)
#                  libcss, libfont, libimage <- libsvg (SVG documents and images;
#                  libweb)
#                  libfont, libimage, libcryptography <- libpdf (PDF documents,
#                  their rendering and text; the PDF viewer)
#                  libweb, libcontrols <- libwebview (the web view control; browser)
#                  libmedia <- libvideo (VP8 and VP9 decoders; mediaplay)
#                  libweb, libvideo, libav1, libaudio <- libwebmedia (media
#                  element playback; webcontent, browser)
#   programs       ld -pie against the libraries, with si_prc providing
#                  the entry point; symbols are bound by the kernel's
#                  loader when the program starts
#
# --hash-style=sysv: the kernel loader looks symbols up through DT_HASH.
#
# With ARCH=arm64 the same rules build for AArch64: the cross compiler
# (TARGET_FPC), GNU ld for AArch64 (LD) and the generic RTL's
# rtl/aarch64; libtlstest.so comes from TlsTest.arm64.s.

USER_BUILD_DIRECTORY := $(BUILD_DIRECTORY)/user
RTL_USER_DIRECTORY := $(BUILD_DIRECTORY)/rtl-user
USER_LIBRARY_OUTPUT := $(USER_BUILD_DIRECTORY)/lib
USER_PROGRAM_OUTPUT := $(USER_BUILD_DIRECTORY)/bin
USER_ROOT_DIRECTORY := $(USER_BUILD_DIRECTORY)/root

# The userland is compiled for FreePascalOS (-Tfreepascalos, the target
# toolchain/fpc adds to the compiler): System V calling convention, ELF,
# FREEPASCALOS defined and neither UNIX nor LINUX.
# -OoNOSTACKFRAME: every procedure keeps a frame (the RBP chain), which
# -O2 would leave out, so that the runtime can find the calling code:
# the addresses after a runtime error, and where a block was freed in a
# heap check report.
USER_FRAME_FLAGS := -OoNOSTACKFRAME
# AArch64 processors set FPSR's flags instead of trapping floating point
# exceptions: -CE (CHECKFPUEXCEPTIONS) makes the compiler check FPSR
# after each floating point operation in the libraries and programs and
# call the runtime's FPC_THROWFPUEXCEPTION (rtl/aarch64), which raises
# the unmasked ones, as the x86-64 processor's traps do
# (SetExceptionMask masks them). The compiler expects the call to keep
# every floating point register, which the RTL's Pascal routine does not
# promise: it is renamed in system.o, and rtl/fpc/FloatCheck.aarch64.s
# keeps the registers around it. The runtime library itself is built
# without -CE (its own floating point code expects no such calls).
USER_FLOAT_CHECK_FLAGS :=
ifeq ($(ARCH),arm64)
  USER_FLOAT_CHECK_FLAGS := -CE
endif
# The checked build (make CHECKED=1) adds range and overflow checks, and
# line information to the programs (not the libraries: their debug
# information would refer to the types of units in other libraries,
# DBG_$... symbols no library exports, which every program built with
# debug information against them could then not link), so a failed
# check's runtime error names the lines of the program's frames.
USER_FLAGS := $(COMMON_FLAGS) $(USER_FRAME_FLAGS) $(USER_FLOAT_CHECK_FLAGS) $(RUNTIME_CHECK_FLAGS) -Tfreepascalos -Cg -Cn -Fishared
USER_PROGRAM_CHECK_FLAGS := $(if $(RUNTIME_CHECK_FLAGS),-gl)

# The user runtime library is the Free Pascal RTL: the FreePascalOS parts
# in rtl/fpc, everything generic from the compiler's source tree.
FPC_SOURCE ?= /usr/lib/fpc/src
FPC_RTL_SOURCE := $(FPC_SOURCE)/rtl
FPC_PACKAGE_SOURCE := $(FPC_SOURCE)/packages
# The processor specific part of the generic RTL (rtl/x86_64, rtl/aarch64).
ifeq ($(ARCH),arm64)
  FPC_RTL_CPU := aarch64
else
  FPC_RTL_CPU := x86_64
endif
# Upstream sources warn a lot; only errors are shown for them.
USER_RTL_FLAGS := -n -O2 $(USER_FRAME_FLAGS) -Si -veb -Tfreepascalos -Cg -Cn \
	-Firtl/fpc -Fishared -Fi$(FPC_RTL_SOURCE) -Fi$(FPC_RTL_SOURCE)/inc -Fi$(FPC_RTL_SOURCE)/$(FPC_RTL_CPU) \
	-Fi$(FPC_RTL_SOURCE)/objpas -Fi$(FPC_RTL_SOURCE)/objpas/sysutils -Fi$(FPC_RTL_SOURCE)/objpas/classes \
	-Fi$(FPC_PACKAGE_SOURCE)/rtl-objpas/src/inc -Fi$(FPC_PACKAGE_SOURCE)/rtl-objpas/src/common \
	-Furtl/fpc -Fu$(FPC_RTL_SOURCE)/objpas -Fu$(FPC_RTL_SOURCE)/inc \
	-Fu$(FPC_PACKAGE_SOURCE)/rtl-objpas/src/inc -Fu$(FPC_PACKAGE_SOURCE)/rtl-objpas/src/common \
	-Fu$(FPC_PACKAGE_SOURCE)/fcl-base/src -Fu$(FPC_PACKAGE_SOURCE)/rtl-unicode/src/inc
USER_LINK_FLAGS := --hash-style=sysv -z max-page-size=4096 -z noexecstack
# Libraries bind references to their own symbols when they are linked.
USER_LIBRARY_LINK_FLAGS := $(USER_LINK_FLAGS) -Bsymbolic

SYSTEM_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/system
CRYPTO_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/cryptography
CORE_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/coreutils
AUDIO_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/audio
AV1_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/av1
DRAWING_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/drawing
FONT_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/font
WINDOWING_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/windowing
CONTROLS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/controls
SYSTEM_PANELS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/systempanels
CARDS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/cards
CONFIGURATION_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/configuration
TLS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/tls
IMAGE_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/image
COMPRESSION_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/compression
ARCHIVE_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/archive
PARTITIONS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/partitions
FORMATTING_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/formatting
INSTALLATION_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/installation
XML_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/xml
SSH_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/ssh
QUIC_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/quic
HTTP_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/http
CSS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/css
JSON_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/json
DEVICES_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/devices
DRIVER_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/driver
WIRELESS_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/wireless
LOGGING_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/logging
SVG_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/svg
PDF_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/pdf
WEB_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/web
JAVASCRIPT_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/javascript
WEBVIEW_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/webview
WEBIPC_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/webipc
CONTENTBLOCKING_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/contentblocking
MEDIA_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/media
VIDEO_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/video
WEBMEDIA_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/webmedia
WASM_LIBRARY_OBJECTS := $(USER_BUILD_DIRECTORY)/wasm

SYSTEM_LIBRARY := $(USER_LIBRARY_OUTPUT)/libsystem.so
CRYPTO_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcryptography.so
CORE_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcoreutils.so
AUDIO_LIBRARY := $(USER_LIBRARY_OUTPUT)/libaudio.so
AV1_LIBRARY := $(USER_LIBRARY_OUTPUT)/libav1.so
DRAWING_LIBRARY := $(USER_LIBRARY_OUTPUT)/libdrawing.so
FONT_LIBRARY := $(USER_LIBRARY_OUTPUT)/libfont.so
WINDOWING_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwindowing.so
CONTROLS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcontrols.so
SYSTEM_PANELS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libsystempanels.so
CARDS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcards.so
CONFIGURATION_LIBRARY := $(USER_LIBRARY_OUTPUT)/libconfiguration.so
TLS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libtls.so
IMAGE_LIBRARY := $(USER_LIBRARY_OUTPUT)/libimage.so
COMPRESSION_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcompression.so
ARCHIVE_LIBRARY := $(USER_LIBRARY_OUTPUT)/libarchive.so
PARTITIONS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libpartitions.so
FORMATTING_LIBRARY := $(USER_LIBRARY_OUTPUT)/libformatting.so
INSTALLATION_LIBRARY := $(USER_LIBRARY_OUTPUT)/libinstallation.so
XML_LIBRARY := $(USER_LIBRARY_OUTPUT)/libxml.so
SSH_LIBRARY := $(USER_LIBRARY_OUTPUT)/libssh.so
QUIC_LIBRARY := $(USER_LIBRARY_OUTPUT)/libquic.so
HTTP_LIBRARY := $(USER_LIBRARY_OUTPUT)/libhttp.so
CSS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcss.so
JSON_LIBRARY := $(USER_LIBRARY_OUTPUT)/libjson.so
DEVICES_LIBRARY := $(USER_LIBRARY_OUTPUT)/libdevices.so
DRIVER_LIBRARY := $(USER_LIBRARY_OUTPUT)/libdriver.so
# User-mode driver packages (/lib/drivers/<name>/<name>.so and its
# driver.toml), loaded by /bin/driverhost.
USER_DRIVER_OUTPUT := $(USER_LIBRARY_OUTPUT)/drivers
USER_DRIVER_FOLDERS := $(patsubst %/,%,$(wildcard userland/lib/drivers/*/))
USER_DRIVERS := $(addprefix $(USER_DRIVER_OUTPUT)/,$(addsuffix .so,$(notdir $(USER_DRIVER_FOLDERS))))
WIRELESS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwireless.so
LOGGING_LIBRARY := $(USER_LIBRARY_OUTPUT)/liblogging.so
SVG_LIBRARY := $(USER_LIBRARY_OUTPUT)/libsvg.so
PDF_LIBRARY := $(USER_LIBRARY_OUTPUT)/libpdf.so
WEB_LIBRARY := $(USER_LIBRARY_OUTPUT)/libweb.so
JAVASCRIPT_LIBRARY := $(USER_LIBRARY_OUTPUT)/libjavascript.so
WEBVIEW_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwebview.so
WEBIPC_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwebipc.so
CONTENTBLOCKING_LIBRARY := $(USER_LIBRARY_OUTPUT)/libcontentblocking.so
# The content blocker's filters for /lib/contentblocking (see their rule).
FILTER_LIST_DIRECTORY ?= $(HOME)/Downloads/sources/filter-lists
# A clone of uBO's sources (https://github.com/gorhill/uBlock): its
# redirect resources and scriptlets go into the image when it is there.
UBLOCK_SOURCES ?= $(HOME)/Downloads/sources/ublock-origin/uBlock
CONTENT_BLOCKING_OUTPUT := $(USER_BUILD_DIRECTORY)/filters
CONTENT_BLOCKING_STAMP := $(CONTENT_BLOCKING_OUTPUT)/.compiled
CONTENT_BLOCKING_COMPILER := build/tools/ContentBlockingCompile
CONTENT_BLOCKING_CATALOGUE := userland/data/contentblocking/filter-lists.list
# libpdf's predefined CMaps for /lib/pdf/cmaps (see their rule).
CMAP_RESOURCES ?= $(HOME)/Downloads/sources/cmap-resources
POPPLER_CMAPS ?= /usr/share/poppler/cMap
PDF_CMAP_OUTPUT := $(USER_BUILD_DIRECTORY)/pdf-cmaps
PDF_CMAP_STAMP := $(PDF_CMAP_OUTPUT)/.compiled
CMAP_COMPILER := build/tools/CMapCompile
ifneq ($(wildcard $(CMAP_RESOURCES)/Adobe-*/CMap),)
CMAP_TEXT_SOURCES := $(wildcard $(CMAP_RESOURCES)/Adobe-*/CMap)
CMAP_SOURCES := $(CMAP_TEXT_SOURCES) $(wildcard $(CMAP_RESOURCES)/Adobe-*/cid2code.txt)
CMAP_LICENSE := $(CMAP_RESOURCES)/LICENSE.md
CMAP_MANIFEST := $(CMAP_RESOURCES)/MANIFEST
else ifneq ($(wildcard $(POPPLER_CMAPS)),)
CMAP_TEXT_SOURCES := $(POPPLER_CMAPS)
CMAP_SOURCES := $(POPPLER_CMAPS)
CMAP_LICENSE := $(wildcard /usr/share/licenses/poppler-data/COPYING.adobe)
CMAP_MANIFEST :=
endif
MEDIA_LIBRARY := $(USER_LIBRARY_OUTPUT)/libmedia.so
VIDEO_LIBRARY := $(USER_LIBRARY_OUTPUT)/libvideo.so
WEBMEDIA_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwebmedia.so
WASM_LIBRARY := $(USER_LIBRARY_OUTPUT)/libwasm.so
PLUGIN_LIBRARY := $(USER_LIBRARY_OUTPUT)/libplugin.so
TLSTEST_LIBRARY := $(USER_LIBRARY_OUTPUT)/libtlstest.so
DYNTLS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libdyntls.so
STATICTLS_LIBRARY := $(USER_LIBRARY_OUTPUT)/libstatictls.so
DYNPASCAL_LIBRARY := $(USER_LIBRARY_OUTPUT)/libdynpascal.so

# Where the programs' sources are (docs/Architecture.md, "Source layout"):
# the command line tools in userland/commands, the services and session
# programs in userland/system, the tests in userland/tests. Each becomes
# /bin/<name>:
#   - every <name>.pas in a folder of single-file programs (the areas
#     themselves and the groups of userland/commands below), and
#   - every other folder of an area, userland/<area>/<name>/, a program
#     with units of its own: <name>.pas and its units beside it.
USER_PROGRAM_AREAS := userland/commands userland/system userland/tests
SINGLE_FILE_PROGRAM_FOLDERS := userland/system userland/tests \
	$(addprefix userland/commands/,coreutils files networking administration display media web)
USER_PROGRAM_FOLDERS := $(filter-out $(SINGLE_FILE_PROGRAM_FOLDERS), \
	$(patsubst %/,%,$(wildcard $(addsuffix /*/,$(USER_PROGRAM_AREAS)))))
USER_PROGRAM_SOURCES := $(wildcard $(addsuffix /*.pas,$(SINGLE_FILE_PROGRAM_FOLDERS))) \
	$(foreach folder,$(USER_PROGRAM_FOLDERS),$(folder)/$(notdir $(folder)).pas)
USER_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,$(basename $(notdir $(USER_PROGRAM_SOURCES))))
ifneq ($(words $(USER_PROGRAMS)),$(words $(sort $(USER_PROGRAMS))))
  $(error Two programs in userland have the same name: $(sort $(USER_PROGRAMS)))
endif

# Desktop programs live in folders of their own: every userland/apps/<name>/
# (and userland/apps/demos/<name>/) with a program.info (its description:
# Configuration.ProgramInfo) is built from <name>.pas there and installed
# as /app/<name>/, the executable, program.info and the folder's own icons
# (icons/*.ico).
APP_PROGRAM_OUTPUT := $(USER_BUILD_DIRECTORY)/app-programs
APP_OUTPUT := $(USER_BUILD_DIRECTORY)/app
APP_PROGRAM_FOLDERS := $(patsubst %/program.info,%,$(wildcard userland/apps/*/program.info userland/apps/demos/*/program.info))
APP_NAMES := $(notdir $(APP_PROGRAM_FOLDERS))
APP_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,$(APP_NAMES))
APP_FOLDERS := $(addsuffix /.installed,$(addprefix $(APP_OUTPUT)/,$(APP_NAMES)))

# For each program <name>: PROGRAM_SOURCE_<name>, its program file, and
# for one with units of its own PROGRAM_FOLDER_<name>, where they are.
$(foreach source,$(USER_PROGRAM_SOURCES),$(eval PROGRAM_SOURCE_$(basename $(notdir $(source))) := $(source)))
$(foreach folder,$(USER_PROGRAM_FOLDERS) $(APP_PROGRAM_FOLDERS),$(eval PROGRAM_FOLDER_$(notdir $(folder)) := $(folder)))
$(foreach folder,$(APP_PROGRAM_FOLDERS),$(eval PROGRAM_SOURCE_$(notdir $(folder)) := $(folder)/$(notdir $(folder)).pas))

# The system's fonts (/lib/fonts/terminus): Terminus in the sizes it comes
# in, regular and bold, unpacked; with its licence (SIL Open Font
# License), which has to go with it.
TERMINUS_DIRECTORY ?= $(dir $(FONT_SOURCE))
TERMINUS_LICENSE ?= /usr/share/licenses/terminus-font/LICENSE
TERMINUS_SIZES := 12 14 16 18 20 22 24 28 32
SYSTEM_FONT_DIRECTORY := $(USER_BUILD_DIRECTORY)/fonts/terminus
SYSTEM_FONTS_STAMP := $(SYSTEM_FONT_DIRECTORY)/.unpacked

# The outline fonts (/lib/fonts/<family>): DejaVu Sans (the
# interface's) and DejaVu Sans Mono, Liberation, Noto with CJK and colour
# emoji, Source Sans, Cantarell, Roboto, Open Sans, Hack, Inconsolata,
# the URW base 35 and Droid Sans Fallback, all freely licensed and kept
# in userland/data/fonts with their licences (which have to go with them).
# scripts/install-fonts.py puts in the set FONT_SET names, as
# scripts/fonts.list says: full (the system disk, about 80 MB), core
# (DejaVu Sans and Sans Mono, Liberation, Droid Sans Fallback for CJK
# and Noto Sans Symbols 2: the default for arm64, whose system image is
# the Raspberry Pi's RAM disk, served over TFTP) or base (DejaVu Sans
# and Sans Mono regular and bold only). make update-fonts refreshes
# userland/data/fonts from the build machine's font packages.
OUTLINE_FONT_SOURCE := userland/data/fonts
OUTLINE_FONT_FILES := $(wildcard $(OUTLINE_FONT_SOURCE)/*/*) $(OUTLINE_FONT_SOURCE)/MANIFEST
FONT_SCRIPTS := scripts/install-fonts.py scripts/fontlist.py scripts/fonts.list
DEJAVU_SANS_DIRECTORY := $(OUTLINE_FONT_SOURCE)/dejavu-sans
ifeq ($(ARCH),arm64)
FONT_SET ?= core
else
FONT_SET ?= full
endif
OUTLINE_FONTS_STAMP := $(USER_BUILD_DIRECTORY)/fonts/.outline-fonts-$(FONT_SET)

# The time zone database (/usr/share/zoneinfo): the IANA tz data (public
# domain), taken from the build machine's copy when the system is built:
# tzdata.zi (every zone with its history and every link, the old names
# of the "backward" file included), zone.tab and zone1970.tab (the zones
# of each country), iso3166.tab, and the licence. Sys.TimeZones reads
# it; without it a built-in table of the common zones stands in.
TIME_ZONE_SOURCE ?= $(or $(TZDIR),/usr/share/zoneinfo)
TIME_ZONE_LICENSE ?= $(firstword $(wildcard /usr/share/licenses/tzdata/LICENSE /usr/share/doc/tzdata/copyright))
TIME_ZONE_FILES := tzdata.zi zone.tab zone1970.tab iso3166.tab
TIME_ZONE_OUTPUT := $(USER_BUILD_DIRECTORY)/zoneinfo
TIME_ZONE_STAMP := $(TIME_ZONE_OUTPUT)/.collected

# The icon theme (/usr/share/icons/NAME.ico, 16 to 96 pixels) and the
# pointer's pictures (/lib/pointers/NAME.cur, several sizes): drawn
# with vector shapes by userland/data/icons/make-icons.py (pycairo) when
# the system is built; the drawings are the project's own.
ICON_SOURCES := userland/data/icons/make-icons.py $(wildcard userland/data/icons/iconkit/*.py)
ICON_OUTPUT := $(USER_BUILD_DIRECTORY)/icons
POINTER_PICTURE_OUTPUT := $(USER_BUILD_DIRECTORY)/pointers
ICONS_STAMP := $(ICON_OUTPUT)/.drawn



.PHONY: userland system-disk

.SECONDEXPANSION:

userland: $(SYSTEM_LIBRARY) $(CRYPTO_LIBRARY) $(CORE_LIBRARY) $(AUDIO_LIBRARY) $(DRAWING_LIBRARY) $(FONT_LIBRARY) $(WINDOWING_LIBRARY) $(CONTROLS_LIBRARY) $(SYSTEM_PANELS_LIBRARY) $(AV1_LIBRARY) \
	$(CONFIGURATION_LIBRARY) $(TLS_LIBRARY) $(SSH_LIBRARY) $(QUIC_LIBRARY) $(HTTP_LIBRARY) $(CSS_LIBRARY) $(JSON_LIBRARY) $(DEVICES_LIBRARY) $(DRIVER_LIBRARY) $(USER_DRIVERS) $(WIRELESS_LIBRARY) $(LOGGING_LIBRARY) $(SVG_LIBRARY) $(PDF_LIBRARY) $(WEB_LIBRARY) $(WEBIPC_LIBRARY) $(CONTENTBLOCKING_LIBRARY) $(WEBVIEW_LIBRARY) $(JAVASCRIPT_LIBRARY) $(IMAGE_LIBRARY) $(COMPRESSION_LIBRARY) $(ARCHIVE_LIBRARY) $(FORMATTING_LIBRARY) $(INSTALLATION_LIBRARY) $(PARTITIONS_LIBRARY) $(XML_LIBRARY) $(PLUGIN_LIBRARY) $(TLSTEST_LIBRARY) $(DYNTLS_LIBRARY) $(STATICTLS_LIBRARY) $(DYNPASCAL_LIBRARY) $(MEDIA_LIBRARY) $(VIDEO_LIBRARY) $(WEBMEDIA_LIBRARY) $(WASM_LIBRARY) $(USER_PROGRAMS) $(SYSTEM_FONTS_STAMP) \
	$(OUTLINE_FONTS_STAMP) $(ICONS_STAMP) $(APP_FOLDERS) $(CONTENT_BLOCKING_STAMP) $(PDF_CMAP_STAMP) $(TIME_ZONE_STAMP)

# The compiler and the runtime library's flags: when they change (a new
# target, a different compiler), the whole runtime library and with it
# every library and program is built again, since units made for another
# target or with other options cannot be mixed ("PPU is compiled for
# another target").
RTL_USER_FLAGS_STAMP := $(BUILD_DIRECTORY)/rtl-user.flags
RTL_USER_FLAGS_TEXT := $(TARGET_FPC) $(USER_RTL_FLAGS)

.PHONY: rtl-user-flags-check
rtl-user-flags-check:
	@mkdir -p $(BUILD_DIRECTORY)
	@if [ "$$(cat $(RTL_USER_FLAGS_STAMP) 2> /dev/null)" != "$(RTL_USER_FLAGS_TEXT)" ]; then \
		echo "$(RTL_USER_FLAGS_TEXT)" > $(RTL_USER_FLAGS_STAMP); fi

$(RTL_USER_FLAGS_STAMP): rtl-user-flags-check

$(RTL_USER_DIRECTORY)/si_prc.ppu: $(wildcard rtl/fpc/*) shared/Abi.SystemCalls.inc shared/Abi.Networking.inc shared/Abi.EventDescriptors.inc shared/Abi.SerialPorts.inc shared/Abi.HardwareData.inc \
		shared/Abi.ErrorMessages.inc $(RTL_USER_FLAGS_STAMP) | $(CROSS_COMPILER)
	@test -f $(FPC_RTL_SOURCE)/inc/system.inc || \
		{ echo "The Free Pascal sources are needed in $(FPC_SOURCE) (set FPC_SOURCE)"; exit 1; }
	@rm -rf $(RTL_USER_DIRECTORY)
	@mkdir -p $(RTL_USER_DIRECTORY)
	$(TARGET_FPC) $(USER_RTL_FLAGS) -Us -FU$(RTL_USER_DIRECTORY) rtl/fpc/system.pp
	$(TARGET_FPC) $(USER_RTL_FLAGS) -Fu$(RTL_USER_DIRECTORY) -FU$(RTL_USER_DIRECTORY) rtl/fpc/buildrtl.pp
	$(TARGET_FPC) $(USER_RTL_FLAGS) -Fu$(RTL_USER_DIRECTORY) -FU$(RTL_USER_DIRECTORY) rtl/fpc/si_prc.pas
	$(TARGET_FPC) $(USER_RTL_FLAGS) -Fu$(RTL_USER_DIRECTORY) -FU$(RTL_USER_DIRECTORY) rtl/fpc/si_dll.pas
	$(TARGET_FPC) $(USER_RTL_FLAGS) -Fu$(RTL_USER_DIRECTORY) -FU$(RTL_USER_DIRECTORY) rtl/fpc/heaptrc.pp
	@rm -f $(RTL_USER_DIRECTORY)/buildrtl.o
ifeq ($(ARCH),arm64)
	$(OBJCOPY) --redefine-sym FPC_THROWFPUEXCEPTION=FPC_THROWFPUEXCEPTION_RAISE $(RTL_USER_DIRECTORY)/system.o
	$(TARGET_AS) -o $(RTL_USER_DIRECTORY)/FloatCheck.o rtl/fpc/FloatCheck.aarch64.s
endif

# libsystem: the runtime library (System, SysUtils, Classes, ...), the
# shared runtime units and Sys.*.
$(SYSTEM_LIBRARY): $(RTL_USER_DIRECTORY)/si_prc.ppu $(wildcard userland/lib/system/*.pas) \
		shared/Runtime.Memory.pas shared/Runtime.Text.pas shared/Runtime.Time.pas shared/Abi.SystemCalls.pas \
		shared/AddressSelection.pas shared/SerialLineSettings.pas shared/Abi.Graphics.pas \
		shared/CharacterColumns.pas shared/DriverRings.pas shared/SensorOrientation.pas $(wildcard shared/Abi.*.inc) \
		shared/PendingBluetoothAbi.pas shared/PendingBluetoothAbi.inc
	@rm -rf $(SYSTEM_LIBRARY_OBJECTS)
	@mkdir -p $(SYSTEM_LIBRARY_OBJECTS) $(USER_LIBRARY_OUTPUT)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fushared -Fuuserland/lib/system \
		-FU$(SYSTEM_LIBRARY_OBJECTS) userland/lib/system/Sys.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libsystem.so -o $@ \
		$(SYSTEM_LIBRARY_OBJECTS)/*.o $(filter-out %/si_prc.o %/si_dll.o %/heaptrc.o,$(wildcard $(RTL_USER_DIRECTORY)/*.o))

# libcryptography: hashes, checksums, ciphers and random numbers.
$(CRYPTO_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/cryptography/*.pas)
	@rm -rf $(CRYPTO_LIBRARY_OBJECTS)
	@mkdir -p $(CRYPTO_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/cryptography \
		-FU$(CRYPTO_LIBRARY_OBJECTS) userland/lib/cryptography/Crypto.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcryptography.so -o $@ \
		$(CRYPTO_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libcoreutils: helpers shared by the command line tools.
$(CORE_LIBRARY): $(CRYPTO_LIBRARY) $(wildcard userland/lib/coreutils/*.pas)
	@rm -rf $(CORE_LIBRARY_OBJECTS)
	@mkdir -p $(CORE_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fuuserland/lib/coreutils -FU$(CORE_LIBRARY_OBJECTS) userland/lib/coreutils/Util.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcoreutils.so -o $@ \
		$(CORE_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcryptography -lsystem

# libaudio: the sound device, WAV files and tone synthesis.
$(AUDIO_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/audio/*.pas)
	@rm -rf $(AUDIO_LIBRARY_OBJECTS)
	@mkdir -p $(AUDIO_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/audio \
		-FU$(AUDIO_LIBRARY_OBJECTS) userland/lib/audio/Audio.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libaudio.so -o $@ \
		$(AUDIO_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libav1: the AV1 video decoder, libmedia's AV1 TVideoDecoder.
$(AV1_LIBRARY): $(SYSTEM_LIBRARY) $(MEDIA_LIBRARY) $(wildcard userland/lib/av1/*.pas) $(wildcard userland/lib/av1/*.inc)
	@rm -rf $(AV1_LIBRARY_OBJECTS)
	@mkdir -p $(AV1_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) \
		-Fuuserland/lib/av1 -Fiuserland/lib/av1 -FU$(AV1_LIBRARY_OBJECTS) userland/lib/av1/Av1.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libav1.so -o $@ \
		$(AV1_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lmedia -lsystem

# libmedia: decoded frames, the containers (WAV, FLAC, Ogg, Matroska and
# WebM, MP4, MP3), the audio decoders (FLAC, Vorbis, Opus, MP3), the video
# decoder registry, resampling and channel mixing.
$(MEDIA_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/media/*.pas) $(wildcard userland/lib/media/*.inc)
	@rm -rf $(MEDIA_LIBRARY_OBJECTS)
	@mkdir -p $(MEDIA_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/media \
		-Fiuserland/lib/media -FU$(MEDIA_LIBRARY_OBJECTS) userland/lib/media/Media.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libmedia.so -o $@ \
		$(MEDIA_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libvideo: the VP8 and VP9 decoders (bit exact with libvpx, on worker
# threads), registered as libmedia video decoders by Video.MediaDecoders.
$(VIDEO_LIBRARY): $(MEDIA_LIBRARY) $(wildcard userland/lib/video/*.pas)
	@rm -rf $(VIDEO_LIBRARY_OBJECTS)
	@mkdir -p $(VIDEO_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) \
		-Fuuserland/lib/video -FU$(VIDEO_LIBRARY_OBJECTS) userland/lib/video/Video.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libvideo.so -o $@ \
		$(VIDEO_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lmedia -lsystem

# libwebmedia: media playback for libweb's audio and video elements (the
# players over libmedia, the decoders of libvideo and libav1, sound through
# libaudio), registered as libweb's media backend.
$(WEBMEDIA_LIBRARY): $(WEB_LIBRARY) $(MEDIA_LIBRARY) $(VIDEO_LIBRARY) $(AV1_LIBRARY) $(AUDIO_LIBRARY) \
		$(wildcard userland/lib/webmedia/*.pas)
	@rm -rf $(WEBMEDIA_LIBRARY_OBJECTS)
	@mkdir -p $(WEBMEDIA_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) \
		-Fu$(VIDEO_LIBRARY_OBJECTS) -Fu$(AV1_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) -Fu$(WEB_LIBRARY_OBJECTS) \
		-Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(CSS_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) \
		-Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) \
		-Fuuserland/lib/webmedia -FU$(WEBMEDIA_LIBRARY_OBJECTS) userland/lib/webmedia/WebMedia.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwebmedia.so -o $@ \
		$(WEBMEDIA_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lweb -lav1 -lvideo -lmedia -laudio -limage -lsystem

# libdrawing: surfaces, clipping regions and drawing on them.
$(DRAWING_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/drawing/*.pas)
	@rm -rf $(DRAWING_LIBRARY_OBJECTS)
	@mkdir -p $(DRAWING_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fuuserland/lib/drawing \
		-FU$(DRAWING_LIBRARY_OBJECTS) userland/lib/drawing/Drawing.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libdrawing.so -o $@ \
		$(DRAWING_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libimage: images (pixels, frames, colour profile, metadata) and the
# formats they are read from and written to.
$(IMAGE_LIBRARY): $(DRAWING_LIBRARY) $(COMPRESSION_LIBRARY) $(wildcard userland/lib/image/*.pas)
	@rm -rf $(IMAGE_LIBRARY_OBJECTS)
	@mkdir -p $(IMAGE_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fuuserland/lib/image -FU$(IMAGE_LIBRARY_OBJECTS) \
		userland/lib/image/Image.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libimage.so -o $@ \
		$(IMAGE_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcompression -ldrawing -lsystem

# libfont: bitmap and TrueType fonts, picked by point size and DPI;
# measuring and drawing UTF-8 text.
$(FONT_LIBRARY): $(DRAWING_LIBRARY) $(wildcard userland/lib/font/*.pas)
	@rm -rf $(FONT_LIBRARY_OBJECTS)
	@mkdir -p $(FONT_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fuuserland/lib/font -FU$(FONT_LIBRARY_OBJECTS) userland/lib/font/Font.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libfont.so -o $@ \
		$(FONT_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ldrawing -lsystem

# libconfiguration: settings, the user's over the system's, in files.
$(CONFIGURATION_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/configuration/*.pas) \
		userland/system/printservice/Print.Client.pas userland/system/printservice/Print.Protocol.pas
	@rm -rf $(CONFIGURATION_LIBRARY_OBJECTS)
	@mkdir -p $(CONFIGURATION_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/configuration \
		-Fuuserland/system/printservice -FU$(CONFIGURATION_LIBRARY_OBJECTS) userland/lib/configuration/Configuration.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libconfiguration.so -o $@ \
		$(CONFIGURATION_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libtls: a TLS 1.3 and 1.2 client with X.509 certificate checking, and a
# TLS 1.2 server (EAP servers).
$(TLS_LIBRARY): $(CRYPTO_LIBRARY) $(wildcard userland/lib/tls/*.pas)
	@rm -rf $(TLS_LIBRARY_OBJECTS)
	@mkdir -p $(TLS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fuuserland/lib/tls -FU$(TLS_LIBRARY_OBJECTS) userland/lib/tls/Tls.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libtls.so -o $@ \
		$(TLS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcryptography -lsystem

# libquic: QUIC (RFC 9000-9002), QPACK and HTTP/3, over libtls's QUIC mode;
# on libhttp for HPACK's Huffman code, header fields and the connection
# class its HTTP/3 connections plug into.
$(QUIC_LIBRARY): $(TLS_LIBRARY) $(HTTP_LIBRARY) $(wildcard userland/lib/quic/*.pas)
	@rm -rf $(QUIC_LIBRARY_OBJECTS)
	@mkdir -p $(QUIC_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fuuserland/lib/quic \
		-FU$(QUIC_LIBRARY_OBJECTS) userland/lib/quic/Quic.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libquic.so -o $@ \
		$(QUIC_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lhttp -ltls -lcompression -lcryptography -lsystem
# libhttp: the URL Standard and an HTTP/1.1 and HTTP/2 client (cookies,
# cache, authentication, content decoding) over libtls and libcompression.
$(HTTP_LIBRARY): $(TLS_LIBRARY) $(COMPRESSION_LIBRARY) $(wildcard userland/lib/http/*.pas)
	@rm -rf $(HTTP_LIBRARY_OBJECTS)
	@mkdir -p $(HTTP_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fuuserland/lib/http -FU$(HTTP_LIBRARY_OBJECTS) \
		userland/lib/http/Http.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libhttp.so -o $@ \
		$(HTTP_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ltls -lcompression -lcryptography -lsystem

# libssh: the SSH protocol, the server's side (transport, key exchange,
# host keys, user authentication, channels).
$(SSH_LIBRARY): $(CRYPTO_LIBRARY) $(wildcard userland/lib/ssh/*.pas)
	@rm -rf $(SSH_LIBRARY_OBJECTS)
	@mkdir -p $(SSH_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fuuserland/lib/ssh -FU$(SSH_LIBRARY_OBJECTS) userland/lib/ssh/Ssh.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libssh.so -o $@ \
		$(SSH_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcryptography -lsystem

# libcss: the style engine (CSS syntax, selectors, values, the cascade,
# computed styles); it knows no document model (an element adapter).
$(CSS_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/css/*.pas)
	@rm -rf $(CSS_LIBRARY_OBJECTS)
	@mkdir -p $(CSS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/css \
		-FU$(CSS_LIBRARY_OBJECTS) userland/lib/css/Css.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcss.so -o $@ \
		$(CSS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# liblogging: the log service's journals (segments with their indexes,
# rotation, retention, torn records skipped), the filters readers ask
# with, records as text, JSON and CSV, and the service's client.
$(LOGGING_LIBRARY): $(CRYPTO_LIBRARY) $(JSON_LIBRARY) $(wildcard userland/lib/logging/*.pas)
	@rm -rf $(LOGGING_LIBRARY_OBJECTS)
	@mkdir -p $(LOGGING_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(JSON_LIBRARY_OBJECTS) -Fuuserland/lib/logging -FU$(LOGGING_LIBRARY_OBJECTS) \
		userland/lib/logging/Logging.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname liblogging.so -o $@ \
		$(LOGGING_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ljson -lcryptography -lsystem

# libwireless: Wi-Fi security (userland/lib/wireless, units Wpa.*): RSN
# keys and EAPOL-Key frames, the 4-way and group handshakes, SAE and OWE,
# for the wireless service and the simulated access points.
$(WIRELESS_LIBRARY): $(CRYPTO_LIBRARY) $(TLS_LIBRARY) $(wildcard userland/lib/wireless/*.pas)
	@rm -rf $(WIRELESS_LIBRARY_OBJECTS)
	@mkdir -p $(WIRELESS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fuuserland/lib/wireless -FU$(WIRELESS_LIBRARY_OBJECTS) \
		userland/lib/wireless/Wpa.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwireless.so -o $@ \
		$(WIRELESS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ltls -lcryptography -lsystem

# libjson: JSON read strictly or with the JSONC options, into a document
# model, pulled token by token or pushed in pieces; the streaming writer;
# JSON Pointer, Patch and Merge Patch; RTTI mapping of objects.
$(JSON_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/json/*.pas)
	@rm -rf $(JSON_LIBRARY_OBJECTS)
	@mkdir -p $(JSON_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/json \
		-FU$(JSON_LIBRARY_OBJECTS) userland/lib/json/Json.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libjson.so -o $@ \
		$(JSON_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libdevices: the machine's devices as a tree (PCI, USB, ACPI and device
# tree, I2C, displays, USB4, class devices, interrupts) read from the
# hardware data, its views, JSON and text, and the hardware report.
$(DEVICES_LIBRARY): $(CORE_LIBRARY) $(JSON_LIBRARY) $(wildcard userland/lib/devices/*.pas)
	@rm -rf $(DEVICES_LIBRARY_OBJECTS)
	@mkdir -p $(DEVICES_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(CORE_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) -Fuuserland/lib/devices \
		-FU$(DEVICES_LIBRARY_OBJECTS) userland/lib/devices/Devices.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libdevices.so -o $@ \
		$(DEVICES_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ljson -lcoreutils -lcryptography -lsystem

# libdriver: what user-mode drivers are built on (the device bus over a
# grant, recorded or replayed; the driver object layer; the request
# stream and the host's dispatcher). The kernel's MMC/SD core
# (kernel/drivers/mmc, Io.MmcCardRegisters) is built into it with
# DRIVER_LIBRARY, over Driver.MmcPlatform; the modelled PCI function
# (Driver.PciModel, with the kernel's configuration policy,
# Relay.PciPolicy) for test drivers on a model, such as rtsxtest.
DRIVER_LIBRARY_MMC_SOURCES := $(filter-out %/Drivers.Mmc.Block.pas,$(wildcard kernel/drivers/mmc/Drivers.Mmc.*.pas)) \
	kernel/io/Io.MmcCardRegisters.pas
$(DRIVER_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/driver/*.pas) $(DRIVER_LIBRARY_MMC_SOURCES) \
		kernel/relay/Relay.PciPolicy.pas
	@rm -rf $(DRIVER_LIBRARY_OBJECTS)
	@mkdir -p $(DRIVER_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -dDRIVER_LIBRARY -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) \
		-Fuuserland/lib/driver -Fukernel/drivers/mmc -Fukernel/io -Fukernel/relay \
		-FU$(DRIVER_LIBRARY_OBJECTS) userland/lib/driver/Driver.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libdriver.so -o $@ \
		$(DRIVER_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# Each user-mode driver package, userland/lib/drivers/<name>/: its
# library, library.pas (or <name>.pas; a Free Pascal "library" exporting
# driver_create), built with libdriver and the pure protocol units the
# kernel's builds of dual-mode drivers share (kernel/drivers/gamepads,
# Drivers.QmkVia), and its manifest, driver.toml, copied beside it as
# <name>.toml (installed as /lib/drivers/<name>/driver.toml).
# kernel/io for Drivers.UsbFunctionInterfaces (a pure parser, in the
# kernel's core since the relay's streams parse with it), which usb-video's
# Drivers.UvcMetadata and the isochronous test driver use.
DRIVER_SHARED_UNITS := -Fukernel/drivers/gamepads -Fukernel/drivers/usb -Fukernel/drivers/hid -Fukernel/io
# The print service's protocol, which the USB printer driver speaks.
DRIVER_EXTRA_UNITS_usb-printer := -Fuuserland/system/printservice
$(USER_DRIVER_OUTPUT)/usb-printer.so: $(wildcard userland/system/printservice/Print.Protocol.pas)
# The smart card service's messages, which the CCID reader driver
# speaks.
DRIVER_EXTRA_UNITS_usb-ccid := -Fuuserland/system/smartcardservice
$(USER_DRIVER_OUTPUT)/usb-ccid.so: $(wildcard userland/system/smartcardservice/Smartcard.Messages.pas)
# The fingerprint service's messages, which the Goodix reader's driver
# speaks.
DRIVER_EXTRA_UNITS_goodix-fingerprint := -Fuuserland/system/fingerprintservice
$(USER_DRIVER_OUTPUT)/goodix-fingerprint.so: $(wildcard userland/system/fingerprintservice/Fingerprint.Messages.pas)
# The HID sensor hub's descriptor parsing and sensor units, shared with
# the kernel's build (a change there, such as the power states' values,
# must rebuild the user-mode driver too).
$(USER_DRIVER_OUTPUT)/hid-sensor-hub.so: kernel/drivers/hid/Drivers.HidSensors.pas \
	kernel/drivers/hid/Drivers.HidFieldTable.pas
# The card reader's test driver: rtsx-pci's units on the reader model.
DRIVER_EXTRA_UNITS_rtsxtest := -Fuuserland/lib/drivers/rtsx-pci
$(USER_DRIVER_OUTPUT)/rtsxtest.so: $(wildcard userland/lib/drivers/rtsx-pci/*.pas)
$(USER_DRIVER_OUTPUT)/%.so: $(DRIVER_LIBRARY) $$(wildcard userland/lib/drivers/$$*/*.pas) $$(wildcard userland/lib/drivers/$$*/driver.toml)
	@rm -rf $(USER_BUILD_DIRECTORY)/drivers/$*
	@mkdir -p $(USER_BUILD_DIRECTORY)/drivers/$* $(USER_DRIVER_OUTPUT)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRIVER_LIBRARY_OBJECTS) \
		$(DRIVER_SHARED_UNITS) $(DRIVER_EXTRA_UNITS_$*) \
		-Fuuserland/lib/drivers/$* -FU$(USER_BUILD_DIRECTORY)/drivers/$* -FE$(USER_BUILD_DIRECTORY)/drivers/$* \
		$(firstword $(wildcard userland/lib/drivers/$*/library.pas) userland/lib/drivers/$*/$*.pas)
	@if [ -f userland/lib/drivers/$*/driver.toml ]; then cp userland/lib/drivers/$*/driver.toml $(USER_DRIVER_OUTPUT)/$*.toml; fi
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname $*.so -init FPC_SHARED_LIB_START -fini FPC_LIB_EXIT \
		-o $@ $(USER_BUILD_DIRECTORY)/drivers/$*/*.o $(RTL_USER_DIRECTORY)/si_dll.o -L$(USER_LIBRARY_OUTPUT) -ldriver -lsystem

# libwasm: the WebAssembly engine (decoder, validator, compiler to slot
# code, interpreter, store and instantiation); nothing links it yet.
$(WASM_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/wasm/*.pas) $(wildcard userland/lib/wasm/*.inc)
	@rm -rf $(WASM_LIBRARY_OBJECTS)
	@mkdir -p $(WASM_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/wasm \
		-Fiuserland/lib/wasm -FU$(WASM_LIBRARY_OBJECTS) userland/lib/wasm/Wasm.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwasm.so -o $@ \
		$(WASM_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libsvg: SVG documents (XML, styling with libcss), their rendering with
# libdrawing (text with libfont, images with libimage) and SVG as a
# scalable image in libimage's codec registry.
$(SVG_LIBRARY): $(CSS_LIBRARY) $(FONT_LIBRARY) $(IMAGE_LIBRARY) $(wildcard userland/lib/svg/*.pas)
	@rm -rf $(SVG_LIBRARY_OBJECTS)
	@mkdir -p $(SVG_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CSS_LIBRARY_OBJECTS) \
		-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fuuserland/lib/svg -FU$(SVG_LIBRARY_OBJECTS) userland/lib/svg/Svg.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libsvg.so -o $@ \
		$(SVG_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcss -lfont -limage -lcompression -ldrawing -lsystem

# libpdf: PDF documents (parsing with repair, filters, the standard security
# handler with libcryptography), their fonts (libfont's outlines), images
# (JPEG through libimage, JPEG 2000 and JBIG2 of its own) and rendering
# with libdrawing's rasterizer, text extraction and navigation.
$(PDF_LIBRARY): $(FONT_LIBRARY) $(IMAGE_LIBRARY) $(CRYPTO_LIBRARY) $(wildcard userland/lib/pdf/*.pas) \
		$(wildcard userland/lib/pdf/*.inc)
	@rm -rf $(PDF_LIBRARY_OBJECTS)
	@mkdir -p $(PDF_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
		-Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(CRYPTO_LIBRARY_OBJECTS) -Fuuserland/lib/pdf -FU$(PDF_LIBRARY_OBJECTS) userland/lib/pdf/Pdf.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libpdf.so -o $@ \
		$(PDF_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lfont -limage -lcompression -lcryptography -ldrawing -lsystem

# libweb: the browser engine (encodings, the HTML parser, the DOM, the event
# loop, fetching through libhttp, loading and navigation, styling, layout,
# painting and the script bindings). Its tables (atoms, encodings, named
# character references) are generated from userland/lib/web/data by
# make-tables.py, the binding tables from userland/lib/web/bindings/*.webidl
# by make-bindings.py.
WEB_GENERATED := $(USER_BUILD_DIRECTORY)/web-generated
WEB_TABLE_SOURCES := userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt) \
	userland/lib/web/make-bindings.py $(wildcard userland/lib/web/bindings/*.webidl) \
	$(wildcard userland/lib/web/platform/*.js)

$(WEB_GENERATED)/.generated: $(WEB_TABLE_SOURCES)
	@rm -rf $(WEB_GENERATED)
	@mkdir -p $(WEB_GENERATED)
	python3 -B userland/lib/web/make-tables.py $(WEB_GENERATED)
	python3 -B userland/lib/web/make-bindings.py $(WEB_GENERATED)
	@touch $@

$(WEB_LIBRARY): $(SYSTEM_LIBRARY) $(JAVASCRIPT_LIBRARY) $(WASM_LIBRARY) $(HTTP_LIBRARY) $(CSS_LIBRARY) $(FONT_LIBRARY) $(DRAWING_LIBRARY) $(IMAGE_LIBRARY) \
		$(SVG_LIBRARY) \
		$(WEB_GENERATED)/.generated $(wildcard userland/lib/web/*.pas) $(wildcard userland/lib/web/*.inc)
	@rm -rf $(WEB_LIBRARY_OBJECTS)
	@mkdir -p $(WEB_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(CSS_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) \
		-Fuuserland/lib/web -Fi$(WEB_GENERATED) -FU$(WEB_LIBRARY_OBJECTS) userland/lib/web/Web.Contents.pas
	@# The bindings' units use each other in a cycle: compiled again from
	@# the script units' entry, the ones built against an earlier state of
	@# another are rebuilt, so programs using them find them consistent.
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(CSS_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) \
		-Fuuserland/lib/web -Fi$(WEB_GENERATED) -FU$(WEB_LIBRARY_OBJECTS) userland/lib/web/Web.Script.PageScripting.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libweb.so -o $@ \
		$(WEB_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ljavascript -lwasm -lhttp -lsvg -lcss -lfont -limage -ldrawing -ltls -lcompression \
		-lcryptography -lsystem

# libwebipc: the browser's protocol between its process and its content
# processes (messages, pieces, channel endpoints, shared surfaces).
$(WEBIPC_LIBRARY): $(SYSTEM_LIBRARY) $(DRAWING_LIBRARY) $(wildcard userland/lib/webipc/*.pas)
	@rm -rf $(WEBIPC_LIBRARY_OBJECTS)
	@mkdir -p $(WEBIPC_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fuuserland/lib/webipc -FU$(WEBIPC_LIBRARY_OBJECTS) userland/lib/webipc/WebIpc.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwebipc.so -o $@ \
		$(WEBIPC_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ldrawing -lsystem

# libcontentblocking: the browser's content blocker (uBlock Origin's
# filter syntax): list compiler, filter images and their matchers.
$(CONTENTBLOCKING_LIBRARY): $(JAVASCRIPT_LIBRARY) $(HTTP_LIBRARY) $(wildcard userland/lib/contentblocking/*.pas)
	@rm -rf $(CONTENTBLOCKING_LIBRARY_OBJECTS)
	@mkdir -p $(CONTENTBLOCKING_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) \
		-Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fuuserland/lib/contentblocking -FU$(CONTENTBLOCKING_LIBRARY_OBJECTS) \
		userland/lib/contentblocking/ContentBlocking.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcontentblocking.so -o $@ \
		$(CONTENTBLOCKING_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -ljavascript -lhttp -lsystem

# The content blocker's filters (/lib/contentblocking): the catalogue of
# lists, and the default lists whose licences allow it, downloaded by make
# filter-lists into FILTER_LIST_DIRECTORY (never into this repository),
# compiled on the build machine into default-filters.image with their
# licence notes and the Public Suffix List. Without a download only the
# catalogue goes (the browser then fetches the lists itself).
# (The variables are set with the libraries' names above.)

$(CONTENT_BLOCKING_COMPILER): tools/ContentBlockingCompile/ContentBlockingCompile.pas \
		$(wildcard userland/lib/contentblocking/*.pas) userland/lib/http/Http.PublicSuffixes.pas \
		$(wildcard userland/lib/javascript/*.pas)
	@mkdir -p build/tools/content-blocking-compile-units
	$(HOST_FPC) -B -Mobjfpc -O2 $(HOST_TOOL_FLAGS) -vew -Fuuserland/lib/contentblocking -Fuuserland/lib/javascript -Fuuserland/lib/http \
		-FUbuild/tools/content-blocking-compile-units -o$@ tools/ContentBlockingCompile/ContentBlockingCompile.pas

$(CONTENT_BLOCKING_STAMP): $(CONTENT_BLOCKING_COMPILER) $(CONTENT_BLOCKING_CATALOGUE) \
		$(wildcard $(FILTER_LIST_DIRECTORY)/*.txt) $(wildcard $(UBLOCK_SOURCES)/src/js/resources/*.js)
	@mkdir -p $(CONTENT_BLOCKING_OUTPUT)
	$(CONTENT_BLOCKING_COMPILER) $(CONTENT_BLOCKING_CATALOGUE) $(FILTER_LIST_DIRECTORY) $(CONTENT_BLOCKING_OUTPUT) LICENSE \
		$(UBLOCK_SOURCES)
	@touch $@

# The time zone database, copied from the build machine (see
# TIME_ZONE_SOURCE): a warning, not a failure, when it has none.
$(TIME_ZONE_STAMP): $(wildcard $(addprefix $(TIME_ZONE_SOURCE)/,$(TIME_ZONE_FILES)))
	@rm -rf $(TIME_ZONE_OUTPUT)
	@mkdir -p $(TIME_ZONE_OUTPUT)
	@if [ -f $(TIME_ZONE_SOURCE)/tzdata.zi ]; then \
		for file in $(TIME_ZONE_FILES); do \
			if [ -f $(TIME_ZONE_SOURCE)/$$file ]; then cp $(TIME_ZONE_SOURCE)/$$file $(TIME_ZONE_OUTPUT)/; fi; \
		done; \
		if [ -n "$(TIME_ZONE_LICENSE)" ]; then cp $(TIME_ZONE_LICENSE) $(TIME_ZONE_OUTPUT)/LICENSE; \
		else echo "The tz code and data are in the public domain (https://www.iana.org/time-zones)." > $(TIME_ZONE_OUTPUT)/LICENSE; fi; \
		echo "time zones: $$(head -n 1 $(TIME_ZONE_OUTPUT)/tzdata.zi) from $(TIME_ZONE_SOURCE)"; \
	else \
		echo "warning: no $(TIME_ZONE_SOURCE)/tzdata.zi: the system uses its built-in time zones"; \
	fi
	@touch $@

# libpdf's predefined CMaps (/lib/pdf/cmaps): Adobe's cmap-resources,
# downloaded by make pdf-cmaps into CMAP_RESOURCES (never into this
# repository), or poppler-data's copy when the build machine has it and
# there is no download; compiled on the build machine into compact CMaps
# (tools/CMapCompile, Pdf.CompactCMaps) with the CID to Unicode maps of
# the collections, and installed with their licence. Without either the
# folder stays empty (Identity-H and -V are built in).
$(CMAP_COMPILER): $(wildcard tools/CMapCompile/*.pas) $(wildcard userland/lib/pdf/*.pas) $(wildcard userland/lib/pdf/*.inc) \
		$(wildcard userland/lib/compression/*.pas)
	@mkdir -p build/tools/cmap-compile-units
	$(HOST_FPC) -B -Mobjfpc -O2 $(HOST_TOOL_FLAGS) -vew -Futools/CMapCompile -Fuuserland/lib/pdf -Fuuserland/lib/compression \
		-Fuuserland/lib/cryptography -Fuuserland/lib/image -Fuuserland/lib/font -Fuuserland/lib/drawing \
		-Fushared -Fishared -FUbuild/tools/cmap-compile-units -o$@ tools/CMapCompile/CMapCompile.pas

$(PDF_CMAP_STAMP): $(CMAP_COMPILER) $(foreach source,$(CMAP_SOURCES),$(if $(filter %.txt,$(source)),$(source),$(wildcard $(source)/*)))
	@rm -rf $(PDF_CMAP_OUTPUT)
	@mkdir -p $(PDF_CMAP_OUTPUT)
ifneq ($(CMAP_SOURCES),)
	$(CMAP_COMPILER) $(PDF_CMAP_OUTPUT) $(CMAP_SOURCES)
	$(if $(CMAP_LICENSE),cp $(CMAP_LICENSE) $(PDF_CMAP_OUTPUT)/LICENSE)
	$(if $(CMAP_MANIFEST),cp $(CMAP_MANIFEST) $(PDF_CMAP_OUTPUT)/MANIFEST)
endif
	@touch $@

# libwebview: TWebView, the control that shows web pages (libweb in a
# libcontrols control), for the browser and any program.
$(WEBVIEW_LIBRARY): $(WEB_LIBRARY) $(CONTROLS_LIBRARY) $(WEBIPC_LIBRARY) $(CONTENTBLOCKING_LIBRARY) $(PDF_LIBRARY) $(wildcard userland/lib/webview/*.pas) \
		$(wildcard userland/lib/webview/*.inc)
	@rm -rf $(WEBVIEW_LIBRARY_OBJECTS)
	@mkdir -p $(WEBVIEW_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) \
		-Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(CSS_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) -Fu$(PDF_LIBRARY_OBJECTS) \
		-Fu$(WEB_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
		-Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(WEBIPC_LIBRARY_OBJECTS) -Fu$(CONTENTBLOCKING_LIBRARY_OBJECTS) -Fi$(WEB_GENERATED) \
		-Fuuserland/lib/webview -FU$(WEBVIEW_LIBRARY_OBJECTS) userland/lib/webview/WebView.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwebview.so -o $@ \
		$(WEBVIEW_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lweb -lwebipc -lcontentblocking -lpdf -lsvg -ljavascript -lwasm -lcontrols -lwindowing -lconfiguration -lhttp \
		-lcss -lfont -limage -ldrawing -ltls -lcompression -lcryptography -lsystem

# libjavascript: the ECMAScript engine (Js.*) and its embedding API.
$(JAVASCRIPT_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/javascript/*.pas)
	@rm -rf $(JAVASCRIPT_LIBRARY_OBJECTS)
	@mkdir -p $(JAVASCRIPT_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/javascript \
		-FU$(JAVASCRIPT_LIBRARY_OBJECTS) userland/lib/javascript/Js.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libjavascript.so -o $@ \
		$(JAVASCRIPT_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libcompression: deflate compression and decompression, the zlib and
# gzip wrappers and their checksums, brotli and Zstandard decompression.
$(COMPRESSION_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/compression/*.pas) \
		$(wildcard userland/lib/compression/*.inc)
	@rm -rf $(COMPRESSION_LIBRARY_OBJECTS)
	@mkdir -p $(COMPRESSION_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/compression \
		-FU$(COMPRESSION_LIBRARY_OBJECTS) userland/lib/compression/Compression.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcompression.so -o $@ \
		$(COMPRESSION_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libpartitions: partition tables (GPT, MBR) read, edited and written,
# over a disk of the system (Sys.Disks) or an image; its CRC-32 is
# libcompression's.
$(PARTITIONS_LIBRARY): $(COMPRESSION_LIBRARY) $(wildcard userland/lib/partitions/*.pas)
	@rm -rf $(PARTITIONS_LIBRARY_OBJECTS)
	@mkdir -p $(PARTITIONS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fuuserland/lib/partitions -FU$(PARTITIONS_LIBRARY_OBJECTS) userland/lib/partitions/Partitions.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libpartitions.so -o $@ \
		$(PARTITIONS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcompression -lsystem

# libarchive: reading zip, tar and tar.gz files, writing zip files,
# extracting and browsing them (over libcompression).
$(ARCHIVE_LIBRARY): $(COMPRESSION_LIBRARY) $(wildcard userland/lib/archive/*.pas)
	@rm -rf $(ARCHIVE_LIBRARY_OBJECTS)
	@mkdir -p $(ARCHIVE_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fuuserland/lib/archive -FU$(ARCHIVE_LIBRARY_OBJECTS) userland/lib/archive/Archive.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libarchive.so -o $@ \
		$(ARCHIVE_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcompression -lsystem

# libformatting: making ext4, FAT12/16/32 and exFAT file systems on a
# disk, a partition or an image file, and how far a volume could shrink
# or grow (mkfs; the installer).
$(FORMATTING_LIBRARY): $(SYSTEM_LIBRARY) $(PARTITIONS_LIBRARY) $(wildcard userland/lib/formatting/*.pas)
	@rm -rf $(FORMATTING_LIBRARY_OBJECTS)
	@mkdir -p $(FORMATTING_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(PARTITIONS_LIBRARY_OBJECTS) -Fuuserland/lib/formatting \
		-FU$(FORMATTING_LIBRARY_OBJECTS) userland/lib/formatting/Formatting.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libformatting.so -o $@ \
		$(FORMATTING_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lpartitions -lcompression -lsystem

# libinstallation: an installation of the running system onto a disk
# from a plan (partitioning, formatting, the copy, the boot files and
# entry, fstab, settings, the user); setup and the installer.
$(INSTALLATION_LIBRARY): $(FORMATTING_LIBRARY) $(CONFIGURATION_LIBRARY) $(CORE_LIBRARY) $(DEVICES_LIBRARY) \
		$(wildcard userland/lib/installation/*.pas)
	@rm -rf $(INSTALLATION_LIBRARY_OBJECTS)
	@mkdir -p $(INSTALLATION_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(CORE_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(PARTITIONS_LIBRARY_OBJECTS) -Fu$(FORMATTING_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) \
		-Fu$(DEVICES_LIBRARY_OBJECTS) -Fuuserland/lib/installation \
		-FU$(INSTALLATION_LIBRARY_OBJECTS) userland/lib/installation/Installation.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libinstallation.so -o $@ \
		$(INSTALLATION_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lformatting -lpartitions -lconfiguration \
		-lcompression -ldevices -ljson -lcoreutils -lcryptography -lsystem

# libxml: XML 1.0 and Namespaces in XML (a pull reader, SAX and a DOM
# over one parser; push parsing, encodings, DTDs and validation, limits
# against hostile documents), a streaming writer, Canonical XML and
# XPath 1.0.
$(XML_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/xml/*.pas)
	@rm -rf $(XML_LIBRARY_OBJECTS)
	@mkdir -p $(XML_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/xml \
		-FU$(XML_LIBRARY_OBJECTS) userland/lib/xml/Xml.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libxml.so -o $@ \
		$(XML_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# libwindowing: the display server's protocol and windows for programs.
$(WINDOWING_LIBRARY): $(FONT_LIBRARY) $(CONFIGURATION_LIBRARY) $(wildcard userland/lib/windowing/*.pas)
	@rm -rf $(WINDOWING_LIBRARY_OBJECTS)
	@mkdir -p $(WINDOWING_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fuuserland/lib/windowing \
		-FU$(WINDOWING_LIBRARY_OBJECTS) userland/lib/windowing/Windowing.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libwindowing.so -o $@ \
		$(WINDOWING_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lconfiguration -lfont -ldrawing -lsystem

# libcontrols: controls, control windows and dialogs.
# Pictures (picture boxes, image lists) come from libimage.
$(CONTROLS_LIBRARY): $(WINDOWING_LIBRARY) $(IMAGE_LIBRARY) $(wildcard userland/lib/controls/*.pas)
	@rm -rf $(CONTROLS_LIBRARY_OBJECTS)
	@mkdir -p $(CONTROLS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) \
		-Fuuserland/lib/controls -FU$(CONTROLS_LIBRARY_OBJECTS) userland/lib/controls/Controls.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcontrols.so -o $@ \
		$(CONTROLS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lwindowing -lconfiguration -lfont -limage \
		-lcompression -ldrawing -lsystem

# libsystempanels: what the Control Panel and the task manager share - the
# processors' layout and its drawing, scheduling groups, the affinity and
# real-time dialogs, changes made as an administrator.
$(SYSTEM_PANELS_LIBRARY): $(CONTROLS_LIBRARY) $(CORE_LIBRARY) $(wildcard userland/lib/systempanels/*.pas)
	@rm -rf $(SYSTEM_PANELS_LIBRARY_OBJECTS)
	@mkdir -p $(SYSTEM_PANELS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(CRYPTO_LIBRARY_OBJECTS) \
		-Fu$(CORE_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
		-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
		-Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) -Fuuserland/lib/systempanels \
		-FU$(SYSTEM_PANELS_LIBRARY_OBJECTS) userland/lib/systempanels/SystemPanels.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libsystempanels.so -o $@ \
		$(SYSTEM_PANELS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcontrols -lwindowing -lconfiguration -lfont \
		-limage -lcompression -ldrawing -lcoreutils -lcryptography -lsystem

# libcards: what the card games share - cards and shuffling, faces and
# backs drawn from vectors, the table they are dealt on, dragging and
# gliding cards, the card back dialog.
$(CARDS_LIBRARY): $(CONTROLS_LIBRARY) $(wildcard userland/lib/cards/*.pas)
	@rm -rf $(CARDS_LIBRARY_OBJECTS)
	@mkdir -p $(CARDS_LIBRARY_OBJECTS)
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
		-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
		-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
		-Fuuserland/lib/cards -FU$(CARDS_LIBRARY_OBJECTS) userland/lib/cards/Cards.Contents.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libcards.so -o $@ \
		$(CARDS_LIBRARY_OBJECTS)/*.o -L$(USER_LIBRARY_OUTPUT) -lcontrols -lwindowing -lconfiguration -lfont \
		-limage -lcompression -ldrawing -lsystem

$(SYSTEM_FONTS_STAMP):
	@test -f $(TERMINUS_LICENSE) || { echo "The Terminus licence is needed in $(TERMINUS_LICENSE) (set TERMINUS_LICENSE)"; exit 1; }
	@mkdir -p $(SYSTEM_FONT_DIRECTORY)
	@for size in $(TERMINUS_SIZES); do for weight in n b; do \
		source=$(TERMINUS_DIRECTORY)ter-v$$size$$weight.psf.gz; \
		if [ -f $$source ]; then zcat $$source > $(SYSTEM_FONT_DIRECTORY)/ter-v$$size$$weight.psf; fi; \
	done; done
	cp $(TERMINUS_LICENSE) $(SYSTEM_FONT_DIRECTORY)/LICENSE
	@touch $@

$(OUTLINE_FONTS_STAMP): $(OUTLINE_FONT_FILES) $(FONT_SCRIPTS)
	@rm -f $(USER_BUILD_DIRECTORY)/fonts/.outline-fonts* $(USER_BUILD_DIRECTORY)/fonts/.host-fonts-*
	python3 -B scripts/install-fonts.py scripts/fonts.list $(OUTLINE_FONT_SOURCE) $(USER_BUILD_DIRECTORY)/fonts --set $(FONT_SET)
	@touch $@

$(ICONS_STAMP): $(ICON_SOURCES)
	@python3 -c 'import cairo' 2>/dev/null || { echo "Python 3 with pycairo is needed to draw the icons (python-cairo)"; exit 1; }
	@rm -rf $(ICON_OUTPUT) $(POINTER_PICTURE_OUTPUT)
	python3 -B userland/data/icons/make-icons.py $(ICON_OUTPUT) $(POINTER_PICTURE_OUTPUT)
	@touch $@

# A library loaded at run time by the tests.
$(PLUGIN_LIBRARY): $(SYSTEM_LIBRARY) userland/lib/plugin/Plugin.pas
	@rm -rf $(USER_BUILD_DIRECTORY)/plugin
	@mkdir -p $(USER_BUILD_DIRECTORY)/plugin
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) \
		-FU$(USER_BUILD_DIRECTORY)/plugin userland/lib/plugin/Plugin.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libplugin.so -o $@ \
		$(USER_BUILD_DIRECTORY)/plugin/*.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# A library in assembly with thread-local storage and initializers, which
# Free Pascal does not produce; used by threadtest.
# One source per architecture (TlsTest.s for x86-64, TlsTest.arm64.s).
TLSTEST_SOURCE := $(firstword $(wildcard userland/lib/tlstest/TlsTest.$(ARCH).s) userland/lib/tlstest/TlsTest.s)
$(TLSTEST_LIBRARY): $(SYSTEM_LIBRARY) $(TLSTEST_SOURCE)
	@mkdir -p $(USER_BUILD_DIRECTORY)/tlstest
	$(TARGET_AS) -o $(USER_BUILD_DIRECTORY)/tlstest/TlsTest.o $(TLSTEST_SOURCE)
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libtlstest.so -o $@ \
		$(USER_BUILD_DIRECTORY)/tlstest/TlsTest.o -L$(USER_LIBRARY_OUTPUT) -lsystem

# Libraries dynlibtest loads with LoadLibrary after it started threads:
# libdyntls.so in assembly (ELF thread-local storage, initializer and
# finalizer arrays; one source per architecture) and libdynpascal.so, a
# Free Pascal "library" with threadvars and a unit initialization of its
# own, started by si_dll (its DT_INIT and DT_FINI).
DYNTLS_SOURCE := $(firstword $(wildcard userland/lib/dyntls/DynTls.$(ARCH).s) userland/lib/dyntls/DynTls.s)
$(DYNTLS_LIBRARY): $(SYSTEM_LIBRARY) $(DYNTLS_SOURCE)
	@mkdir -p $(USER_BUILD_DIRECTORY)/dyntls
	$(TARGET_AS) -o $(USER_BUILD_DIRECTORY)/dyntls/DynTls.o $(DYNTLS_SOURCE)
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libdyntls.so -o $@ \
		$(USER_BUILD_DIRECTORY)/dyntls/DynTls.o -L$(USER_LIBRARY_OUTPUT) -lsystem

$(DYNPASCAL_LIBRARY): $(SYSTEM_LIBRARY) $(wildcard userland/lib/dynpascal/*.pas)
	@rm -rf $(USER_BUILD_DIRECTORY)/dynpascal
	@mkdir -p $(USER_BUILD_DIRECTORY)/dynpascal
	$(TARGET_FPC) $(USER_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) -Fuuserland/lib/dynpascal \
		-FU$(USER_BUILD_DIRECTORY)/dynpascal -FE$(USER_BUILD_DIRECTORY)/dynpascal userland/lib/dynpascal/DynPascal.pas
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libdynpascal.so -init FPC_SHARED_LIB_START -fini FPC_LIB_EXIT \
		-o $@ $(USER_BUILD_DIRECTORY)/dynpascal/*.o $(RTL_USER_DIRECTORY)/si_dll.o -L$(USER_LIBRARY_OUTPUT) -lsystem

$(USER_PROGRAM_OUTPUT)/dynlibtest: $(DYNTLS_LIBRARY) $(DYNPASCAL_LIBRARY)

# libstatictls.so: thread-local storage reached with the initial exec
# model (TPOFF relocations, DF_STATIC_TLS), for latelibtest to load late
# into the static TLS surplus; one source per architecture.
STATICTLS_SOURCE := $(firstword $(wildcard userland/lib/statictls/StaticTls.$(ARCH).s) userland/lib/statictls/StaticTls.s)
$(STATICTLS_LIBRARY): $(SYSTEM_LIBRARY) $(STATICTLS_SOURCE)
	@mkdir -p $(USER_BUILD_DIRECTORY)/statictls
	$(TARGET_AS) -o $(USER_BUILD_DIRECTORY)/statictls/StaticTls.o $(STATICTLS_SOURCE)
	$(LD) -shared $(USER_LIBRARY_LINK_FLAGS) -soname libstatictls.so -o $@ \
		$(USER_BUILD_DIRECTORY)/statictls/StaticTls.o -L$(USER_LIBRARY_OUTPUT) -lsystem

$(USER_PROGRAM_OUTPUT)/latelibtest: $(STATICTLS_LIBRARY) $(DYNPASCAL_LIBRARY)

# sqlitetest uses Free Pascal's own sqlite3dyn unit (from the compiler's
# package sources) besides dynlibs: the ported sqlite3, a C library,
# loaded into a Pascal program.
$(USER_PROGRAM_OUTPUT)/sqlitetest: EXTRA_PROGRAM_UNITS := -Fu$(FPC_PACKAGE_SOURCE)/sqlite/src

# Programs that need more libraries than the usual three.
$(USER_PROGRAM_OUTPUT)/threadtest: EXTRA_PROGRAM_LIBRARIES := -ltlstest
$(USER_PROGRAM_OUTPUT)/threadtest: $(TLSTEST_LIBRARY)
GRAPHICAL_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,drawtest displayserver displayscale displaymode mousesettings keyboardsettings keyboard wintest ownertest sessionmanager sysinfo hangtest crashtest) \
	$(addprefix $(APP_PROGRAM_OUTPUT)/,controlgallery terminal calculator imageviewer)
$(GRAPHICAL_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcontrols -lwindowing -lconfiguration -lfont -limage -lcompression \
	-ldrawing
$(GRAPHICAL_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS)
$(GRAPHICAL_PROGRAMS): $(CONTROLS_LIBRARY)
# The Log Viewer reads the log service through liblogging's client.
LOG_VIEWER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,logviewer)
$(LOG_VIEWER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -llogging -ljson -lcontrols -lwindowing -lconfiguration -lfont \
	-limage -lcompression -ldrawing
$(LOG_VIEWER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(LOGGING_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) \
	-Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) \
	-Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
	-Fu$(IMAGE_LIBRARY_OBJECTS)
$(LOG_VIEWER_PROGRAMS): $(CONTROLS_LIBRARY) $(LOGGING_LIBRARY)
# Graphical programs that set the sound outputs too.
GRAPHICAL_SOUND_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,desktop) $(addprefix $(APP_PROGRAM_OUTPUT)/,volumecontrol)
$(GRAPHICAL_SOUND_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcontrols -lwindowing -lconfiguration -lfont -limage \
	-lcompression -ldrawing -laudio
$(GRAPHICAL_SOUND_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS)
$(GRAPHICAL_SOUND_PROGRAMS): $(CONTROLS_LIBRARY) $(AUDIO_LIBRARY)
# The desktop asks Bluetooth's pairing questions with libsystempanels'
# dialogs (SystemPanels.BluetoothPairing).
$(USER_PROGRAM_OUTPUT)/desktop: EXTRA_PROGRAM_LIBRARIES := -lsystempanels -llogging -ljson -lcontrols -lwindowing \
	-lconfiguration -lfont -limage -lcompression -ldrawing -laudio
$(USER_PROGRAM_OUTPUT)/desktop: EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) \
	-Fu$(SYSTEM_PANELS_LIBRARY_OBJECTS) -Fu$(LOGGING_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS)
$(USER_PROGRAM_OUTPUT)/desktop: $(SYSTEM_PANELS_LIBRARY) $(LOGGING_LIBRARY)
# The Control Panel and the task manager share libsystempanels (the
# Control Panel sets the sound outputs too).
SYSTEM_PANEL_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,controlpanel taskmanager)
$(SYSTEM_PANEL_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lsystempanels -lcontrols -lwindowing -lconfiguration -lfont \
	-limage -lcompression -ldrawing -laudio
$(SYSTEM_PANEL_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) \
	-Fu$(SYSTEM_PANELS_LIBRARY_OBJECTS)
$(SYSTEM_PANEL_PROGRAMS): $(SYSTEM_PANELS_LIBRARY) $(AUDIO_LIBRARY)
# The games share libcards (the card games its cards and table, Checkers
# its random numbers).
TABLE_GAME_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,solitaire blackjack checkers)
$(TABLE_GAME_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcards -lcontrols -lwindowing -lconfiguration -lfont -limage \
	-lcompression -ldrawing
$(TABLE_GAME_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(CARDS_LIBRARY_OBJECTS)
$(TABLE_GAME_PROGRAMS): $(CARDS_LIBRARY)
# The Minecraft launcher signs in and fetches over libhttp, reads the
# game's JSON with libjson.
LAUNCHER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,mclauncher)
$(LAUNCHER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lhttp -ltls -lcompression -ljson -lcontrols -lwindowing \
	-lconfiguration -lfont -limage -ldrawing
$(LAUNCHER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
	-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
	-Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS)
$(LAUNCHER_PROGRAMS): $(CONTROLS_LIBRARY) $(HTTP_LIBRARY) $(JSON_LIBRARY)
# The network service reads its configuration from the settings; powerstat
# keeps the power profile there; timezone --clock reads TimeSync/Enabled;
# the service manager reads whether the hardware clock keeps local time.
SETTINGS_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,settings settingstest network networktest timesync timezone servicemanager appearance powerstat netshare)
$(SETTINGS_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lconfiguration
$(SETTINGS_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(CONFIGURATION_LIBRARY_OBJECTS)
$(SETTINGS_PROGRAMS): $(CONFIGURATION_LIBRARY)
# h3get speaks HTTP/3 through libquic; wget fetches through libhttp, with
# HTTP/3 from libquic (both over libtls and libcompression).
QUIC_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,h3get wget)
$(QUIC_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lquic -lhttp -ltls -lcompression
$(QUIC_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(QUIC_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS)
$(QUIC_PROGRAMS): $(QUIC_LIBRARY)
# mkfs makes file systems through libformatting.
FORMATTING_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,mkfs)
$(FORMATTING_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lformatting -lpartitions -lcompression
$(FORMATTING_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(PARTITIONS_LIBRARY_OBJECTS) \
	-Fu$(FORMATTING_LIBRARY_OBJECTS)
$(FORMATTING_PROGRAMS): $(FORMATTING_LIBRARY)

# setup installs the system on a disk through libinstallation.
INSTALLATION_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,setup)
$(INSTALLATION_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -linstallation -lformatting -lpartitions -lconfiguration \
	-lcompression -ldevices -ljson
$(INSTALLATION_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(PARTITIONS_LIBRARY_OBJECTS) \
	-Fu$(FORMATTING_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(INSTALLATION_LIBRARY_OBJECTS) \
	-Fu$(DEVICES_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS)
$(INSTALLATION_PROGRAMS): $(INSTALLATION_LIBRARY)
# The graphical installer: libinstallation under libcontrols.
INSTALLER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,installer)
$(INSTALLER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -linstallation -lformatting -lpartitions -lcontrols -lwindowing \
	-lconfiguration -lfont -limage -lcompression -ldrawing -ldevices -ljson
$(INSTALLER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(PARTITIONS_LIBRARY_OBJECTS) \
	-Fu$(FORMATTING_LIBRARY_OBJECTS) -Fu$(INSTALLATION_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
	-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
	-Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(DEVICES_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS)
$(INSTALLER_PROGRAMS): $(INSTALLATION_LIBRARY) $(CONTROLS_LIBRARY)
# pkg installs packages (tar.zst, read by libarchive) and fetches
# repositories through libhttp; its units are in userland/commands/pkg.
PKG_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,pkg)
$(PKG_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -larchive -lhttp -ltls -lcompression
$(PKG_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(ARCHIVE_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS)
$(PKG_PROGRAMS): $(ARCHIVE_LIBRARY) $(HTTP_LIBRARY)
# ss is built on netstat's units (userland/commands/netstat).
NETSTAT_UNIT_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,ss)
$(NETSTAT_UNIT_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fuuserland/commands/netstat
$(NETSTAT_UNIT_PROGRAMS): $(wildcard userland/commands/netstat/*.pas)
# The SSH server, its SFTP subsystem and the client programs speak SSH
# through libssh.
# htmldump parses HTML through libweb.
# webrender renders a page to a PNG (or prints its layout) through libweb.
WEB_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,htmldump webrender)
$(WEB_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lweb -lsvg -ljavascript -lwasm -lhttp -lcss -limage -lfont -ldrawing -ltls -lcompression -lcryptography
$(WEB_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(WEB_LIBRARY_OBJECTS) -Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(CSS_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS)
$(WEB_PROGRAMS): $(WEB_LIBRARY)
# The browser: web views (libwebview over libweb and libjavascript), with
# HTTP/3 from libquic.
BROWSER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,browser)
$(BROWSER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lwebview -lwebipc -lcontentblocking -lpdf -lwebmedia -lav1 -lvideo -lmedia -laudio -lweb -lsvg -ljavascript -lwasm -lquic -lhttp -lcss -lcontrols -lwindowing \
	-lconfiguration -lfont -limage -lcompression -ldrawing -ltls
$(BROWSER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(WEBVIEW_LIBRARY_OBJECTS) -Fu$(PDF_LIBRARY_OBJECTS) -Fu$(WEBMEDIA_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) -Fu$(VIDEO_LIBRARY_OBJECTS) -Fu$(AV1_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) -Fu$(WEBIPC_LIBRARY_OBJECTS) -Fu$(CONTENTBLOCKING_LIBRARY_OBJECTS) -Fu$(WEB_LIBRARY_OBJECTS) -Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) \
	-Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(QUIC_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(CSS_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) \
	-Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
	-Fu$(IMAGE_LIBRARY_OBJECTS) -Fi$(WEB_GENERATED)
$(BROWSER_PROGRAMS): $(WEBVIEW_LIBRARY) $(QUIC_LIBRARY) $(WEBMEDIA_LIBRARY)
# The browser's content process: the page engine (libwebview) in a
# sandboxed process of its own, talking to the browser over libwebipc.
WEBCONTENT_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,webcontent)
$(WEBCONTENT_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lwebview -lwebipc -lcontentblocking -lpdf -lwebmedia -lav1 -lvideo -lmedia -laudio -lweb -lsvg -ljavascript -lwasm -lhttp -lcss -lcontrols \
	-lwindowing -lconfiguration -lfont -limage -lcompression -ldrawing -ltls
$(WEBCONTENT_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(WEBVIEW_LIBRARY_OBJECTS) -Fu$(PDF_LIBRARY_OBJECTS) -Fu$(WEBMEDIA_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) -Fu$(VIDEO_LIBRARY_OBJECTS) -Fu$(AV1_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) -Fu$(WEBIPC_LIBRARY_OBJECTS) -Fu$(CONTENTBLOCKING_LIBRARY_OBJECTS) \
	-Fu$(WEB_LIBRARY_OBJECTS) -Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) -Fu$(JAVASCRIPT_LIBRARY_OBJECTS) \
	-Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) -Fu$(CSS_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fi$(WEB_GENERATED)
$(WEBCONTENT_PROGRAMS): $(WEBVIEW_LIBRARY) $(WEBIPC_LIBRARY) $(WEBMEDIA_LIBRARY)

# The file manager: previews web pages in a web view (libwebview) and
# browses, makes and extracts archives (libarchive).
FILES_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,files)
$(FILES_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lwebview -lwebipc -lcontentblocking -lpdf -lweb -lsvg -ljavascript -lwasm -lquic -lhttp -lcss -lcontrols -lwindowing \
	-lconfiguration -lfont -larchive -limage -lcompression -ldrawing -ltls
$(FILES_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(WEBVIEW_LIBRARY_OBJECTS) -Fu$(PDF_LIBRARY_OBJECTS) -Fu$(WEBIPC_LIBRARY_OBJECTS) -Fu$(CONTENTBLOCKING_LIBRARY_OBJECTS) -Fu$(WEB_LIBRARY_OBJECTS) -Fu$(SVG_LIBRARY_OBJECTS) -Fu$(WASM_LIBRARY_OBJECTS) \
	-Fu$(JAVASCRIPT_LIBRARY_OBJECTS) -Fu$(QUIC_LIBRARY_OBJECTS) -Fu$(HTTP_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(CSS_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) \
	-Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(ARCHIVE_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fi$(WEB_GENERATED)
$(FILES_PROGRAMS): $(WEBVIEW_LIBRARY) $(WEBIPC_LIBRARY) $(QUIC_LIBRARY) $(ARCHIVE_LIBRARY)
SSH_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,sshd sftp-server ssh ssh-keygen ssh-add)
$(SSH_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lssh
$(SSH_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(SSH_LIBRARY_OBJECTS)
$(SSH_PROGRAMS): $(SSH_LIBRARY)
# cssdump parses style sheets through libcss.
CSS_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,cssdump)
$(CSS_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcss
$(CSS_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(CSS_LIBRARY_OBJECTS)
$(CSS_PROGRAMS): $(CSS_LIBRARY)
# The log service keeps its journals through liblogging and its limits
# and sources in the settings; the log command and logtest read it
# through liblogging's client.
LOGGING_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,logservice log logtest)
$(LOGGING_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -llogging -ljson -lconfiguration
$(LOGGING_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(LOGGING_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS)
$(LOGGING_PROGRAMS): $(LOGGING_LIBRARY) $(CONFIGURATION_LIBRARY)
# Smart cards: the smart card service and the smartcard command share
# its messages and client (userland/system/smartcardservice).
SMARTCARD_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,smartcardservice smartcard)
$(SMARTCARD_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fuuserland/system/smartcardservice
$(SMARTCARD_PROGRAMS): $(wildcard userland/system/smartcardservice/*.pas)
# Fingerprints: the fingerprint service, the fingerprint command and
# login (which verifies a user with fingers enrolled) share its messages
# and client (userland/system/fingerprintservice).
FINGERPRINT_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,fingerprintservice fingerprint login)
$(FINGERPRINT_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fuuserland/system/fingerprintservice
$(FINGERPRINT_PROGRAMS): $(wildcard userland/system/fingerprintservice/*.pas)
# Printing and scanning: the print service renders documents through
# libpdf and libimage; print and scan speak its protocol and share its
# IPP, HTTP and raster units (userland/system/printservice).
PRINTING_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,printservice print scan)
$(PRINTING_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lpdf -lfont -limage -ltls -lcompression -ldrawing
$(PRINTING_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fuuserland/system/printservice -Fu$(PDF_LIBRARY_OBJECTS) \
	-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
	-Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS)
$(PRINTING_PROGRAMS): $(PDF_LIBRARY) $(IMAGE_LIBRARY) $(TLS_LIBRARY) $(wildcard userland/system/printservice/*.pas)
# The devices command and hwreport read the machine's devices and write
# the hardware report through libdevices; the driver service keeps each
# boot's devices with it, and drivers is the devices command's other half.
DEVICES_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,devices hwreport drivers)
$(DEVICES_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ldevices -ljson
$(DEVICES_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DEVICES_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS)
$(DEVICES_PROGRAMS): $(DEVICES_LIBRARY)
# The Device Manager shows them.
DEVICE_MANAGER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,devicemanager)
# Its actions are made as an administrator through libsystempanels.
$(DEVICE_MANAGER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ldevices -ljson -lsystempanels -lcontrols -lwindowing \
	-lconfiguration -lfont -limage -lcompression -ldrawing
$(DEVICE_MANAGER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DEVICES_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS) \
	-Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) \
	-Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
	-Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(SYSTEM_PANELS_LIBRARY_OBJECTS)
$(DEVICE_MANAGER_PROGRAMS): $(CONTROLS_LIBRARY) $(DEVICES_LIBRARY) $(SYSTEM_PANELS_LIBRARY)
# The driver host runs a user-mode driver with libdriver, the driver
# service reads the packages' manifests with it (Driver.Manifest); the
# drivers command and drivertest only need the Abi.
DRIVER_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,driverhost)
$(DRIVER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ldriver
$(DRIVER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRIVER_LIBRARY_OBJECTS)
$(DRIVER_PROGRAMS): $(DRIVER_LIBRARY)
# The driver service also keeps each boot's devices (libdevices).
DRIVER_SERVICE_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,driverservice)
$(DRIVER_SERVICE_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ldriver -ldevices -ljson
$(DRIVER_SERVICE_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRIVER_LIBRARY_OBJECTS) -Fu$(DEVICES_LIBRARY_OBJECTS) \
	-Fu$(JSON_LIBRARY_OBJECTS)
$(DRIVER_SERVICE_PROGRAMS): $(DRIVER_LIBRARY) $(DEVICES_LIBRARY)
# jsonformat checks and prints JSON through libjson.
JSON_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,jsonformat)
$(JSON_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ljson
$(JSON_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(JSON_LIBRARY_OBJECTS)
$(JSON_PROGRAMS): $(JSON_LIBRARY)

# The JavaScript shell runs scripts with libjavascript.
JAVASCRIPT_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,js)
$(JAVASCRIPT_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -ljavascript
$(JAVASCRIPT_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(JAVASCRIPT_LIBRARY_OBJECTS)
$(JAVASCRIPT_PROGRAMS): $(JAVASCRIPT_LIBRARY)
# partition edits partition tables through libpartitions.
PARTITION_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,partition)
$(PARTITION_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lpartitions -lcompression
$(PARTITION_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(PARTITIONS_LIBRARY_OBJECTS)
$(PARTITION_PROGRAMS): $(PARTITIONS_LIBRARY)
# gzip compresses through libcompression.
COMPRESSION_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,gzip)
$(COMPRESSION_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcompression
$(COMPRESSION_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(COMPRESSION_LIBRARY_OBJECTS)
$(COMPRESSION_PROGRAMS): $(COMPRESSION_LIBRARY)
# xmltool checks, prints, canonicalizes and queries XML through libxml.
XML_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,xmltool)
$(XML_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lxml
$(XML_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(XML_LIBRARY_OBJECTS)
$(XML_PROGRAMS): $(XML_LIBRARY)
SOUND_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,tone play mixer voicetest effecttest record soundinfo)
# av1check decodes the AV1 streams built into it with libav1.
AV1_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,av1check)
$(AV1_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lav1 -lmedia
$(AV1_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(MEDIA_LIBRARY_OBJECTS) -Fu$(AV1_LIBRARY_OBJECTS)
$(AV1_PROGRAMS): $(AV1_LIBRARY)
# Programs that read and write image files (camera saves its pictures).
IMAGE_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,imageinfo camera)
$(IMAGE_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -limage -lcompression -ldrawing
$(IMAGE_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) \
	-Fu$(IMAGE_LIBRARY_OBJECTS)
$(IMAGE_PROGRAMS): $(IMAGE_LIBRARY)
# The clipboard tool: the clipboard (libwindowing, libcontrols' file
# lists) and images (libimage).
CLIPBOARD_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,clipboard)
$(CLIPBOARD_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcontrols -lwindowing -lconfiguration -lfont -limage -lcompression \
	-ldrawing
$(CLIPBOARD_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS)
$(CLIPBOARD_PROGRAMS): $(CONTROLS_LIBRARY) $(IMAGE_LIBRARY)
# The system settings service keeps what it changes in the settings and
# sets the sound outputs.
SYSTEM_SETTINGS_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,systemsettings)
# The Device Manager's kept actions (libdevices) are made here for
# anyone but root.
$(SYSTEM_SETTINGS_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -laudio -lconfiguration -ldevices -ljson
$(SYSTEM_SETTINGS_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(AUDIO_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) \
	-Fu$(DEVICES_LIBRARY_OBJECTS) -Fu$(JSON_LIBRARY_OBJECTS)
$(SYSTEM_SETTINGS_PROGRAMS): $(AUDIO_LIBRARY) $(CONFIGURATION_LIBRARY) $(DEVICES_LIBRARY)
# The wireless service and the simulated access points use libwireless
# (WPA2, SAE, OWE).
WIRELESS_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,wireless wifisim)
$(WIRELESS_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lwireless -ltls -lconfiguration
$(WIRELESS_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(WIRELESS_LIBRARY_OBJECTS) -Fu$(TLS_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS)
$(WIRELESS_PROGRAMS): $(WIRELESS_LIBRARY) $(CONFIGURATION_LIBRARY)
# The Bluetooth service moves the default sound output to Bluetooth
# headphones while they play (libaudio's Audio.Outputs). Its profiles
# share the stack's pure units with the kernel (kernel/bluetooth: the
# packet reader and writer, the SBC codec information and AVDTP's
# numbers), as the host tests do.
$(USER_PROGRAM_OUTPUT)/bluetoothservice: EXTRA_PROGRAM_LIBRARIES := -laudio
$(USER_PROGRAM_OUTPUT)/bluetoothservice: EXTRA_PROGRAM_UNITS := -Fu$(AUDIO_LIBRARY_OBJECTS) -Fukernel/bluetooth
$(USER_PROGRAM_OUTPUT)/bluetoothservice: $(AUDIO_LIBRARY) kernel/bluetooth/Bluetooth.A2dpCodec.pas \
	kernel/bluetooth/Bluetooth.Packets.pas kernel/bluetooth/Bluetooth.SbcFrames.pas \
	kernel/bluetooth/Bluetooth.SbcTables.pas kernel/bluetooth/Bluetooth.Definitions.pas
# mediaplay plays and checks media files through libmedia, on the audio
# device of libaudio, with libvideo's VP8 and VP9 decoders.
MEDIA_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,mediaplay)
$(MEDIA_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lav1 -lvideo -lmedia -laudio
$(MEDIA_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(VIDEO_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) \
	-Fu$(AV1_LIBRARY_OBJECTS)
$(MEDIA_PROGRAMS): $(AV1_LIBRARY) $(VIDEO_LIBRARY) $(MEDIA_LIBRARY) $(AUDIO_LIBRARY)
# The Media Player: a graphical program on libmedia, libvideo and libav1
# (the pipeline and the decoders) and libaudio (the device).
MEDIA_PLAYER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,mediaplayer)
$(MEDIA_PLAYER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lav1 -lvideo -lmedia -lcontrols -lwindowing -lconfiguration \
	-lfont -limage -lcompression -ldrawing -laudio
$(MEDIA_PLAYER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(VIDEO_LIBRARY_OBJECTS) -Fu$(MEDIA_LIBRARY_OBJECTS) \
	-Fu$(AV1_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS)
$(MEDIA_PLAYER_PROGRAMS): $(CONTROLS_LIBRARY) $(AV1_LIBRARY) $(VIDEO_LIBRARY) $(MEDIA_LIBRARY) $(AUDIO_LIBRARY)
# The PDF Viewer: documents read and rendered by libpdf, on libcontrols.
PDF_VIEWER_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,pdfviewer)
$(PDF_VIEWER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lpdf -lcontrols -lwindowing -lconfiguration -lfont -limage \
	-lcompression -ldrawing
$(PDF_VIEWER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(PDF_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
	-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
	-Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS)
$(PDF_VIEWER_PROGRAMS): $(CONTROLS_LIBRARY) $(PDF_LIBRARY)
# Notepad and Paint print: the system's printer writes PDF with libpdf.
PRINTING_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,notepad paint)
$(PRINTING_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lpdf -lcontrols -lwindowing -lconfiguration -lfont -limage \
	-lcompression -ldrawing
$(PRINTING_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(PDF_LIBRARY_OBJECTS) -Fu$(DRAWING_LIBRARY_OBJECTS) \
	-Fu$(FONT_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) \
	-Fu$(CONTROLS_LIBRARY_OBJECTS) -Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS)
$(PRINTING_PROGRAMS): $(CONTROLS_LIBRARY) $(PDF_LIBRARY)
# The arcade games, Shardfield and Stackwell: graphical programs with
# sound effects (libaudio), sharing the score dialogs of
# userland/apps/arcadekit.
ARCADE_GAME_PROGRAMS := $(addprefix $(APP_PROGRAM_OUTPUT)/,shardfield stackwell)
$(ARCADE_GAME_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -lcontrols -lwindowing -lconfiguration -lfont -limage \
	-lcompression -ldrawing -laudio
$(ARCADE_GAME_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(DRAWING_LIBRARY_OBJECTS) -Fu$(FONT_LIBRARY_OBJECTS) \
	-Fu$(CONFIGURATION_LIBRARY_OBJECTS) -Fu$(WINDOWING_LIBRARY_OBJECTS) -Fu$(CONTROLS_LIBRARY_OBJECTS) \
	-Fu$(COMPRESSION_LIBRARY_OBJECTS) -Fu$(IMAGE_LIBRARY_OBJECTS) -Fu$(AUDIO_LIBRARY_OBJECTS) \
	-Fuuserland/apps/arcadekit
$(ARCADE_GAME_PROGRAMS): $(CONTROLS_LIBRARY) $(AUDIO_LIBRARY) $(wildcard userland/apps/arcadekit/*.pas)
$(SOUND_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -laudio
$(SOUND_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(AUDIO_LIBRARY_OBJECTS)
$(SOUND_PROGRAMS): $(AUDIO_LIBRARY)
# equalizer: the outputs' equalizers, with the user's own presets
# (libconfiguration).
EQUALIZER_PROGRAMS := $(addprefix $(USER_PROGRAM_OUTPUT)/,equalizer)
$(EQUALIZER_PROGRAMS): EXTRA_PROGRAM_LIBRARIES := -laudio -lconfiguration
$(EQUALIZER_PROGRAMS): EXTRA_PROGRAM_UNITS := -Fu$(AUDIO_LIBRARY_OBJECTS) -Fu$(CONFIGURATION_LIBRARY_OBJECTS)
$(EQUALIZER_PROGRAMS): $(AUDIO_LIBRARY) $(CONFIGURATION_LIBRARY)

# Compiles program $* from $< (its other units in PROGRAM_FOLDER_$*) and
# links it as $@: a /bin program or a program folder's executable.
define BUILD_USER_PROGRAM
	@rm -rf $(USER_BUILD_DIRECTORY)/programs/$*
	@mkdir -p $(USER_BUILD_DIRECTORY)/programs/$* $(dir $@)
	$(TARGET_FPC) $(USER_FLAGS) $(USER_PROGRAM_CHECK_FLAGS) -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS) \
		-Fu$(CRYPTO_LIBRARY_OBJECTS) -Fu$(CORE_LIBRARY_OBJECTS) $(EXTRA_PROGRAM_UNITS) $(addprefix -Fu,$(PROGRAM_FOLDER_$*)) \
		-FU$(USER_BUILD_DIRECTORY)/programs/$* -FE$(USER_BUILD_DIRECTORY)/programs/$* $<
	$(LD) -pie --no-dynamic-linker $(USER_LINK_FLAGS) -e _start -o $@ \
		$(USER_BUILD_DIRECTORY)/programs/$*/*.o $(RTL_USER_DIRECTORY)/si_prc.o \
		-L$(USER_LIBRARY_OUTPUT) $(EXTRA_PROGRAM_LIBRARIES) -lcoreutils -lcryptography -lsystem
endef

# A program's sources: its program file and, for a program folder, the
# units and include files beside it. A name that is no program's gets a
# source that does not exist, so that make says there is no rule for it.
PROGRAM_SOURCES_OF = $(or $(PROGRAM_SOURCE_$(1)),userland/no-program-named/$(1).pas) \
	$(if $(PROGRAM_FOLDER_$(1)),$(wildcard $(PROGRAM_FOLDER_$(1))/*.pas $(PROGRAM_FOLDER_$(1))/*.inc))

$(USER_PROGRAM_OUTPUT)/%: $$(call PROGRAM_SOURCES_OF,$$*) $(CORE_LIBRARY)
	$(BUILD_USER_PROGRAM)

$(APP_PROGRAM_OUTPUT)/%: $$(call PROGRAM_SOURCES_OF,$$*) $(CORE_LIBRARY)
	$(BUILD_USER_PROGRAM)

# A program's folder as installed (/app/<name>). A copy of the program
# an older build left in /bin, before it had a folder, goes.
$(APP_OUTPUT)/%/.installed: $(APP_PROGRAM_OUTPUT)/% $$(PROGRAM_FOLDER_$$*)/program.info \
		$$(wildcard $$(PROGRAM_FOLDER_$$*)/icons/*.ico)
	@rm -rf $(APP_OUTPUT)/$*
	@rm -f $(USER_PROGRAM_OUTPUT)/$*
	@mkdir -p $(APP_OUTPUT)/$*
	cp $(APP_PROGRAM_OUTPUT)/$* $(PROGRAM_FOLDER_$*)/program.info $(APP_OUTPUT)/$*/
	@if [ -d $(PROGRAM_FOLDER_$*)/icons ]; then mkdir -p $(APP_OUTPUT)/$*/icons; \
		cp $(PROGRAM_FOLDER_$*)/icons/*.ico $(APP_OUTPUT)/$*/icons/; fi
	@touch $@

# The native Free Pascal compiler, its units and configuration.
include toolchain/fpc/fpc.mk

# The crafted ELF files loadertest runs (/usr/lib/loadertest on the
# system disk), made at build time by scripts/make-crafted-elves.py.
CRAFTED_ELF_DIRECTORY := $(USER_BUILD_DIRECTORY)/loadertest
CRAFTED_ELF_STAMP := $(CRAFTED_ELF_DIRECTORY)/.made

$(CRAFTED_ELF_STAMP): scripts/make-crafted-elves.py
	rm -rf $(CRAFTED_ELF_DIRECTORY)
	python3 scripts/make-crafted-elves.py $(ARCH) $(CRAFTED_ELF_DIRECTORY)
	@touch $@

$(SYSTEM_DISK): $(CRAFTED_ELF_STAMP)

# The system volume: an ext4 image labelled FPOSROOT.
system-disk: $(SYSTEM_DISK)

# The graphics firmware (scripts/gpu-firmware.list) goes in from a
# linux-firmware download when there is one (scripts/fetch-gpu-firmware.sh,
# make gpu-firmware): for the PC graphics cards, so not on arm64, whose
# system image the Raspberry Pi fetches over TFTP. LINUX_FIRMWARE= (empty)
# leaves it out.
ifeq ($(ARCH),amd64)
LINUX_FIRMWARE ?= $(HOME)/Downloads/sources/linux-firmware
endif

# FIRST_BOOT=yes: a disk that sets itself up at its first boot
# (Sys.FirstBoot); the disk is made again when the choice changes.
FIRST_BOOT ?= no
FIRST_BOOT_STAMP := $(BUILD_DIRECTORY)/first-boot-$(FIRST_BOOT).stamp
$(FIRST_BOOT_STAMP):
	@mkdir -p $(dir $@)
	@rm -f $(BUILD_DIRECTORY)/first-boot-yes.stamp $(BUILD_DIRECTORY)/first-boot-no.stamp
	@touch $@

# The kernel's modules go on the system volume (/lib/modules/VERSION): the
# stamp changes when one of them does (scripts/build-modules.py).
$(MODULE_DIRECTORY)/modules.stamp: $(KERNEL_ELF) ;

$(SYSTEM_DISK): $(FIRST_BOOT_STAMP) userland $(NATIVE_FPC_SYSTEM_DISK_FILES) scripts/make-system-disk.sh \
		$(MODULE_DIRECTORY)/modules.stamp $(wildcard userland/data/etc/*) $(wildcard userland/data/etc/*/*) \
		$(wildcard userland/data/etc/*/*/*) scripts/gpu-firmware.list \
		$(wildcard userland/data/pointers/*) $(wildcard userland/data/keyboard/layouts/*) $(AUTHORIZED_KEYS) \
		$(wildcard kernel/parity/*.toml)
	AUTHORIZED_KEYS="$(AUTHORIZED_KEYS)" NATIVE_FPC=$(NATIVE_FPC) NATIVE_FPC_PACKAGES="$(NATIVE_FPC_PACKAGES)" \
		LINUX_FIRMWARE_DIRECTORY="$(LINUX_FIRMWARE)" FIRST_BOOT="$(FIRST_BOOT)" PORTS_IMAGE_ROOT="$(SYSTEM_DISK_PORTS_ROOT)" \
		KERNEL_MODULE_DIRECTORY="$(MODULE_DIRECTORY)/lib/modules" \
		scripts/make-system-disk.sh $(USER_BUILD_DIRECTORY) $@
