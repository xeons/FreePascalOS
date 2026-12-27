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
"""Writes BrcmstbI2cTest.Linux.inc: Linux 7.3.7's i2c-brcmstb.c in
polling mode (the probe's register defaults and brcmstb_i2c_xfer with
everything it calls), drm_edid.c's drm_do_probe_ddc_edid and
drm_scdc_helper.c's read, write, scrambling, clock ratio and status,
compiled on the host against a model of the BSC controller with an
E-DDC EEPROM (256-byte segments behind the 0x30 pointer) and an SCDC
sink, each scenario's every register read, write and jiffies call
recorded with the results. BrcmstbI2cTest.pas replays the reads and
compares each access and result.

    python3 -I tools/BrcmstbI2cTest/make-brcmstb-i2c-values.py [linux-source]
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_LINUX = os.path.expanduser('~/Downloads/sources/linux-vc4/linux-7.3.7')

LICENSE = '''{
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
'''

# Scenarios: name, the bus speed, the model (sink present, bus hung,
# EDID blocks the EEPROM holds), and the operations.
#   ('edid', block, length)  drm_do_probe_ddc_edid
#   ('read', offset, size)   drm_scdc_read
#   ('write', offset, data)  drm_scdc_write
#   ('scrambling', on)       drm_scdc_set_scrambling
#   ('ratio', on)            drm_scdc_set_high_tmds_clock_ratio
#   ('status',)              drm_scdc_get_scrambling_status
#   ('raw', [(address, flags, length, data)])  brcmstb_i2c_xfer
SCENARIOS = [
    ('Probe97k', 97500, (True, False, 2), []),
    ('Probe375k', 375000, (True, False, 2), []),
    ('ProbeUnknown', 100000, (True, False, 2), []),
    ('EdidBase', 97500, (True, False, 2), [('edid', 0, 128)]),
    ('EdidExtension', 97500, (True, False, 2), [('edid', 1, 128)]),
    ('EdidSegment', 97500, (True, False, 4), [('edid', 2, 128), ('edid', 3, 128)]),
    ('EdidShort', 97500, (True, False, 2), [('edid', 0, 21)]),
    ('EdidNoSink', 97500, (False, False, 2), [('edid', 0, 128)]),
    ('EdidHung', 97500, (True, True, 2), [('edid', 0, 128)]),
    ('ScdcScramble', 97500, (True, False, 2),
     [('ratio', True), ('scrambling', True), ('status',), ('read', 0x20, 2), ('scrambling', False), ('ratio', False)]),
    ('ScdcWrite', 97500, (True, False, 2), [('write', 0x30, [1, 2, 3, 4, 5]), ('read', 0x30, 5), ('read', 0x01, 1)]),
    ('ScdcNoSink', 97500, (False, False, 2), [('status',), ('scrambling', True)]),
    ('RawLong', 97500, (True, False, 2),
     [('raw', [(0x54, 0, 1, [0x10]), (0x54, 1, 70, None)]),
      ('raw', [(0x54, 0, 40, list(range(0x40, 0x40 + 40)))])]),
    ('RawIgnoreNak', 97500, (False, False, 2), [('raw', [(0x37, 0x1000, 3, [9, 8, 7]), (0x37, 0x1001, 2, None)])]),
    ('RawNoStart', 97500, (True, False, 2), [('raw', [(0x54, 0, 1, [0x30]), (0x54, 0x4000, 2, [0xAA, 0xBB])]),
                                              ('read', 0x30, 2)]),
    ('RawTenBit', 97500, (True, False, 2), [('raw', [(0x154, 0x10, 2, [1, 2]), (0x154, 0x11, 3, None)])]),
]

HARNESS = r'''
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdbool.h>
#include <stddef.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef int32_t s32; typedef uint64_t u64;
typedef long ssize_t_;
#define __iomem
#define GENMASK(h, l) (((~0u) << (l)) & (~0u >> (31 - (h))))
#define BIT(n) (1u << (n))
#define BITS_PER_BYTE 8
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define EREMOTEIO 121
#define ETIMEDOUT 110
#define EPROTO 71
#define ENXIO 6
#define ENOMEM 12
#define I2C_M_RD 0x0001
#define I2C_M_TEN 0x0010
#define I2C_M_IGNORE_NAK 0x1000
#define I2C_M_NOSTART 0x4000
#define barrier() ((void)0)
#define cpu_relax() ((void)0)
#define dev_dbg(...) ((void)0)
#define dev_warn(...) ((void)0)
#define drm_dbg_kms(...) ((void)0)
#define DRM_DEBUG_KMS(...) ((void)0)
#define msecs_to_jiffies(m) (m)
#define time_after(a, b) ((long)((b) - (a)) < 0)
#define kmalloc(s, f) the_heap
#define kfree(p) ((void)0)
#define EDID_LENGTH 128
#define DDC_SEGMENT_ADDR 0x30
#define DDC_ADDR 0x50
#define SCDC_I2C_SLAVE_ADDRESS 0x54
#define SCDC_TMDS_CONFIG 0x20
#define SCDC_TMDS_BIT_CLOCK_RATIO_BY_40 (1 << 1)
#define SCDC_SCRAMBLING_ENABLE (1 << 0)
#define SCDC_SCRAMBLER_STATUS 0x21
#define SCDC_SCRAMBLING_STATUS (1 << 0)
#define usleep_range(a, b) ((void)0)
#define EXPORT_SYMBOL(s)
static u8 the_heap[256];
struct i2c_msg { u16 addr; u16 flags; u16 len; u8 *buf; };
struct i2c_adapter { const char *name; };
static struct i2c_adapter the_adapter;
#define i2c_get_adapdata(a) (&the_dev)
struct completion { int done; };
struct device { int unused; };
#define init_completion(c) ((void)0)
#define reinit_completion(c) ((void)0)
#define wait_for_completion_timeout(c, t) 1
#define complete(c) ((void)0)
typedef int irqreturn_t;
#define IRQ_NONE 0
#define IRQ_HANDLED 1
static unsigned long the_jiffies;
static unsigned long read_jiffies(void) { unsigned long v = the_jiffies; the_jiffies += 7; printf("J %lu\n", v); return v; }
#define jiffies read_jiffies()

/* The model. */
static u32 regs[0x58 / 4];
static bool sink_present, bus_hung;
static u8 eeprom[4 * 256];
static u8 scdc_regs[256];
static int segment, offset_eeprom, offset_scdc, current_device, phase;
static bool addressed_ok;

static void model_byte_written(u8 b)
{
  if (current_device == 0x30) segment = b;
  else if (current_device == 0x50) { if (phase == 0) offset_eeprom = segment * 256 + b; }
  else if (current_device == 0x54) { if (phase == 0) offset_scdc = b; else scdc_regs[offset_scdc++ & 255] = b; }
  phase++;
}

static u8 model_byte_read(void)
{
  if (current_device == 0x50) return eeprom[(offset_eeprom++) & 1023];
  if (current_device == 0x54) return scdc_regs[(offset_scdc++) & 255];
  return 0xFF;
}

static void model_run(u32 enable)
{
  u32 count = regs[0x24 / 4] & 0x3f;
  bool read = regs[0x28 / 4] & 1;
  bool ignore = regs[0x50 / 4] & 2;
  bool nak = false;
  u32 i;
  if (bus_hung) { regs[0x2c / 4] = enable & ~0x06u; return; }
  if (!(enable & 0x20)) {
    u32 chip = regs[0x00 / 4] & 0xff;
    int device = chip >> 1;
    current_device = device;
    phase = 0;
    addressed_ok = sink_present && (device == 0x30 || device == 0x50 || device == 0x54 || (chip & 0xf8) == 0xf0);
    if (!addressed_ok) nak = true;
  }
  for (i = 0; i < count; i++) {
    if (read) {
      u8 b = addressed_ok ? model_byte_read() : 0xFF;
      regs[0x30 / 4 + i / 4] = (regs[0x30 / 4 + i / 4] & ~(0xffu << (8 * (i % 4)))) | ((u32)b << (8 * (i % 4)));
    } else if (addressed_ok) {
      model_byte_written((regs[0x04 / 4 + i / 4] >> (8 * (i % 4))) & 0xff);
    }
  }
  if (!(enable & 0x10)) { segment = 0; }
  /* INTRP and NOACK are status: what is written to them is not kept. */
  regs[0x2c / 4] = (enable & ~0x06u) | 0x02 | ((nak && !ignore) ? 0x04 : 0);
}

static u32 ioread32(void *address)
{
  u32 offset = (u32)(uintptr_t)address;
  u32 v = regs[offset / 4];
  printf("R %u %u\n", offset, v);
  return v;
}

static void iowrite32(u32 value, void *address)
{
  u32 offset = (u32)(uintptr_t)address;
  printf("W %u %u\n", offset, value);
  if (offset == 0x2c) {
    if (value & 1) model_run(value);
    else regs[0x2c / 4] = value & ~0x06u;
  } else
    regs[offset / 4] = value;
}

static inline u8 i2c_8bit_addr_from_msg(const struct i2c_msg *msg)
{ return (msg->addr << 1) | (msg->flags & I2C_M_RD ? 1 : 0); }
static inline u8 i2c_10bit_addr_hi_from_msg(const struct i2c_msg *msg)
{ return 0xf0 | ((msg->addr & GENMASK(9, 8)) >> 7) | (msg->flags & I2C_M_RD ? 1 : 0); }
static inline u8 i2c_10bit_addr_lo_from_msg(const struct i2c_msg *msg)
{ return msg->addr & 0xff; }
'''


def read(path):
    with open(path) as stream:
        return stream.read()


def function_text(text, name):
    match = re.search(r'^(?:[a-z][^\n;=]*[ *])?' + re.escape(name) + r'\([^;]*?\)\s*\{', text, re.M | re.S)
    if match is None:
        sys.exit('no function ' + name)
    start = match.start()
    before = text.rfind('\n', 0, start - 1)
    previous = text[before + 1:start - 1]
    if re.match(r'^(static |const |unsigned |struct |enum |void|int|u8|u16|u32|u64|bool|ssize_t)', previous) and \
            not previous.rstrip().endswith((';', '}', ')')):
        start = before + 1
    end = text.index('\n}\n', match.start())
    return text[start:end + 3]


def harness(linux):
    i2c = read(os.path.join(linux, 'drivers/i2c/busses/i2c-brcmstb.c'))
    edid = read(os.path.join(linux, 'drivers/gpu/drm/drm_edid.c'))
    scdc = read(os.path.join(linux, 'drivers/gpu/drm/display/drm_scdc_helper.c'))
    out = [HARNESS]
    # The constants, register map, speeds and device structure.
    start = i2c.index('#define N_DATA_REGS')
    end = i2c.index('/* register accessors')
    out.append(i2c[start:end])
    out.append('static struct brcmstb_i2c_dev the_dev;\n#define __bsc_readl(_reg) ioread32(_reg)\n#define __bsc_writel(_val, _reg) iowrite32(_val, _reg)\n')
    out.append(i2c[i2c.index('#define bsc_readl(_dev, _reg)'):i2c.index('static inline int brcmstb_i2c_get_xfersz')])
    for name in ('brcmstb_i2c_get_xfersz', 'brcmstb_i2c_get_data_regsz', 'brcmstb_i2c_enable_disable_irq',
                 'brcmstb_i2c_wait_if_busy', 'brcmstb_i2c_wait_for_completion', 'brcmstb_set_i2c_start_stop',
                 'brcmstb_send_i2c_cmd', 'brcmstb_i2c_xfer_bsc_data', 'brcmstb_i2c_write_data_byte',
                 'brcmstb_i2c_do_addr', 'brcmstb_i2c_xfer', 'brcmstb_i2c_set_bus_speed',
                 'brcmstb_i2c_set_bsc_reg_defaults'):
        out.append(function_text(i2c, name))
    out.append('static struct bsc_regs the_regmap;\n'
               'static int i2c_transfer(struct i2c_adapter *a, struct i2c_msg *m, int n)\n'
               '{ return brcmstb_i2c_xfer(&the_adapter, m, n); }\n')
    out.append(function_text(edid, 'drm_do_probe_ddc_edid'))
    out.append('struct drm_connector { struct i2c_adapter *ddc; void *dev; int base_id; const char *name; };\n')
    for name in ('drm_scdc_read', 'drm_scdc_write'):
        out.append(function_text(scdc, name).replace('ssize_t drm', 'static long drm'))
    out.append('static inline int drm_scdc_readb(struct i2c_adapter *a, u8 o, u8 *v) { return drm_scdc_read(a, o, v, 1); }\n'
               'static inline int drm_scdc_writeb(struct i2c_adapter *a, u8 o, u8 v) { return drm_scdc_write(a, o, &v, 1); }\n')
    for name in ('drm_scdc_get_scrambling_status', 'drm_scdc_set_scrambling', 'drm_scdc_set_high_tmds_clock_ratio'):
        out.append('static ' + function_text(scdc, name))
    out.append(main_text())
    return ''.join(out).replace('connector->base.id', '0')


def c_bytes(data):
    return '{ %s }' % ', '.join(str(v) for v in data)


def main_text():
    lines = ['int main(void)\n{\n  struct drm_connector connector = { &the_adapter, 0, 0, "" };\n  u8 buffer[256];\n  int i, r;\n'
             '  for (i = 0; i < 4 * 256; i++) eeprom[i] = (u8)(i * 37 + (i >> 8) * 101 + 11);\n']
    for name, hertz, (present, hung, blocks), operations in SCENARIOS:
        lines.append('  memset(regs, 0, sizeof(regs)); memset(&the_regmap, 0, sizeof(the_regmap));\n'
                     '  memset(scdc_regs, 0, sizeof(scdc_regs)); for (i = 0; i < 256; i++) scdc_regs[i] = (u8)(i ^ 0x5A);\n'
                     '  scdc_regs[0x20] = 0; scdc_regs[0x21] = 0;\n'
                     '  segment = 0; the_jiffies = 1000; sink_present = %d; bus_hung = 0;\n'
                     '  the_dev.bsc_regmap = &the_regmap; the_dev.base = 0; the_dev.irq = -1; the_dev.clk_freq_hz = %d;\n'
                     '  the_dev.data_regsz = 4;\n'
                     '  printf("B %s\\n");\n'
                     '  brcmstb_i2c_enable_disable_irq(&the_dev, INT_DISABLE);\n'
                     '  brcmstb_i2c_set_bsc_reg_defaults(&the_dev);\n'
                     '  bus_hung = %d;\n' % (present, hertz, name, hung))
        for operation in operations:
            kind = operation[0]
            lines.append('  memset(buffer, 0xEE, sizeof(buffer));\n')
            if kind == 'edid':
                lines.append('  r = drm_do_probe_ddc_edid(&the_adapter, buffer, %d, %d);\n' % operation[1:])
                lines.append('  printf("T %%d\\n", r); printf("D"); for (i = 0; i < %d; i++) printf(" %%u", buffer[i]); '
                             'printf("\\n");\n' % operation[2])
            elif kind == 'read':
                lines.append('  r = drm_scdc_read(&the_adapter, %d, buffer, %d);\n' % operation[1:])
                lines.append('  printf("T %%d\\n", r); printf("D"); for (i = 0; i < %d; i++) printf(" %%u", buffer[i]); '
                             'printf("\\n");\n' % operation[2])
            elif kind == 'write':
                lines.append('  { static u8 data[] = %s; r = drm_scdc_write(&the_adapter, %d, data, %d); }\n'
                             % (c_bytes(operation[2]), operation[1], len(operation[2])))
                lines.append('  printf("T %d\\n", r); printf("D\\n");\n')
            elif kind == 'scrambling':
                lines.append('  r = drm_scdc_set_scrambling(&connector, %d); printf("T %%d\\n", r); printf("D\\n");\n'
                             % operation[1])
            elif kind == 'ratio':
                lines.append('  r = drm_scdc_set_high_tmds_clock_ratio(&connector, %d); printf("T %%d\\n", r); '
                             'printf("D\\n");\n' % operation[1])
            elif kind == 'status':
                lines.append('  r = drm_scdc_get_scrambling_status(&connector); printf("T %d\\n", r); printf("D\\n");\n')
            elif kind == 'raw':
                messages = operation[1]
                lines.append('  {\n    struct i2c_msg m[%d];\n' % len(messages))
                total = 0
                for index, (address, flags, length, data) in enumerate(messages):
                    if data is None:
                        lines.append('    m[%d].addr = %d; m[%d].flags = %d; m[%d].len = %d; m[%d].buf = buffer + %d;\n'
                                     % (index, address, index, flags, index, length, index, total))
                        total += length
                    else:
                        lines.append('    static u8 d%d[] = %s;\n    m[%d].addr = %d; m[%d].flags = %d; m[%d].len = %d; '
                                     'm[%d].buf = d%d;\n' % (index, c_bytes(data), index, address, index, flags, index,
                                                              length, index, index))
                lines.append('    r = brcmstb_i2c_xfer(&the_adapter, m, %d);\n  }\n' % len(messages))
                lines.append('  printf("T %%d\\n", r); printf("D"); for (i = 0; i < %d; i++) printf(" %%u", buffer[i]); '
                             'printf("\\n");\n' % total)
        lines.append('  printf("E\\n");\n')
    lines.append('  return 0;\n}\n')
    return ''.join(lines)


def compile_and_run(source):
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, 'bsc.c')
        with open(path, 'w') as stream:
            stream.write(source)
        program = os.path.join(work, 'bsc')
        build = subprocess.run(['cc', '-O0', '-w', '-o', program, path], capture_output=True, text=True)
        if build.returncode != 0:
            sys.stderr.write(build.stderr[:6000])
            sys.exit('the harness did not compile')
        run = subprocess.run([program], capture_output=True, text=True)
        if run.returncode != 0:
            sys.exit('the harness failed')
        return run.stdout.splitlines()


def pascal_bytes(data):
    if not data:
        return '[]'
    return '[' + ', '.join(str(v) for v in data) + ']'


def write_test(lines):
    out = [LICENSE, '\n{ Written by tools/BrcmstbI2cTest/make-brcmstb-i2c-values.py from Linux 7.3.7: do not edit. }\n\n']
    traces = {}
    results = {}
    name = None
    for line in lines:
        parts = line.split()
        if parts[0] == 'B':
            name = parts[1]
            traces[name] = []
            results[name] = []
        elif parts[0] == 'E':
            name = None
        elif parts[0] == 'R':
            traces[name].append((0, int(parts[1]), int(parts[2])))
        elif parts[0] == 'W':
            traces[name].append((1, int(parts[1]), int(parts[2])))
        elif parts[0] == 'J':
            traces[name].append((2, 0, int(parts[1])))
        elif parts[0] == 'T':
            results[name].append([int(parts[1])])
        elif parts[0] == 'D':
            results[name][-1].append([int(v) for v in parts[1:]])
    out.append('const\n')
    for scenario in SCENARIOS:
        name = scenario[0]
        steps = traces[name]
        out.append('  Linux%s: array[0..%d] of TBscStep = (\n' % (name, len(steps) - 1))
        out.append(',\n'.join('    (Kind: %d; Offset: $%02X; Value: $%08X)' % step for step in steps) + ');\n')
    out.append('\nprocedure RunScenarios;\nbegin\n')
    for name, hertz, (present, hung, blocks), operations in SCENARIOS:
        out.append("  StartScenario('%s', Linux%s, %d);\n" % (name, name, hertz))
        for operation, (result, data) in zip(operations, results[name]):
            kind = operation[0]
            if kind == 'edid':
                out.append('  CheckEdid(%d, %d, %d, %s);\n' % (operation[1], operation[2], result, pascal_bytes(data)))
            elif kind == 'read':
                out.append('  CheckScdcRead($%02X, %d, %d, %s);\n' % (operation[1], operation[2], result,
                                                                     pascal_bytes(data)))
            elif kind == 'write':
                out.append('  CheckScdcWrite($%02X, %s, %d);\n' % (operation[1], pascal_bytes(operation[2]), result))
            elif kind == 'scrambling':
                out.append('  CheckScdcBit(False, %s, %d);\n' % ('True' if operation[1] else 'False', result))
            elif kind == 'ratio':
                out.append('  CheckScdcBit(True, %s, %d);\n' % ('True' if operation[1] else 'False', result))
            elif kind == 'status':
                out.append('  CheckScdcStatus(%d);\n' % result)
            elif kind == 'raw':
                out.append('  ClearMessages;\n')
                for address, flags, length, payload in operation[1]:
                    out.append('  AddMessage($%X, $%X, %d, %s);\n' % (address, flags, length,
                                                                     pascal_bytes(payload or [])))
                out.append('  CheckRaw(%d, %s);\n' % (result, pascal_bytes(data)))
        out.append("  EndScenario;\n")
    out.append('end;\n')
    with open(os.path.join(HERE, 'BrcmstbI2cTest.Linux.inc'), 'w') as stream:
        stream.write(''.join(out))
    return sum(len(t) for t in traces.values())


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_LINUX
    lines = compile_and_run(harness(linux))
    steps = write_test(lines)
    print('%d scenarios, %d register steps' % (len(SCENARIOS), steps))


if __name__ == '__main__':
    main()
