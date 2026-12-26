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

"""Writes the Intel PMC core driver's per-generation tables
(kernel/drivers/platform/Drivers.IntelPmc<Gen>.pas) from Linux's
drivers/platform/x86/intel/pmc/*.c and core.h, so every name, bit,
register offset and count is the reference's (the values are taken
from the source, never typed by hand).

    python3 -I scripts/intel-pmc-maps.py LINUX_TREE [OUTPUT_DIR]

LINUX_TREE is an extracted Linux 7.3.7; OUTPUT_DIR defaults to
kernel/drivers/platform. The units are committed; run this again when
the reference moves and compare the output.
"""

import os
import re
import sys

GENERATIONS = ["spt", "cnp", "icl", "tgl", "adl", "mtl", "arl", "lnl", "ptl", "wcl", "nvl"]

# struct pmc_reg_map's fields in order, with their Pascal names and kinds.
REG_MAP_FIELDS = [
    ("pfear_sts", "PfearStatus", "maps"),
    ("mphy_sts", "MphyStatus", "map"),
    ("pll_sts", "PllStatus", "map"),
    ("slps0_dbg_maps", "SlpS0DebugMaps", "maps"),
    ("ltr_show_sts", "LtrShowStatus", "map"),
    ("msr_sts", "MsrStatus", "map"),
    ("lpm_sts", "LpmStatus", "maps"),
    ("s0ix_blocker_maps", "S0ixBlockerMaps", "maps"),
    ("slp_s0_offset", "SlpS0Offset", "int"),
    ("slp_s0_res_counter_step", "SlpS0ResidencyCounterStep", "int"),
    ("ltr_ignore_offset", "LtrIgnoreOffset", "int"),
    ("regmap_length", "RegisterMapLength", "int"),
    ("ppfear0_offset", "Ppfear0Offset", "int"),
    ("ppfear_buckets", "PpfearBuckets", "int"),
    ("pm_cfg_offset", "PmConfigurationOffset", "int"),
    ("pm_read_disable_bit", "PmReadDisableBit", "int"),
    ("slps0_dbg_offset", "SlpS0DebugOffset", "int"),
    ("ltr_ignore_max", "LtrIgnoreMaximum", "int"),
    ("pm_vric1_offset", "PmVric1Offset", "int"),
    ("s0ix_blocker_offset", "S0ixBlockerOffset", "int"),
    ("num_s0ix_blocker", "S0ixBlockerCount", "int"),
    ("blocker_req_offset", "BlockerRequirementOffset", "int"),
    ("lpm_num_maps", "LpmMapCount", "int"),
    ("lpm_num_modes", "LpmModeCount", "int"),
    ("lpm_res_counter_step_x2", "LpmResidencyCounterStepX2", "int"),
    ("lpm_sts_latch_en_offset", "LpmStatusLatchEnableOffset", "int"),
    ("lpm_en_offset", "LpmEnableOffset", "int"),
    ("lpm_priority_offset", "LpmPriorityOffset", "int"),
    ("lpm_residency_offset", "LpmResidencyOffset", "int"),
    ("lpm_status_offset", "LpmStatusOffset", "int"),
    ("lpm_live_status_offset", "LpmLiveStatusOffset", "int"),
    ("etr3_offset", "Etr3Offset", "int"),
    ("lpm_reg_index", "LpmRegisterIndex", "bytes"),
    ("pson_residency_offset", "PsonResidencyOffset", "int"),
    ("pson_residency_counter_step", "PsonResidencyCounterStep", "int"),
    ("lpm_req_guid", "LpmRequirementGuid", "int"),
]

DEV_INFO_FIELDS = ["dmu_guids", "pc_guid", "pkgc_ltr_blocker_offset", "pkgc_blocker_offset",
                   "num_pmcs", "pmc_list", "regmap_list", "map", "sub_req_show",
                   "pkgc_ltr_blocker_counters", "pkgc_blocker_counters", "suspend", "resume",
                   "init", "sub_req", "ssram_hidden", "die_c6_offset"]

# x86 models (arch/x86/include/asm/intel-family.h) read from the tree.
CPU_TABLE_NAMES = []


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    return re.sub(r"//[^\n]*", " ", text)


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


class Macros:
    def __init__(self):
        self.text = {}

    def add_file(self, text):
        for block in re.finditer(r"\benum\s+\w+\s*\{(.*?)\}", strip_comments(text), flags=re.S):
            next_value = 0
            for item in split_top(block.group(1)):
                if not item.strip():
                    continue
                name, _, value = item.partition("=")
                if value.strip():
                    next_value = self.value(value)
                ENUM_VALUES[name.strip()] = next_value
                next_value += 1
        for match in re.finditer(r"^#define\s+(\w+)(\([^)]*\))?[ \t]+(.*)$", text, flags=re.M):
            if match.group(2):
                continue
            self.text[match.group(1)] = strip_comments(match.group(3)).strip()

    def value(self, expression, depth=0):
        expression = expression.strip()
        if depth > 20:
            raise ValueError(expression)
        expression = re.sub(r"\bGENMASK_ULL\(|\bGENMASK\(", "genmask(", expression)
        expression = re.sub(r"\bBIT\(", "bit(", expression)
        expression = re.sub(r"(0x[0-9a-fA-F]+|\d+)[uUlL]+\b", r"\1", expression)

        def replace(match):
            name = match.group(0)
            if name in ("genmask", "bit"):
                return name
            if name in self.text:
                return "(" + str(self.value(self.text[name], depth + 1)) + ")"
            if name in ENUM_VALUES:
                return str(ENUM_VALUES[name])
            raise KeyError(name)

        expression = re.sub(r"\b[A-Za-z_]\w*\b", replace, expression)
        return int(eval(expression, {"__builtins__": {}},
                        {"bit": lambda n: 1 << n,
                         "genmask": lambda h, l: ((1 << (h - l + 1)) - 1) << l}))


ENUM_VALUES = {"PMC_IDX_MAIN": 0, "PMC_IDX_IOE": 1, "PMC_IDX_PCH": 2}


def camel(name):
    parts = re.split(r"_+", name)
    return "".join(part[:1].upper() + part[1:].lower() if not part.isdigit() else part
                   for part in parts if part)


def pascal_string(text):
    return "'" + text.replace("'", "''") + "'"


def split_top(body):
    """Splits an initializer body at top-level commas."""
    items, depth, current, quoted = [], 0, "", False
    for char in body:
        if char == '"':
            quoted = not quoted
        if not quoted:
            if char in "{(":
                depth += 1
            elif char in "})":
                depth -= 1
            elif char == "," and depth == 0:
                items.append(current.strip())
                current = ""
                continue
        current += char
    if current.strip():
        items.append(current.strip())
    return items


def find_definitions(text):
    """Top-level definitions: (kind, name, body, static)."""
    result = []
    pattern = re.compile(
        r"^(static\s+)?(const\s+)?(struct\s+pmc_bit_map\s+\*?|struct\s+pmc_reg_map\s+|struct\s+pmc_info\s+|"
        r"struct\s+pmc_dev_info\s+|u8\s+|u32\s+|char\s+\*)\s*(\w+)(\[\w*\])?\s*=\s*\{",
        flags=re.M)
    for match in pattern.finditer(text):
        start = match.end()
        depth, index = 1, start
        while depth:
            if text[index] == "{":
                depth += 1
            elif text[index] == "}":
                depth -= 1
            index += 1
        body = text[start:index - 1]
        kind = match.group(3).replace(" ", "")
        result.append((kind, match.group(4), body, bool(match.group(1))))
    return result


def d3_devices(text, macros):
    """The PCI device ids each *_d3_fixup sets to D3."""
    fixups = {}
    for match in re.finditer(r"static void (\w+_d3_fixup)\(void\)\s*\{(.*?)\n\}", text, flags=re.S):
        fixups[match.group(1)] = [macros.value(device)
                                  for device in re.findall(r"pmc_core_set_device_d3\((\w+)\)", match.group(2))]
    calls = {}
    for match in re.finditer(r"static int (\w+)\(struct pmc_dev \*pmcdev[^)]*\)\s*\{(.*?)\n\}", text, flags=re.S):
        for fixup in fixups:
            if fixup + "()" in match.group(2):
                calls[match.group(1)] = fixup
    return fixups, calls


class Generator:
    def __init__(self, tree):
        self.directory = os.path.join(tree, "drivers/platform/x86/intel/pmc")
        self.macros = Macros()
        self.macros.add_file(read(os.path.join(tree, "arch/x86/include/asm/msr-index.h")))
        self.macros.add_file(read(os.path.join(self.directory, "core.h")))
        self.owner = {}        # C name -> generation
        self.kinds = {}        # C name -> kind
        self.sources = {}
        self.definitions = {}
        family = read(os.path.join(tree, "arch/x86/include/asm/intel-family.h"))
        self.models = {}
        for match in re.finditer(r"#define\s+(INTEL_\w+)\s+IFM\((\d+),\s*(0x[0-9A-Fa-f]+)\)", family):
            self.models[match.group(1)] = (int(match.group(2)), int(match.group(3), 16))
        core = strip_comments(read(os.path.join(self.directory, "core.c")))
        self.cpu_table = re.findall(r"X86_MATCH_VFM\((INTEL_\w+),\s*&(\w+)\)", core)
        self.core_definitions = find_definitions(core)
        for generation in GENERATIONS:
            text = strip_comments(read(os.path.join(self.directory, generation + ".c")))
            self.macros.add_file(text)
            self.sources[generation] = text
            self.definitions[generation] = find_definitions(text)
            for kind, name, _body, _static in self.definitions[generation]:
                self.owner[name] = generation
                self.kinds[name] = kind
        for kind, name, _body, _static in self.core_definitions:
            if kind == "structpmc_bit_map":
                self.owner[name] = "core"
                self.kinds[name] = kind

    def unit_name(self, generation):
        return "Drivers.IntelPmc" + generation.capitalize()

    def pascal_name(self, name):
        return camel(name)

    def reference(self, name, current):
        owner = self.owner.get(name)
        if owner is None:
            raise KeyError(name)
        if owner == "core":
            return "Drivers.IntelPmcTypes." + self.pascal_name(name)
        if owner != current:
            self.uses.add(self.unit_name(owner))
        return self.pascal_name(name)

    def bit_map(self, name, body):
        entries = []
        for item in split_top(body):
            inner = item.strip()
            if not inner.startswith("{"):
                continue
            inner = inner[1:-1].strip()
            if not inner:
                continue
            fields = split_top(inner)
            label = re.match(r'"(.*)"', fields[0]).group(1)
            mask = self.macros.value(fields[1])
            block = self.macros.value(fields[2]) if len(fields) > 2 else 0
            entries.append((label, mask, block))
        lines = ["  %s: array[0..%d] of TPmcBitMap = (" % (self.pascal_name(name), len(entries))]
        for label, mask, block in entries:
            lines.append("    (Name: %s; Mask: $%X; Block: %d)," % (pascal_string(label), mask, block))
        lines.append("    (Name: nil; Mask: 0; Block: 0));")
        return lines

    def map_list(self, name, body, current):
        items = [item.strip() for item in split_top(body) if item.strip()]
        names = [item for item in items if item != "NULL"]
        lines = ["  %s: array[0..%d] of PPmcBitMap = (" % (self.pascal_name(name), len(names))]
        for item in names:
            lines.append("    @%s[0]," % self.reference(item, current))
        lines.append("    nil);")
        return lines

    def byte_list(self, name, body):
        values = [self.macros.value(item) for item in split_top(body) if item.strip()]
        return ["  %s: array[0..%d] of Byte = (%s);" % (self.pascal_name(name), len(values) - 1,
                                                       ", ".join(str(value) for value in values))]

    def reg_map(self, name, body, current):
        fields = {}
        for item in split_top(body):
            match = re.match(r"\.(\w+)\s*=\s*(.*)$", item.strip(), flags=re.S)
            if match:
                fields[match.group(1)] = match.group(2).strip()
        for field in fields:
            if field not in [entry[0] for entry in REG_MAP_FIELDS]:
                raise KeyError("pmc_reg_map field " + field)
        lines = ["  %s: TPmcRegisterMap = (" % self.pascal_name(name)]
        for index, (field, pascal, kind) in enumerate(REG_MAP_FIELDS):
            end = ";" if index < len(REG_MAP_FIELDS) - 1 else ""
            value = fields.get(field)
            if kind in ("maps", "map", "bytes"):
                if value is None:
                    text = "nil"
                else:
                    text = "@%s[0]" % self.reference(value.lstrip("&"), current)
            else:
                text = str(self.macros.value(value)) if value is not None else "0"
                if value is not None and self.macros.value(value) > 255:
                    text = "$%X" % self.macros.value(value)
            lines.append("    %s: %s%s" % (pascal, text, end))
        lines[-1] += ");"
        return lines

    def info_list(self, name, body, current):
        entries = []
        for item in split_top(body):
            inner = item.strip()[1:-1].strip()
            if not inner:
                continue
            fields = dict(re.match(r"\.(\w+)\s*=\s*(.*)$", part.strip(), flags=re.S).groups()
                          for part in split_top(inner))
            entries.append((self.macros.value(fields["devid"]), fields["map"].strip().lstrip("&")))
        lines = ["  %s: array[0..%d] of TPmcInfo = (" % (self.pascal_name(name), len(entries))]
        for devid, map_name in entries:
            lines.append("    (DeviceId: $%04X; Map: @%s)," % (devid, self.reference(map_name, current)))
        lines.append("    (DeviceId: 0; Map: nil));")
        return lines

    def text_list(self, name, body):
        labels = re.findall(r'"([^"]*)"', body)
        lines = ["  %s: array[0..%d] of PChar = (" % (self.pascal_name(name), len(labels))]
        for label in labels:
            lines.append("    %s," % pascal_string(label))
        lines.append("    nil);")
        return lines

    def dev_info(self, generation, name, body, calls):
        fields = {}
        for item in split_top(body):
            match = re.match(r"\.(\w+)\s*=\s*(.*)$", item.strip(), flags=re.S)
            if match:
                fields[match.group(1)] = match.group(2).strip()
        for field in fields:
            if field not in DEV_INFO_FIELDS:
                raise KeyError("pmc_dev_info field " + field)
        return fields

    def generate(self, generation, output):
        self.uses = set()
        text = self.sources[generation]
        fixups, calls = d3_devices(text, self.macros)
        body_lines = []
        infos = []
        for kind, name, body, _static in self.definitions[generation]:
            if kind == "structpmc_bit_map":
                body_lines += self.bit_map(name, body)
            elif kind == "structpmc_bit_map*":
                body_lines += self.map_list(name, body, generation)
            elif kind == "u8":
                body_lines += self.byte_list(name, body)
            elif kind == "structpmc_reg_map":
                body_lines += self.reg_map(name, body, generation)
            elif kind == "structpmc_info":
                body_lines += self.info_list(name, body, generation)
            elif kind == "char*":
                body_lines += self.text_list(name, body)
            elif kind == "u32":
                values = [self.macros.value(item) for item in split_top(body) if item.strip()]
                body_lines.append("  %s: array[0..%d] of LongWord = (%s);" % (
                    self.pascal_name(name), len(values) - 1, ", ".join("$%X" % value for value in values)))
            elif kind == "structpmc_dev_info":
                infos.append((name, self.dev_info(generation, name, body, calls)))
            else:
                raise KeyError(kind)
            body_lines.append("")
        for name, fields in infos:
            body_lines += self.dev_info_constant(generation, name, fields, fixups, calls)
            body_lines.append("")
        uses = sorted(self.uses - {self.unit_name(generation)})
        header = [
            "{",
            "  FreePascalOS",
            "  Copyright (C) 2026 Brandon Scott",
            "",
            "  This program is free software: you can redistribute it and/or modify",
            "  it under the terms of the GNU General Public License as published by",
            "  the Free Software Foundation, either version 3 of the License, or",
            "  (at your option) any later version.",
            "",
            "  This program is distributed in the hope that it will be useful,",
            "  but WITHOUT ANY WARRANTY; without even the implied warranty of",
            "  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the",
            "  GNU General Public License for more details.",
            "",
            "  You should have received a copy of the GNU General Public License",
            "  along with this program.  If not, see <https://www.gnu.org/licenses/>.",
            "}",
            "",
            "{",
            "  The Intel PMC core driver's tables for Linux 7.3.7's",
            "  drivers/platform/x86/intel/pmc/%s.c, written by" % generation,
            "  scripts/intel-pmc-maps.py from that file and core.h: the IP block",
            "  names and bits, LTR registers, low power mode maps and register",
            "  offsets are the reference's. Do not edit; run the script again.",
            "}",
            "unit %s;" % self.unit_name(generation),
            "",
            "{$mode objfpc}",
            "",
            "interface",
            "",
            "uses",
            "  " + ",\n  ".join(["Drivers.IntelPmcTypes"] + uses) + ";",
            "",
            "const",
        ]
        footer = ["implementation", "", "end."]
        path = os.path.join(output, self.unit_name(generation) + ".pas")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(header + body_lines + footer) + "\n")
        return path

    def dev_info_constant(self, generation, name, fields, fixups, calls):
        def ref(field):
            value = fields.get(field)
            if value is None:
                return "nil"
            return "@%s[0]" % self.reference(value.lstrip("&"), generation)

        def number(field):
            value = fields.get(field)
            return "$%X" % self.macros.value(value) if value is not None else "0"

        devices = []
        for routine in (fields.get("init"), fields.get("resume")):
            if routine in calls:
                devices = fixups[calls[routine]]
        initialization = fields.get("init")
        init_kind = "PmcInitializeGeneric"
        if initialization == "tgl_core_init":
            init_kind = "PmcInitializeTigerLake"
        elif initialization == "spt_core_init":
            init_kind = "PmcInitializeSunrisePoint"
        suspend = fields.get("suspend")
        if suspend not in (None, "cnl_suspend"):
            raise KeyError(suspend)
        requirement = fields.get("sub_req")
        requirement_kind = {None: "PmcRequirementsNone",
                            "pmc_core_pmt_get_lpm_req": "PmcRequirementsLpmTable",
                            "pmc_core_pmt_get_blk_sub_req": "PmcRequirementsBlockerTable"}[requirement]
        pmc_list = fields.get("pmc_list")
        count = 0
        if pmc_list is not None:
            for kind, list_name, body, _static in self.definitions[self.owner[pmc_list]]:
                if list_name == pmc_list:
                    count = len([item for item in split_top(body) if item.strip()])
        device_text = ", ".join("$%04X" % device for device in devices) or "0"
        padded = devices + [0] * (4 - len(devices))
        lines = ["  %s: TPmcDeviceInfo = (" % self.pascal_name(name),
                 "    DieManagementGuids: %s;" % ref("dmu_guids"),
                 "    PackageCStateGuid: %s;" % number("pc_guid"),
                 "    PackageCLtrBlockerOffset: %s;" % number("pkgc_ltr_blocker_offset"),
                 "    PackageCBlockerOffset: %s;" % number("pkgc_blocker_offset"),
                 "    PmcCount: %d;" % count,
                 "    PmcList: %s;" % ref("pmc_list"),
                 "    RegisterMapList: %s;" % ref("regmap_list"),
                 "    Map: %s;" % ("@" + self.reference(fields["map"].lstrip("&"), generation)),
                 "    PackageCLtrBlockerCounters: %s;" % ref("pkgc_ltr_blocker_counters"),
                 "    PackageCBlockerCounters: %s;" % ref("pkgc_blocker_counters"),
                 "    SuspendCannonLake: %s;" % ("True" if suspend == "cnl_suspend" else "False"),
                 "    Setup: %s;" % init_kind,
                 "    Requirements: %s;" % requirement_kind,
                 "    SsramHidden: %s;" % ("True" if fields.get("ssram_hidden") == "true" else "False"),
                 "    DieC6Offset: %s;" % number("die_c6_offset"),
                 "    D3DeviceCount: %d;" % len(devices),
                 "    D3Devices: (%s));" % ", ".join("$%04X" % device for device in padded)]
        del device_text
        if len(devices) > 4:
            raise ValueError("more than 4 D3 devices")
        return lines

    def cpu_unit(self, output):
        lines = [
            "{",
            "  FreePascalOS",
            "  Copyright (C) 2026 Brandon Scott",
            "",
            "  This program is free software: you can redistribute it and/or modify",
            "  it under the terms of the GNU General Public License as published by",
            "  the Free Software Foundation, either version 3 of the License, or",
            "  (at your option) any later version.",
            "",
            "  This program is distributed in the hope that it will be useful,",
            "  but WITHOUT ANY WARRANTY; without even the implied warranty of",
            "  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the",
            "  GNU General Public License for more details.",
            "",
            "  You should have received a copy of the GNU General Public License",
            "  along with this program.  If not, see <https://www.gnu.org/licenses/>.",
            "}",
            "",
            "{",
            "  intel_pmc_core_ids (Linux 7.3.7's drivers/platform/x86/intel/pmc/core.c)",
            "  with the models of arch/x86/include/asm/intel-family.h, written by",
            "  scripts/intel-pmc-maps.py. Do not edit; run the script again.",
            "}",
            "unit Drivers.IntelPmcModels;",
            "",
            "{$mode objfpc}",
            "",
            "interface",
            "",
            "uses",
            "  Drivers.IntelPmcTypes,",
            "  " + ",\n  ".join(self.unit_name(generation) for generation in GENERATIONS) + ";",
            "",
            "const",
            "  PmcCpuModels: array[0..%d] of TPmcCpuModel = (" % (len(self.cpu_table) - 1),
        ]
        for index, (model, info) in enumerate(self.cpu_table):
            family, number = self.models[model]
            end = "," if index < len(self.cpu_table) - 1 else ");"
            lines.append("    (Family: %d; Model: $%02X; Info: @%s)%s  { %s }" % (
                family, number, self.pascal_name(info), end, model))
        lines += ["", "implementation", "", "end."]
        path = os.path.join(output, "Drivers.IntelPmcModels.pas")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")
        return path


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    tree = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else "kernel/drivers/platform"
    generator = Generator(tree)
    for generation in GENERATIONS:
        print(generator.generate(generation, output))
    print(generator.cpu_unit(output))
    return 0


if __name__ == "__main__":
    sys.exit(main())
