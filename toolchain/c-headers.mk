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

# C headers generated from the Pascal declarations (scripts/make-c-headers.py;
# docs/Architecture.md, "C headers from Pascal declarations"), and their
# host checks (included by the Makefile; all three run in make test):
#
#   make c-abi-check   Generate <freepascalos/abi.h> from shared/Abi.SystemCalls.inc,
#                      compile it with <freepascalos/syscall.h> as C and C++
#                      (and for AArch64 with Clang, if there is one) with every
#                      warning an error, and check that every FPOS_/fpos_ name
#                      mlibc's sysdeps, the ports and the C tests use is declared
#   make c-abi-layout-test  Print the size and field offsets of every record and
#                      the value of every constant from C over the generated
#                      header and from Pascal over the declarations, and compare
#   make c-header-example-test  Check the generator's refusals and rules
#                      (tools/CHeaderTest/test-generator.py), generate example.h
#                      from tools/CHeaderTest's Pascal unit, compare its layout
#                      and call its Pascal library from C through it
#
# The generated headers are not committed: mlibc's build generates abi.h into
# its copy of the sysdeps (toolchain/build-toolchain.sh), these targets into
# build/c-headers.

HOST_CC ?= cc
HOST_CXX ?= c++
HOST_CLANG ?= clang
C_HEADERS_DIRECTORY := build/c-headers
C_HEADER_GENERATOR := scripts/make-c-headers.py $(wildcard scripts/c_headers/*.py)
C_ABI_INCLUDE := $(C_HEADERS_DIRECTORY)/system-calls
C_ABI_HEADER := $(C_ABI_INCLUDE)/freepascalos/abi.h
# Abi.SystemCalls.inc includes the other Abi.*.inc files (Abi.HardwareData.inc
# among them), so the header depends on all of them.
C_ABI_SOURCES := $(wildcard shared/Abi.*.inc)
MLIBC_SYSDEPS_DIRECTORY := toolchain/mlibc/sysdeps/freepascalos
# The hand-written headers beside the generated one, and the C and C++ code
# whose FPOS_/fpos_ names must be declared.
C_ABI_HAND_WRITTEN_HEADERS := $(MLIBC_SYSDEPS_DIRECTORY)/include/freepascalos/syscall.h \
	$(MLIBC_SYSDEPS_DIRECTORY)/include/freepascalos/windowing.h \
	$(MLIBC_SYSDEPS_DIRECTORY)/include/freepascalos/gamepads.h \
	$(MLIBC_SYSDEPS_DIRECTORY)/include/freepascalos/memory-policy.h
C_ABI_USERS = $(shell find $(MLIBC_SYSDEPS_DIRECTORY) ports toolchain/ctest -type f \
	\( -name '*.c' -o -name '*.h' -o -name '*.cpp' -o -name '*.hpp' \) | sort)
C_ABI_WARNINGS := -Wall -Wextra -Werror -pedantic

.PHONY: c-abi-header c-abi-check c-abi-layout-test c-header-example-test

c-abi-header: $(C_ABI_HEADER)

$(C_ABI_HEADER): $(C_HEADER_GENERATOR) $(C_ABI_SOURCES)
	python3 -B scripts/make-c-headers.py header system-calls $(C_ABI_INCLUDE)

c-abi-check: $(C_ABI_HEADER)
	@mkdir -p $(C_HEADERS_DIRECTORY)
	@printf '#include <freepascalos/syscall.h>\n#include <freepascalos/windowing.h>\n#include <freepascalos/gamepads.h>\n#include <freepascalos/memory-policy.h>\n' > $(C_HEADERS_DIRECTORY)/syscall-user.c
	$(HOST_CC) -std=c11 $(C_ABI_WARNINGS) -fsyntax-only -I$(C_ABI_INCLUDE) -I$(MLIBC_SYSDEPS_DIRECTORY)/include \
		$(C_HEADERS_DIRECTORY)/syscall-user.c
	$(HOST_CXX) -std=c++20 $(C_ABI_WARNINGS) -fsyntax-only -I$(C_ABI_INCLUDE) -I$(MLIBC_SYSDEPS_DIRECTORY)/include \
		-x c++ $(C_HEADERS_DIRECTORY)/syscall-user.c
	@if command -v $(HOST_CLANG) > /dev/null; then \
		echo "$(HOST_CLANG) --target=aarch64-linux-gnu -ffreestanding ... syscall-user.c"; \
		$(HOST_CLANG) --target=aarch64-linux-gnu -ffreestanding -std=c11 $(C_ABI_WARNINGS) -fsyntax-only \
			-I$(C_ABI_INCLUDE) -I$(MLIBC_SYSDEPS_DIRECTORY)/include $(C_HEADERS_DIRECTORY)/syscall-user.c; \
	else \
		echo "c-abi-check: no $(HOST_CLANG), the AArch64 side is not compiled"; \
	fi
	@echo "python3 -B scripts/make-c-headers.py check-names system-calls ... -- (mlibc's sysdeps, ports, ctest)"
	@python3 -B scripts/make-c-headers.py check-names system-calls $(C_ABI_HAND_WRITTEN_HEADERS) -- $(C_ABI_USERS)
	python3 -B scripts/make-c-headers.py check-windowing $(MLIBC_SYSDEPS_DIRECTORY)/include/freepascalos/windowing.h \
		userland/lib/windowing/Windowing.Protocol.pas
	@echo "c-abi-check: abi.h compiles and declares every name its users take"

C_ABI_LAYOUT_DIRECTORY := $(C_HEADERS_DIRECTORY)/layout

c-abi-layout-test: $(C_ABI_HEADER)
	@rm -rf $(C_ABI_LAYOUT_DIRECTORY)
	@mkdir -p $(C_ABI_LAYOUT_DIRECTORY)
	python3 -B scripts/make-c-headers.py layout-test system-calls $(C_ABI_LAYOUT_DIRECTORY)/abi-layout.c \
		$(C_ABI_LAYOUT_DIRECTORY)/AbiLayout.pas
	$(HOST_CC) -std=c11 -w -I$(C_ABI_INCLUDE) -o $(C_ABI_LAYOUT_DIRECTORY)/abi-layout-c $(C_ABI_LAYOUT_DIRECTORY)/abi-layout.c
	$(FPC) -O- $(HOST_TEST_FLAGS) -FE$(C_ABI_LAYOUT_DIRECTORY) -FU$(C_ABI_LAYOUT_DIRECTORY) $(C_ABI_LAYOUT_DIRECTORY)/AbiLayout.pas > \
		$(C_ABI_LAYOUT_DIRECTORY)/fpc.log || { cat $(C_ABI_LAYOUT_DIRECTORY)/fpc.log; exit 1; }
	$(C_ABI_LAYOUT_DIRECTORY)/abi-layout-c > $(C_ABI_LAYOUT_DIRECTORY)/c.txt
	$(C_ABI_LAYOUT_DIRECTORY)/AbiLayout > $(C_ABI_LAYOUT_DIRECTORY)/pascal.txt
	diff -u $(C_ABI_LAYOUT_DIRECTORY)/pascal.txt $(C_ABI_LAYOUT_DIRECTORY)/c.txt
	@echo "c-abi-layout-test: $$(grep -c '^record' $(C_ABI_LAYOUT_DIRECTORY)/c.txt) records and" \
		"$$(grep -c '^constant' $(C_ABI_LAYOUT_DIRECTORY)/c.txt) constants agree"

# The graphics devices' interfaces (docs/Graphics.md): <freepascalos/drm/*.h>,
# compiled as C and C++ in c-abi-check and laid out in c-abi-layout-test like
# abi.h - and, for those that are Linux's, laid out once more over the build
# machine's Linux headers (/usr/include/drm, when there) through the stand-ins
# in toolchain/linux-drm-headers, which must print the same: Linux's names,
# numbers and layouts.
GRAPHICS_INTERFACES := graphics graphics-modes graphics-virtio graphics-intel graphics-system
GRAPHICS_LINUX_INTERFACES := graphics graphics-modes graphics-virtio graphics-intel
GRAPHICS_ABI_SOURCES := shared/Abi.Graphics.inc shared/Abi.GraphicsModes.inc shared/Abi.GraphicsVirtio.inc \
	shared/Abi.GraphicsIntel.inc \
	shared/Abi.GraphicsSystem.inc
GRAPHICS_ABI_INCLUDE := $(C_HEADERS_DIRECTORY)/graphics
GRAPHICS_ABI_STAMP := $(GRAPHICS_ABI_INCLUDE)/.generated
LINUX_DRM_HEADER := /usr/include/drm/drm.h
LINUX_DRM_STAND_INS := toolchain/linux-drm-headers

.PHONY: graphics-abi-check graphics-abi-layout-test
c-abi-header: $(GRAPHICS_ABI_STAMP)
c-abi-check: graphics-abi-check
c-abi-layout-test: graphics-abi-layout-test

$(GRAPHICS_ABI_STAMP): $(C_HEADER_GENERATOR) $(GRAPHICS_ABI_SOURCES)
	@for interface in $(GRAPHICS_INTERFACES); do \
		echo "python3 -B scripts/make-c-headers.py header $$interface $(GRAPHICS_ABI_INCLUDE)"; \
		python3 -B scripts/make-c-headers.py header $$interface $(GRAPHICS_ABI_INCLUDE) || exit 1; \
	done
	@touch $@

graphics-abi-check: $(GRAPHICS_ABI_STAMP)
	@mkdir -p $(C_HEADERS_DIRECTORY)
	@printf '#include <freepascalos/drm/%s>\n' drm.h drm_mode.h virtgpu_drm.h i915_drm.h fpos_drm.h \
		> $(C_HEADERS_DIRECTORY)/graphics-user.c
	$(HOST_CC) -std=c11 $(C_ABI_WARNINGS) -fsyntax-only -I$(GRAPHICS_ABI_INCLUDE) $(C_HEADERS_DIRECTORY)/graphics-user.c
	$(HOST_CXX) -std=c++20 $(C_ABI_WARNINGS) -fsyntax-only -I$(GRAPHICS_ABI_INCLUDE) -x c++ \
		$(C_HEADERS_DIRECTORY)/graphics-user.c

graphics-abi-layout-test: $(GRAPHICS_ABI_STAMP)
	@for interface in $(GRAPHICS_INTERFACES); do \
		directory=$(C_ABI_LAYOUT_DIRECTORY)/$$interface; \
		rm -rf $$directory; \
		mkdir -p $$directory; \
		echo "layout of $$interface (generated header)"; \
		python3 -B scripts/make-c-headers.py layout-test $$interface $$directory/layout.c $$directory/Layout.pas \
			|| exit 1; \
		$(HOST_CC) -std=c11 -w -I$(GRAPHICS_ABI_INCLUDE) -o $$directory/layout-c $$directory/layout.c || exit 1; \
		$(FPC) -O- $(HOST_TEST_FLAGS) -FE$$directory -FU$$directory $$directory/Layout.pas > $$directory/fpc.log \
			|| { cat $$directory/fpc.log; exit 1; }; \
		$$directory/layout-c > $$directory/c.txt; \
		$$directory/Layout > $$directory/pascal.txt; \
		diff -u $$directory/pascal.txt $$directory/c.txt || exit 1; \
	done
	@if [ -f $(LINUX_DRM_HEADER) ]; then \
		for interface in $(GRAPHICS_LINUX_INTERFACES); do \
			directory=$(C_ABI_LAYOUT_DIRECTORY)/$$interface; \
			echo "layout of $$interface (Linux's headers)"; \
			$(HOST_CC) -std=c11 -D_GNU_SOURCE -w -I$(LINUX_DRM_STAND_INS) -o $$directory/linux-c \
				$$directory/layout.c || exit 1; \
			$$directory/linux-c > $$directory/linux.txt; \
			diff -u $$directory/pascal.txt $$directory/linux.txt || exit 1; \
		done; \
		echo "c-abi-layout-test: the graphics interfaces agree with Linux's headers"; \
	else \
		echo "c-abi-layout-test: no $(LINUX_DRM_HEADER), the graphics interfaces are not compared with Linux's"; \
	fi

C_HEADER_EXAMPLE_DIRECTORY := $(C_HEADERS_DIRECTORY)/example
C_HEADER_EXAMPLE_SOURCES := tools/CHeaderTest/ExampleInterface.pas tools/CHeaderTest/ExampleLibrary.pas \
	tools/CHeaderTest/ExampleClient.c tools/CHeaderTest/test-generator.py

c-header-example-test: $(C_HEADER_GENERATOR) $(C_HEADER_EXAMPLE_SOURCES)
	@rm -rf $(C_HEADER_EXAMPLE_DIRECTORY)
	@mkdir -p $(C_HEADER_EXAMPLE_DIRECTORY)/units
	python3 -B tools/CHeaderTest/test-generator.py $(C_HEADER_EXAMPLE_DIRECTORY)/generator-test
	python3 -B scripts/make-c-headers.py header example $(C_HEADER_EXAMPLE_DIRECTORY)
	python3 -B scripts/make-c-headers.py layout-test example $(C_HEADER_EXAMPLE_DIRECTORY)/example-layout.c \
		$(C_HEADER_EXAMPLE_DIRECTORY)/ExampleLayout.pas
	$(FPC) -O2 $(HOST_TEST_FLAGS) -Futools/CHeaderTest -FU$(C_HEADER_EXAMPLE_DIRECTORY)/units \
		-o$(C_HEADER_EXAMPLE_DIRECTORY)/libexample.so tools/CHeaderTest/ExampleLibrary.pas
	$(HOST_CC) -std=c11 $(C_ABI_WARNINGS) -I$(C_HEADER_EXAMPLE_DIRECTORY) -o $(C_HEADER_EXAMPLE_DIRECTORY)/example-client \
		tools/CHeaderTest/ExampleClient.c -L$(C_HEADER_EXAMPLE_DIRECTORY) -lexample \
		-Wl,-rpath,$(abspath $(C_HEADER_EXAMPLE_DIRECTORY))
	$(HOST_CC) -std=c11 -w -I$(C_HEADER_EXAMPLE_DIRECTORY) -o $(C_HEADER_EXAMPLE_DIRECTORY)/example-layout-c \
		$(C_HEADER_EXAMPLE_DIRECTORY)/example-layout.c
	$(FPC) -O- $(HOST_TEST_FLAGS) -Futools/CHeaderTest -FU$(C_HEADER_EXAMPLE_DIRECTORY)/units -FE$(C_HEADER_EXAMPLE_DIRECTORY) \
		$(C_HEADER_EXAMPLE_DIRECTORY)/ExampleLayout.pas
	$(C_HEADER_EXAMPLE_DIRECTORY)/example-layout-c > $(C_HEADER_EXAMPLE_DIRECTORY)/c.txt
	$(C_HEADER_EXAMPLE_DIRECTORY)/ExampleLayout > $(C_HEADER_EXAMPLE_DIRECTORY)/pascal.txt
	diff -u $(C_HEADER_EXAMPLE_DIRECTORY)/pascal.txt $(C_HEADER_EXAMPLE_DIRECTORY)/c.txt
	$(C_HEADER_EXAMPLE_DIRECTORY)/example-client
