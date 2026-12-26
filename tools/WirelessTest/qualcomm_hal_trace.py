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

"""
Part of make-qualcomm-wlan.py: Linux's ath11k hal.c itself compiled on the
host with stubs for the kernel, run through a scenario of ring setups and
ring access, every register read and write traced, into
tools/WirelessTest/WirelessTest.QualcommHalTrace.inc. The host test runs
QualcommWireless.Hal through the same scenario and compares the traces.
"""

import os
import re
import subprocess
import sys
import tempfile

HAL_STUBS = r"""
typedef int spinlock_t;
struct lock_class_key { int unused; };
struct device { int unused; };
#define __iomem
#define spin_lock_init(l) (*(l) = 0)
#define spin_lock_bh(l) do { } while (0)
#define spin_unlock_bh(l) do { } while (0)
#define lockdep_set_class(l, k) do { } while (0)
#define lockdep_register_key(k) do { } while (0)
#define lockdep_unregister_key(k) do { } while (0)
#define lockdep_assert_held(l) do { } while (0)
#define WARN_ON(x) (x)
#define likely(x) (x)
#define unlikely(x) (x)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define dma_rmb() do { } while (0)
#define dma_wmb() do { } while (0)
#define dma_mb() do { } while (0)
#define mb() do { } while (0)
#define prefetch(x) do { } while (0)
#define dma_sync_single_for_cpu(d, a, s, r) do { } while (0)
#define IS_ENABLED(x) 0
#define EINVAL 22
#define EXPORT_SYMBOL(x)
#define kfree free
#define jiffies 0
#define ath11k_warn(ab, ...) do { } while (0)
#define ath11k_err(ab, ...) do { } while (0)
#define ath11k_dbg(ab, ...) do { } while (0)
static char trace[1 << 20];
static size_t trace_at;
#define TRACE(...) (trace_at += snprintf(trace + trace_at, sizeof(trace) - trace_at, __VA_ARGS__))
static unsigned long long next_bus = 0x40000000;
static void *dma_alloc_coherent(struct device *d, size_t size, dma_addr_t *bus, int flags)
{
	void *p = calloc(1, size);
	*bus = next_bus;
	next_bus += (size + 0xfff) & ~0xfffULL;
	return p;
}
static void dma_free_coherent(struct device *d, size_t size, void *p, dma_addr_t bus) { free(p); }
"""

HAL_BASE = r"""
struct ath11k_base {
	struct ath11k_hal hal;
	struct { const struct ath11k_hw_regs *regs; bool supports_shadow_regs; u32 hw_rev; } hw_params;
	char *mem, *mem_ce;
	struct device *dev;
};
static u32 ath11k_hif_read32(struct ath11k_base *ab, u32 address)
{
	TRACE("r%x ", address);
	return 0xa5a50000 | (address & 0xffff);
}
static void ath11k_hif_write32(struct ath11k_base *ab, u32 address, u32 value)
{
	TRACE("w%x=%x ", address, value);
}
"""

ACCESS = r"""{
	struct hal_srng *src = &ab->hal.srng_list[ath11k_hal_srng_get_ring_id(ab, HAL_CE_SRC, 0, 0)];
	struct hal_srng *dst = &ab->hal.srng_list[ath11k_hal_srng_get_ring_id(ab, HAL_REO_DST, 0, 0)];
	struct hal_srng *lmac = &ab->hal.srng_list[ath11k_hal_srng_get_ring_id(ab, HAL_RXDMA_BUF, 0, 1)];
	u32 *d;
	ath11k_hal_srng_access_begin(ab, src);
	TRACE("f%d ", ath11k_hal_srng_src_num_free(ab, src, false));
	for (i = 0; i < 17; i++) {
		d = ath11k_hal_srng_src_get_next_entry(ab, src);
		TRACE("e%d ", d ? (int)(d - src->ring_base_vaddr) : -1);
		if (d) ath11k_hal_ce_src_set_desc(d, 0x123456789aULL + i, 100 + i, i, i & 1);
	}
	ath11k_hal_srng_access_end(ab, src);
	*src->u.src_ring.tp_addr = 5 * src->entry_size;
	ath11k_hal_srng_access_begin(ab, src);
	TRACE("f%d ", ath11k_hal_srng_src_num_free(ab, src, true));
	for (i = 0; i < 7; i++) {
		d = ath11k_hal_srng_src_reap_next(ab, src);
		TRACE("p%d ", d ? (int)(d - src->ring_base_vaddr) : -1);
	}
	for (i = 0; i < 7; i++) {
		d = ath11k_hal_srng_src_get_next_reaped(ab, src);
		TRACE("g%d ", d ? (int)(d - src->ring_base_vaddr) : -1);
	}
	ath11k_hal_srng_access_end(ab, src);
	TRACE("h%x ", src->u.src_ring.hp);
	for (i = 0; i < 16 * 4; i++) TRACE("%x,", src->ring_base_vaddr[i]);
	*dst->u.dst_ring.hp_addr = 3 * dst->entry_size;
	ath11k_hal_srng_access_begin(ab, dst);
	TRACE("f%d ", ath11k_hal_srng_dst_num_free(ab, dst, false));
	for (i = 0; i < 4; i++) {
		d = ath11k_hal_srng_dst_get_next_entry(ab, dst);
		TRACE("e%d ", d ? (int)(d - dst->ring_base_vaddr) : -1);
	}
	ath11k_hal_srng_access_end(ab, dst);
	ath11k_hal_srng_access_begin(ab, lmac);
	for (i = 0; i < 3; i++) ath11k_hal_srng_src_get_next_entry(ab, lmac);
	ath11k_hal_srng_access_end(ab, lmac);
	TRACE("l%x,%llx,%llx ", ab->hal.wrp.vaddr[lmac->ring_id - HAL_SRNG_RING_ID_LMAC1_ID_START],
	      (unsigned long long)ath11k_hal_srng_get_hp_addr(ab, lmac),
	      (unsigned long long)ath11k_hal_srng_get_tp_addr(ab, lmac));
}"""

# The rings both sides set up: type, number, mac, entries, flags, MSI
# address, MSI data, low threshold, maximum buffer length.
HAL_RINGS = [
    ('HAL_CE_SRC', 0, 0, 16, 0, 0, 0, 0, 0),
    ('HAL_CE_DST', 1, 0, 16, 0, 0, 0, 0, 2048),
    ('HAL_CE_DST_STATUS', 1, 0, 16, 'HAL_SRNG_FLAGS_MSI_INTR', 0xfee00000, 0x31, 0, 0),
    ('HAL_REO_DST', 0, 0, 32, 'HAL_SRNG_FLAGS_MSI_INTR', 0x1fee01000, 0x42, 0, 0),
    ('HAL_TCL_DATA', 0, 0, 32, 0, 0, 0, 0, 0),
    ('HAL_REO_CMD', 0, 0, 8, 'HAL_SRNG_FLAGS_LOW_THRESH_INTR_EN', 0, 0, 2, 0),
    ('HAL_WBM_IDLE_LINK', 0, 0, 64, 0, 0, 0, 0, 0),
    ('HAL_WBM2SW_RELEASE', 1, 0, 16, 0, 0, 0, 0, 0),
    ('HAL_RXDMA_BUF', 0, 1, 32, 0, 0, 0, 0, 0),
    ('HAL_RXDMA_DST', 0, 0, 16, 0, 0, 0, 0, 0),
]
# Register table, supports_shadow_regs.
HAL_SCENARIOS = [('ipq8074_regs', False), ('qca6390_regs', True), ('wcn6855_regs', True),
                 ('qcn9074_regs', False)]


def hal_trace(generator, linux):
    base = os.path.join(linux, generator.BASE)
    program = [generator.PRELUDE, HAL_STUBS]
    for name in ['hal_desc.h', 'rx_desc.h', 'hal.h', 'hal_tx.h']:
        for item in generator.parse_file(os.path.join(base, name), name):
            if item.kind != 'forward':
                program.append(item.text)
    hw_h = generator.strip_comments(open(os.path.join(base, 'hw.h')).read())
    program.append(re.search(r'^struct ath11k_hw_regs \{.*?^\};', hw_h, re.M | re.S).group(0))
    program.append(re.search(r'^#define ATH11K_CE_OFFSET.*$', hw_h, re.M).group(0))
    hw_c = generator.strip_comments(open(os.path.join(base, 'hw.c')).read())
    for name, _ in HAL_SCENARIOS:
        program.append(generator.block_after(hw_c, hw_c.index('const struct ath11k_hw_regs %s = ' % name)))
    program.append(HAL_BASE)
    hal_c = generator.strip_comments(open(os.path.join(base, 'hal.c')).read())
    hal_c = '\n'.join(line for line in hal_c.split('\n') if not line.startswith('#include'))
    hal_c = hal_c[:hal_c.index('void ath11k_hal_dump_srng_stats')]
    program.append(hal_c)
    main = ['int main(void) {', 'static u32 rings[16][4096];']
    for scenario, (regs, shadow) in enumerate(HAL_SCENARIOS):
        main.append('{ static struct ath11k_base abv; struct ath11k_base *ab = &abv; char memory[4]; int i, id;')
        main.append('memset(&abv, 0, sizeof(abv)); memset(rings, 0, sizeof(rings)); next_bus = 0x40000000; '
                    'trace_at = 0; trace[0] = 0;')
        main.append('ab->mem = ab->mem_ce = memory; ab->hw_params.regs = &%s; '
                    'ab->hw_params.supports_shadow_regs = %d;' % (regs, int(shadow)))
        main.append('ath11k_hal_srng_init(ab);')
        if shadow:
            main.append('ath11k_hal_srng_shadow_config(ab);')
            # ath11k_ce_shadow_config for the copy engine rings set up below.
            main.append('ath11k_hal_srng_update_shadow_config(ab, HAL_CE_SRC, 0); '
                        'ath11k_hal_srng_update_shadow_config(ab, HAL_CE_DST, 1); '
                        'ath11k_hal_srng_update_shadow_config(ab, HAL_CE_DST_STATUS, 1);')
            main.append('for (i = 0; i < ab->hal.num_shadow_reg_configured; i++) '
                        'TRACE("s%x ", ab->hal.shadow_reg_addr[i]);')
        for index, (kind, number, mac, entries, flags, msi, data, low, maximum) in enumerate(HAL_RINGS):
            main.append('{ struct hal_srng_params p; memset(&p, 0, sizeof(p)); '
                        'p.ring_base_vaddr = rings[%d]; p.ring_base_paddr = 0x80000000ULL + %d * 0x10000; '
                        'p.num_entries = %d; p.flags = %s; p.msi_addr = 0x%xULL; p.msi_data = 0x%x; '
                        'p.low_threshold = %d; p.max_buffer_len = %d; p.intr_batch_cntr_thres_entries = 1; '
                        'p.intr_timer_thres_us = 8; '
                        'id = ath11k_hal_srng_setup(ab, %s, %d, %d, &p); TRACE("id%%d ", id); }' % (
                            index, index, entries, flags or 0, msi, data, low, maximum, kind, number, mac))
        main.append(ACCESS)
        main.append('printf("TRACE %d %%s\\n", trace); }' % scenario)
    main.append('return 0; }')
    program.append('\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        source = os.path.join(scratch, 'hal.c')
        binary = os.path.join(scratch, 'hal')
        open(source, 'w').write('\n'.join(program) + '\n')
        result = subprocess.run(['gcc', '-w', '-o', binary, source], capture_output=True, text=True)
        if result.returncode:
            keep = os.path.join(generator.ROOT, 'build', 'qualcomm-hal-trace.c')
            os.makedirs(os.path.dirname(keep), exist_ok=True)
            open(keep, 'w').write(open(source).read())
            sys.exit('hal.c did not compile (kept as %s):\n%s' % (keep, result.stderr[:4000]))
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    camel = generator.camel
    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py: Linux 7.3.7\'s ath11k hal.c compiled',
           '  on the host and run through the scenario below: every register read (answered',
           '  $A5A50000 or the offset\'s low 16 bits) and write, ring id, free count, entry and',
           '  the source ring\'s descriptors. Do not edit. }', '', 'type',
           '  TAth11kHalTraceRing = record', '    RingType: LongWord;',
           '    RingNumber, MacId: Integer;', '    Entries, Flags: LongWord;', '    MsiAddress: QWord;',
           '    MsiData, LowThreshold, MaximumBufferLength: LongWord;', '  end;',
           '  TAth11kHalTraceScenario = record', '    RegisterTable: string;', '    Shadow: Boolean;',
           '    Trace: string;', '  end;', '', 'const',
           '  Ath11kHalTraceRings: array[0..%d] of TAth11kHalTraceRing = (' % (len(HAL_RINGS) - 1)]
    rows = []
    for kind, number, mac, entries, flags, msi, data, low, maximum in HAL_RINGS:
        rows.append('    (RingType: %s; RingNumber: %d; MacId: %d; Entries: %d; Flags: %s; MsiAddress: $%X; '
                    'MsiData: $%X; LowThreshold: %d; MaximumBufferLength: %d)' % (
                        camel(kind), number, mac, entries, camel(flags) if flags else '0', msi, data, low,
                        maximum))
    out.append(',\n'.join(rows) + ');')
    out.append('  Ath11kHalTraceScenarios: array[0..%d] of TAth11kHalTraceScenario = (' % (
        len(HAL_SCENARIOS) - 1))
    rows = []
    for line in output:
        _, index, trace = line.split(' ', 2)
        regs, shadow = HAL_SCENARIOS[int(index)]
        chunks = [trace[i:i + 100] for i in range(0, len(trace), 100)]
        rows.append("    (RegisterTable: '%s'; Shadow: %s; Trace:\n      '%s')" % (
            regs, 'True' if shadow else 'False', "' +\n      '".join(chunks)))
    out.append(',\n'.join(rows) + ');')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommHalTrace.inc'), out)
