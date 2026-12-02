#!/usr/bin/env python3
#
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

"""Generates the AMD driver's register units from Linux's register headers.

Linux's drivers/gpu/drm/amd/include/asic_reg holds, per IP block version,
an *_offset.h (each register's dword offset within its IP block and the
index of the base address segment it is relative to) and an *_sh_mask.h
(each field's shift and mask). They are MIT licensed and very large, so
the driver does not copy them: each kernel/drivers/graphics/amd/registers/
NAME.list names the unit to make, the header pair it comes from and the
registers (and fields) the driver uses; this script writes the unit
(kernel/drivers/graphics/amd/AmdGpu.Reg.*.pas) with only those, keeping
AMD's notice.

A list file:

    # comment
    unit AmdGpu.Reg.Nbio23
    header nbio/nbio_2_3
    RCC_CONFIG_MEMSIZE                  a register, no fields
    GCVM_CONTEXT0_CNTL ENABLE_CONTEXT PAGE_TABLE_DEPTH   with these fields
    GCVM_L2_CNTL *                      with all of its fields
    alias RCC_CONFIG_MEMSIZE = RCC_DEV0_EPF0_RCC_CONFIG_MEMSIZE
                                        the driver's name for a register
                                        the header calls otherwise
    OTG{0-3}_OTG_CONTROL OTG_MASTER_EN  instances 0 to 3 of a register:
                                        an array (RegOtgOtgControl[0..3]),
                                        the fields once (they must agree)

Registers become typed constants of TAmdRegister (AmdGpu.RegisterTypes):
GCVM_CONTEXT0_CNTL is RegGcvmContext0Cntl = (Offset: $1624; Segment: 0);
fields TAmdRegisterField: FieldGcvmContext0CntlEnableContext =
(Shift: 0; Mask: $00000001).

Usage: scripts/amd-registers.py [--linux DIR] [LIST...]
  --linux  the Linux tree (default: the newest ~/Downloads/sources/linux/linux-*)
  LIST     list files (default: every registers/*.list)
"""

import argparse
import glob
import os
import re
import sys

REPOSITORY = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AMD_DIRECTORY = os.path.join(REPOSITORY, "kernel", "drivers", "graphics", "amd")
LIST_DIRECTORY = os.path.join(AMD_DIRECTORY, "registers")

GPL_HEADER = """{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}
"""

DEFINE = re.compile(r"^\s*#define\s+(\w+)\s+(0x[0-9a-fA-F]+|\d+)L?\s*$")


def find_linux():
    candidates = sorted(glob.glob(os.path.expanduser("~/Downloads/sources/linux/linux-*/")))
    candidates = [c for c in candidates if os.path.isdir(os.path.join(c, "drivers/gpu/drm/amd"))]
    if not candidates:
        sys.exit("amd-registers: no Linux tree in ~/Downloads/sources/linux (give --linux)")
    return candidates[-1]


def read_defines(path):
    """Every #define NAME NUMBER of a header, the first one of each name."""
    values = {}
    with open(path, encoding="utf-8", errors="replace") as header:
        for line in header:
            match = DEFINE.match(line)
            if match and match.group(1) not in values:
                values[match.group(1)] = int(match.group(2), 0)
    return values


MIT_TEXT = """Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE."""


def read_notice(path):
    """The header's leading comment (AMD's copyright and MIT notice); a
    header with only an SPDX line and its copyright gets the MIT text the
    identifier names."""
    with open(path, encoding="utf-8", errors="replace") as header:
        text = header.read()
    lines = []
    match = re.match(r"\s*/\*(.*?)\*/", text, re.S)
    if match:
        for line in match.group(1).splitlines():
            lines.append(re.sub(r"^\s*\* ?", "", line).rstrip())
    else:
        for line in text.lstrip().splitlines():
            if not line.startswith("//"):
                break
            lines.append(line[2:].strip())
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    if not lines:
        sys.exit("amd-registers: %s has no notice" % path)
    notice = "\n".join(lines)
    if "Permission is hereby granted" not in notice:
        if "SPDX-License-Identifier: MIT" not in notice:
            sys.exit("amd-registers: %s is not MIT licensed" % path)
        lines += [""] + MIT_TEXT.splitlines()
    return lines


def camel(name):
    """GCVM_CONTEXT0_CNTL -> GcvmContext0Cntl."""
    return "".join(part[:1].upper() + part[1:].lower() for part in name.split("_") if part)


def parse_list(path):
    unit = None
    header = None
    registers = []  # (driver name, header name, fields or "*" or [])
    aliases = {}
    with open(path, encoding="utf-8") as listing:
        for number, line in enumerate(listing, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            words = line.split()
            if words[0] == "unit":
                unit = words[1]
            elif words[0] == "header":
                header = words[1]
            elif words[0] == "alias":
                if len(words) != 4 or words[2] != "=":
                    sys.exit("%s:%d: alias NAME = HEADER_NAME" % (path, number))
                aliases[words[1]] = words[3]
            else:
                fields = words[1:]
                if fields == ["*"]:
                    fields = "*"
                registers.append((words[0], fields))
    if not unit or not header:
        sys.exit("%s: needs a unit and a header line" % path)
    return unit, header, registers, aliases


def register_offset(offsets, name):
    for prefix in ("reg", "mm"):
        if prefix + name in offsets and prefix + name + "_BASE_IDX" in offsets:
            return offsets[prefix + name], offsets[prefix + name + "_BASE_IDX"]
    return None


def generate(list_path, linux):
    unit, header, registers, aliases = parse_list(list_path)
    base = os.path.join(linux, "drivers/gpu/drm/amd/include/asic_reg", header)
    offset_path = base + "_offset.h"
    mask_path = base + "_sh_mask.h"
    offsets = read_defines(offset_path)
    masks = read_defines(mask_path)
    notice = read_notice(offset_path)
    relative_header = "drivers/gpu/drm/amd/include/asic_reg/" + header

    lines = [GPL_HEADER]
    lines.append("{")
    lines.append("  Generated by scripts/amd-registers.py from %s from" % os.path.basename(list_path))
    lines.append("  Linux's %s_offset.h" % relative_header)
    lines.append("  and _sh_mask.h (the registers and fields the driver uses); do not")
    lines.append("  edit, change the list and run the script again.")
    lines.append("")
    lines.append("  The headers' notice:")
    lines.append("")
    for line in notice:
        lines.append(("  " + line).rstrip())
    lines.append("}")
    lines.append("unit %s;" % unit)
    lines.append("")
    lines.append("{$mode objfpc}")
    lines.append("")
    lines.append("interface")
    lines.append("")
    lines.append("uses")
    lines.append("  AmdGpu.RegisterTypes;")
    lines.append("")
    lines.append("const")
    missing = []
    for name, fields in registers:
        instances = re.match(r"^(.*)\{(\d+)-(\d+)\}(.*)$", name)
        if instances:
            first, last = int(instances.group(2)), int(instances.group(3))
            names = [instances.group(1) + str(i) + instances.group(4) for i in range(first, last + 1)]
            driver_name = instances.group(1) + instances.group(4)
        else:
            names = [name]
            driver_name = name
        header_names = [aliases.get(n, n) for n in names]
        locations = [register_offset(offsets, n) for n in header_names]
        absent = [n for n, l in zip(header_names, locations) if l is None]
        if absent:
            missing += absent
            continue
        if instances:
            lines.append("  { %sn%s, n = %d to %d }" % (instances.group(1), instances.group(4), first, last))
            lines.append("  Reg%s: array[%d..%d] of TAmdRegister = (" % (camel(driver_name), first, last))
            entries = ["    (Offset: $%04X; Segment: %d)" % location for location in locations]
            lines.append(",\n".join(entries) + ");")
        else:
            lines.append("  { %s }" % header_names[0])
            lines.append("  Reg%s: TAmdRegister = (Offset: $%04X; Segment: %d);" % ((camel(driver_name),) + locations[0]))
        if fields == "*":
            prefix = header_names[0] + "__"
            fields = sorted({key[len(prefix):-len("__SHIFT")] for key in masks
                             if key.startswith(prefix) and key.endswith("__SHIFT")},
                            key=lambda field: masks[prefix + field + "__SHIFT"])
        for field in fields:
            values = set()
            for header_name in header_names:
                shift_name = "%s__%s__SHIFT" % (header_name, field)
                mask_name = "%s__%s_MASK" % (header_name, field)
                if shift_name in masks and mask_name in masks:
                    values.add((masks[shift_name], masks[mask_name] & 0xFFFFFFFF))
                else:
                    missing.append("%s.%s" % (header_name, field))
            if len(values) > 1:
                sys.exit("amd-registers: %s.%s differs between instances" % (name, field))
            if len(values) == 1:
                shift, mask = values.pop()
                lines.append("  Field%s%s: TAmdRegisterField = (Shift: %d; Mask: $%08X);" %
                             (camel(driver_name), camel(field), shift, mask))
    if missing:
        sys.exit("amd-registers: %s: not in %s: %s" % (list_path, header, ", ".join(missing)))
    lines.append("")
    lines.append("implementation")
    lines.append("")
    lines.append("end.")
    output = os.path.join(AMD_DIRECTORY, unit + ".pas")
    text = "\n".join(lines) + "\n"
    old = None
    if os.path.exists(output):
        with open(output, encoding="utf-8") as existing:
            old = existing.read()
    if old != text:
        with open(output, "w", encoding="utf-8") as result:
            result.write(text)
        print("amd-registers: wrote %s" % os.path.relpath(output, REPOSITORY))


def main():
    parser = argparse.ArgumentParser(description="Generates the AMD register units.")
    parser.add_argument("--linux", help="the Linux tree")
    parser.add_argument("lists", nargs="*", help="list files")
    arguments = parser.parse_args()
    linux = arguments.linux or find_linux()
    lists = arguments.lists or sorted(glob.glob(os.path.join(LIST_DIRECTORY, "*.list")))
    for list_path in lists:
        generate(list_path, linux)


if __name__ == "__main__":
    main()
