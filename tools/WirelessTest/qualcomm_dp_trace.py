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
Part of make-qualcomm-wlan.py: Linux's ath11k data path set-up itself
(dp.c's ath11k_dp_alloc with its rings and link descriptors, dp_rx.c's
ath11k_dp_pdev_reo_setup, ath11k_dp_pdev_alloc and the RX buffer
replenish, dp_tx.c's HTT SRNG set-up and RX ring selection messages,
hal_tx.c, hal_rx.c's REO command ring and buffer address, hw.c's
reo_setup) over hal.c, compiled on the host with stubs, for three chips.
Every register read and write, every HTT message and a hash of every
ring's memory go into tools/WirelessTest/WirelessTest.QualcommDpTrace.inc;
the host test runs QualcommWireless.DataPath with the same allocator and
compares.
"""

import os
import re
import subprocess
import sys
import tempfile

import qualcomm_hal_trace
import qualcomm_wmi_trace

DP_STUBS = r"""
struct idr { void **slots; int size; };
#define idr_init(i) ((i)->slots = calloc(20000, sizeof(void *)), (i)->size = 20000)
static int idr_alloc(struct idr *i, void *p, int start, int end, int flags)
{
	int n;
	for (n = start; n < end && n < i->size; n++)
		if (!i->slots[n]) { i->slots[n] = p; return n; }
	return -28;
}
#define idr_remove(i, n) ((i)->slots[n] = NULL)
#define atomic_set(a, v) (*(a) = (v))
typedef int atomic_t;
#define init_waitqueue_head(w) (*(w) = 0)
typedef int wait_queue_head_t;
struct timer_list { int unused; };
#define timer_setup(t, f, x) do { } while (0)
#define INIT_LIST_HEAD(l) do { } while (0)
struct list_head { void *n, *p; };
#define GFP_KERNEL 0
#define GFP_ATOMIC 0
#define ENOMEM 12
#define ENOENT 2
#define DMA_FROM_DEVICE 2
#define PTR_ALIGN(p, a) ((typeof(p))((((unsigned long)(p)) + (a) - 1) & ~((unsigned long)(a) - 1)))
#define IS_ALIGNED(x, a) (((x) & ((a) - 1)) == 0)
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define lower_32_bits(n) ((u32)(n))
#define upper_32_bits(n) ((u32)((u64)(n) >> 32))
#define fallthrough do { } while (0)
static int fls(unsigned int x) { int r = 0; while (x) { r++; x >>= 1; } return r; }
#define kmalloc(n, f) calloc(1, n)
#define dma_alloc_noncoherent(d, s, b, dir, f) dma_alloc_coherent(d, s, b, f)
#define dma_free_noncoherent(d, s, p, b, dir) dma_free_coherent(d, s, p, b)
static unsigned long long next_rx_bus = 0x100000000ULL;
struct sk_buff { u8 *data; u32 len; u8 cb[48]; u8 *head; };
struct ath11k_skb_rxcb { dma_addr_t paddr; };
#define ATH11K_SKB_RXCB(s) ((struct ath11k_skb_rxcb *)(s)->cb)
static struct sk_buff *dev_alloc_skb(u32 size)
{
	struct sk_buff *s = calloc(1, sizeof(*s));
	s->head = aligned_alloc(128, 2048);
	s->data = s->head;
	return s;
}
#define skb_tailroom(s) 2048
#define skb_pull(s, n) ((s)->data += (n))
#define dev_kfree_skb_any(s) free(s)
static dma_addr_t dma_map_single(struct device *d, void *p, size_t n, int dir)
{
	dma_addr_t b = next_rx_bus;
	next_rx_bus += 0x800;
	return b;
}
#define dma_mapping_error(d, a) 0
#define dma_unmap_single(d, a, n, dir) do { } while (0)
static struct sk_buff *ath11k_htc_alloc_skb(struct ath11k_base *ab, int size)
{
	struct sk_buff *s = calloc(1, sizeof(*s));
	s->head = calloc(1, 4096);
	s->data = s->head + 64;
	return s;
}
#define skb_put(s, n) ((s)->len += (n))
"""

DP_BASE = r"""
struct ath11k_hw_ops_stub { void (*reo_setup)(struct ath11k_base *); void (*tx_mesh_enable)(struct ath11k_base *, struct hal_tcl_data_cmd *); };
struct ath11k_dp {
	struct ath11k_base *ab;
	int eid;
	struct dp_link_desc_bank link_desc_banks[DP_LINK_DESC_BANKS_MAX];
	struct dp_srng wbm_idle_ring, wbm_desc_rel_ring, tcl_cmd_ring, tcl_status_ring, reo_reinject_ring,
		rx_rel_ring, reo_except_ring, reo_cmd_ring, reo_status_ring;
	struct dp_srng reo_dst_ring[DP_REO_DST_RING_MAX];
	struct dp_tx_ring tx_ring[DP_TCL_NUM_RING_MAX];
	struct hal_wbm_idle_scatter_list scatter_list[DP_IDLE_SCATTER_BUFS_MAX];
	struct list_head reo_cmd_list, reo_cmd_cache_flush_list, dp_full_mon_mpdu_list;
	u32 reo_cmd_cache_flush_count;
	spinlock_t reo_cmd_lock;
	int reo_cmd_timer, tx_ring_timer[DP_TCL_NUM_RING_MAX];
};
struct ath11k_mon_data {
	struct dp_link_desc_bank link_desc_banks[DP_LINK_DESC_BANKS_MAX];
	u32 mon_last_buf_cookie;
	u64 mon_last_linkdesc_paddr;
	spinlock_t mon_lock;
};
struct ath11k_pdev_dp {
	u32 mac_id;
	atomic_t num_tx_pending;
	wait_queue_head_t tx_empty_waitq;
	struct dp_rxdma_ring rx_refill_buf_ring;
	struct dp_srng rx_mac_buf_ring[MAX_RXDMA_PER_PDEV];
	struct dp_srng rxdma_err_dst_ring[MAX_RXDMA_PER_PDEV];
	struct dp_srng rxdma_mon_dst_ring;
	struct dp_srng rxdma_mon_desc_ring;
	struct dp_rxdma_ring rxdma_mon_buf_ring;
	struct dp_rxdma_ring rx_mon_status_refill_ring[MAX_RXDMA_PER_PDEV];
	struct ath11k_mon_data mon_data;
};
struct ath11k { struct ath11k_base *ab; struct ath11k_pdev_dp dp; u8 pdev_idx; };
struct ath11k_pdev { struct ath11k *ar; };
struct ath11k_base {
	struct ath11k_hal hal;
	struct {
		const struct ath11k_hw_regs *regs; bool supports_shadow_regs; u32 hw_rev;
		const struct ath11k_hw_ring_mask *ring_mask; const struct ath11k_hw_hal_params *hal_params;
		u32 tx_ring_size; bool alloc_cacheable_memory; const struct ath11k_hw_ops_stub *hw_ops;
		bool rxdma1_enable; u32 num_rxdma_per_pdev; bool rx_mac_buf_ring;
	} hw_params;
	char *mem, *mem_ce;
	struct device *dev;
	struct ath11k_dp dp;
	struct ath11k_pdev pdevs[MAX_RADIOS];
	int num_radios;
	struct timer_list mon_reap_timer;
	int htc;
	u32 msi_count, msi_start;
	u64 msi_addr;
};
static int ath11k_get_user_msi_vector(struct ath11k_base *ab, char *name, int *count, u32 *start, u32 *irq)
{
	if (!ab->msi_count)
		return -22;
	*count = ab->msi_count; *start = ab->msi_start; *irq = 0;
	return 0;
}
static void ath11k_get_msi_address(struct ath11k_base *ab, u32 *lo, u32 *hi)
{
	*lo = (u32)ab->msi_addr; *hi = (u32)(ab->msi_addr >> 32);
}
static int ath11k_htc_send(int *htc, int eid, struct sk_buff *skb)
{
	u32 i;
	TRACE("h%d:", eid);
	for (i = 0; i < skb->len; i++)
		TRACE("%02x", skb->data[i]);
	TRACE(" ");
	free(skb->head); free(skb);
	return 0;
}
static void ath11k_dp_stop_shadow_timers(struct ath11k_base *ab) { }
static void ath11k_dp_shadow_init_timer(struct ath11k_base *ab, int *t, u32 interval, u32 ring_id) { }
static void ath11k_dp_pdev_free(struct ath11k_base *ab) { }
static int ath11k_dp_rx_pdev_mon_status_attach(struct ath11k *ar) { return 0; }
static u32 hash(const void *p, u32 n)
{
	const u8 *b = p; u32 h = 2166136261u, i;
	for (i = 0; i < n; i++) { h ^= b[i]; h *= 16777619u; }
	return h;
}
static void ring(const char *name, struct dp_srng *r)
{
	if (!r->vaddr_unaligned) { TRACE("k%s- ", name); return; }
	TRACE("k%s,%x,%d,%llx,%x ", name, r->size, r->ring_id, (unsigned long long)r->paddr,
	      hash(r->vaddr, r->size - (HAL_RING_BASE_ALIGN - 1)));
}
"""

DP_C = ['ath11k_dp_srng_cleanup', 'ath11k_dp_srng_find_ring_in_mask', 'ath11k_dp_srng_calculate_msi_group',
        'ath11k_dp_srng_msi_setup', 'ath11k_dp_srng_setup', 'ath11k_dp_srng_common_cleanup',
        'ath11k_dp_srng_common_setup', 'ath11k_dp_scatter_idle_link_desc_cleanup',
        'ath11k_dp_scatter_idle_link_desc_setup', 'ath11k_dp_link_desc_bank_free', 'ath11k_dp_link_desc_bank_alloc',
        'ath11k_dp_link_desc_cleanup', 'ath11k_wbm_idle_ring_setup', 'ath11k_dp_link_desc_setup',
        'ath11k_dp_pdev_pre_alloc', 'ath11k_dp_pdev_alloc', 'ath11k_dp_alloc']
DP_RX_C = ['ath11k_dp_rxbufs_replenish', 'ath11k_dp_rxdma_ring_buf_setup', 'ath11k_dp_rxdma_pdev_buf_setup',
           'ath11k_dp_pdev_reo_cleanup', 'ath11k_dp_pdev_reo_setup', 'ath11k_dp_rx_pdev_srng_alloc',
           'ath11k_dp_rx_pdev_alloc', 'ath11k_dp_rx_pdev_mon_attach']
DP_TX_C = ['ath11k_dp_tx_get_ring_id_type', 'ath11k_dp_tx_htt_srng_setup', 'ath11k_dp_tx_htt_rx_filter_setup',
           'ath11k_dp_tx_status_parse', 'ath11k_dp_tx_htt_h2t_ppdu_stats_req']
HAL_RX_C = ['ath11k_hal_reo_init_cmd_ring', 'ath11k_hal_rx_buf_addr_info_set', 'ath11k_hal_reo_set_desc_hdr',
            'ath11k_hal_reo_qdesc_size', 'ath11k_hal_reo_qdesc_setup']
HAL_TX_C = ['ath11k_hal_tx_set_dscp_tid_map', 'ath11k_hal_tx_init_data_ring', 'ath11k_hal_tx_cmd_desc_setup']
HW_C = ['ath11k_hw_ipq8074_reo_setup', 'ath11k_hw_wcn6855_reo_setup', 'ath11k_hw_ipq5018_reo_setup']

# name, register table, shadow registers, ring mask, hal params, reo_setup, rxdma1_enable,
# num_rxdma_per_pdev, rx_mac_buf_ring, alloc_cacheable_memory, MSI vectors (0: none), radios, parameter name.
SCENARIOS = [
    ('wcn6855', 'wcn6855_regs', 1, 'ath11k_hw_ring_mask_qca6390', 'ath11k_hw_hal_params_qca6390',
     'ath11k_hw_wcn6855_reo_setup', 0, 2, 1, 0, 1, 1, 'wcn6855 hw2.0', 'Wcn6855'),
    ('qca6390', 'qca6390_regs', 1, 'ath11k_hw_ring_mask_qca6390', 'ath11k_hw_hal_params_qca6390',
     'ath11k_hw_ipq8074_reo_setup', 0, 2, 1, 0, 1, 1, 'qca6390 hw2.0', 'Qca6390'),
    ('qcn9074', 'qcn9074_regs', 0, 'ath11k_hw_ring_mask_qcn9074', 'ath11k_hw_hal_params_ipq8074',
     'ath11k_hw_ipq8074_reo_setup', 1, 1, 0, 1, 0, 1, 'qcn9074 hw1.0', 'Qcn9074'),
]
MSI_ADDRESS = 0xfee01000
MSI_START = 0x21
# The RX filter both sides send after the set-up (mac.c's default monitor
# status filter values do not matter here: any filter's bytes are compared).
FILTER = (0x1f01, 0x9049249, 0x249, 0x1249249, 0x3f)

STATE = r"""
static void state(struct ath11k_base *ab)
{
	struct ath11k_dp *dp = &ab->dp;
	char name[32];
	int i, j;
	ring("idle", &dp->wbm_idle_ring); ring("rel", &dp->wbm_desc_rel_ring); ring("tclc", &dp->tcl_cmd_ring);
	ring("tcls", &dp->tcl_status_ring);
	for (i = 0; i < ab->hw_params.hal_params->num_tx_rings; i++) {
		sprintf(name, "tx%d", i); ring(name, &dp->tx_ring[i].tcl_data_ring);
		sprintf(name, "comp%d", i); ring(name, &dp->tx_ring[i].tcl_comp_ring);
	}
	ring("reinj", &dp->reo_reinject_ring); ring("rxrel", &dp->rx_rel_ring); ring("exc", &dp->reo_except_ring);
	ring("reoc", &dp->reo_cmd_ring); ring("reos", &dp->reo_status_ring);
	for (i = 0; i < DP_REO_DST_RING_MAX; i++) { sprintf(name, "dst%d", i); ring(name, &dp->reo_dst_ring[i]); }
	for (i = 0; i < ab->num_radios; i++) {
		struct ath11k_pdev_dp *p = &ab->pdevs[i].ar->dp;
		ring("refill", &p->rx_refill_buf_ring.refill_buf_ring);
		for (j = 0; j < ab->hw_params.num_rxdma_per_pdev; j++) {
			sprintf(name, "mac%d", j); ring(name, &p->rx_mac_buf_ring[j]);
			sprintf(name, "err%d", j); ring(name, &p->rxdma_err_dst_ring[j]);
			sprintf(name, "stat%d", j); ring(name, &p->rx_mon_status_refill_ring[j].refill_buf_ring);
		}
		ring("monb", &p->rxdma_mon_buf_ring.refill_buf_ring); ring("mond", &p->rxdma_mon_dst_ring);
		ring("mondesc", &p->rxdma_mon_desc_ring);
		TRACE("cookie%x ", p->mon_data.mon_last_buf_cookie);
	}
	TRACE("wrp%x rdp%x ", hash(ab->hal.wrp.vaddr, HAL_SRNG_NUM_LMAC_RINGS * 4),
	      hash(ab->hal.rdp.vaddr, HAL_SRNG_RING_ID_MAX * 4));
}
"""


# hal_tx_info's fields as the host test sets them: meta_data_flags, ring_id, desc_id, type, encap_type,
# paddr, data_len, pkt_offset, encrypt_type, flags0, flags1, addr_search_flags, bss_ast_hash, bss_ast_idx,
# tid, search_type, lmac_id, dscp_tid_tbl_idx, rbm_id.
TX_INFOS = [
    (0x0a05, 0, 0x8, 0, 1, 0x40001000, 1514, 0, 7, 0, 0x200000, 2, 0x12, 0x345, 0x10, 0, 0, 0, 4),
    (0xffff, 0, 0x1fffff, 0, 1, 0x1ffff0800, 60, 0, 7, 0x1f0000, 0x200000, 1, 0xffff, 0xffff, 7, 1, 3, 0x3f, 3),
    (0x0001, 2, 0x180007, 0, 2, 0xfedcba98, 0xffff, 3, 6, 0x200000, 0, 3, 0, 0, 0, 3, 1, 1, 5),
]
# hal_wbm_release_ring's words: buf_addr_info.info0, info1, info0, info1, info2, rate_stats.info0,
# rate_stats.info1, info3.
TX_STATUSES = [
    (0x40001000, 0x00004c00, 0x00000000, 0x05000123, 0x000002b0, 0x00000001, 0x0, 0x00030005),
    (0x40001000, 0x00004c00, 0x00002000, 0x7fffffff, 0x000003ff, 0x00000000, 0x0, 0xfff7ffff),
    (0x0, 0x00000800, 0x00000003, 0x0, 0x0, 0x0, 0x0, 0x0),
    (0x0, 0x00000800, 0x00000002, 0x0, 0x0, 0x0, 0x0, 0x0),
]
PEER_MAPS = [(0x01020304, 0x0506), (0xaabbccdd, 0xeeff)]
PPDU_REQUESTS = [(0, 1, 0xe67), (1, 2, 0xffff)]
# tid, ba_window_size, start_seq, pn type (ath11k_hal_reo_qdesc_setup), the size from qdesc_size.
QUEUES = [(0, 1, 0, 0), (16, 1, 0, 0), (5, 256, 0x123, 1), (7, 64, 0x1000, 0), (16, 0, 0xfff, 1), (3, 210, 5, 1)]

RUNTIME_HELPERS = r"""
static void runtime_dump(const char *name, const void *p, int n)
{
	const u8 *b = p; int i;
	printf("RUNTIME %s ", name);
	for (i = 0; i < n; i++) printf("%02x", b[i]);
	printf("\n");
}
static void runtime_hex(const void *p, int n)
{
	const u8 *b = p; int i;
	for (i = 0; i < n; i++) printf("%02x", b[i]);
	printf("\n");
}
"""


def runtime_main():
    lines = ['{ static struct ath11k_base abv; struct ath11k_base *ab = &abv; static struct ath11k arv; '
             'u8 desc[sizeof(struct hal_tcl_data_cmd)]; struct hal_tx_info ti; struct hal_tx_status ts; '
             'struct hal_wbm_release_ring rel; u8 addr[6];']
    lines.append('memset(&abv, 0, sizeof(abv)); arv.ab = ab; ab->dp.eid = 2;')
    for index, info in enumerate(TX_INFOS):
        lines.append('memset(&ti, 0, sizeof(ti)); memset(desc, 0xcc, sizeof(desc)); '
                     'ti.meta_data_flags = 0x%x; ti.ring_id = %d; ti.desc_id = 0x%x; ti.type = %d; '
                     'ti.encap_type = %d; ti.paddr = 0x%xULL; ti.data_len = %d; ti.pkt_offset = %d; '
                     'ti.encrypt_type = %d; ti.flags0 = 0x%x; ti.flags1 = 0x%x; ti.addr_search_flags = %d; '
                     'ti.bss_ast_hash = 0x%x; ti.bss_ast_idx = 0x%x; ti.tid = %d; ti.search_type = %d; '
                     'ti.lmac_id = %d; ti.dscp_tid_tbl_idx = %d; ti.rbm_id = %d; '
                     'ath11k_hal_tx_cmd_desc_setup(ab, desc, &ti); runtime_dump("tcl%d", desc, sizeof(desc));'
                     % (info + (index,)))
    for index, words in enumerate(TX_STATUSES):
        lines.append('{ u32 w[] = { %s }; memcpy(&rel, w, sizeof(rel)); memset(&ts, 0, sizeof(ts)); '
                     'ath11k_dp_tx_status_parse(ab, &rel, &ts); printf("RUNTIME status%d %%d %%d %%d %%u %%u %%d %%d '
                     '%%d %%u %%u\\n", ts.buf_rel_source, ts.status, ts.ack_rssi, ts.flags, ts.ppdu_id, ts.try_cnt, '
                     'ts.tid, ts.peer_id, ts.rate_stats, FIELD_GET(BUFFER_ADDR_INFO1_SW_COOKIE, rel.buf_addr_info.info1)); }'
                     % (', '.join('0x%x' % w for w in words), index))
    for index, (low, high) in enumerate(PEER_MAPS):
        lines.append('ath11k_dp_get_mac_addr(0x%x, 0x%x, addr); runtime_dump("mac%d", addr, 6);' % (low, high, index))
    for index, (pdev, per_pdev, mask) in enumerate(PPDU_REQUESTS):
        lines.append('trace_at = 0; trace[0] = 0; arv.pdev_idx = %d; ab->hw_params.num_rxdma_per_pdev = %d; '
                     'printf("RUNTIME ppdu%d %%d ", ath11k_dp_tx_htt_h2t_ppdu_stats_req(&arv, 0x%x)); '
                     'printf("%%s\\n", trace);' % (pdev, per_pdev, index, mask))
    for index, (tid, ba, ssn, pn) in enumerate(QUEUES):
        size = 'ath11k_hal_reo_qdesc_size(%s, %d)' % ('DP_BA_WIN_SZ_MAX' if tid != 16 else str(ba), tid)
        lines.append('{ u8 q[1024]; u32 n = %s; memset(q, 0xcc, sizeof(q)); '
                     'ath11k_hal_reo_qdesc_setup(q, %d, %d, %d, %d); printf("RUNTIME queue%d %%u ", n); '
                     'runtime_hex(q, n); }' % (size, tid, ba, ssn, pn, index))
    lines.append('}')
    return '\n'.join(lines)




def write_runtime(generator, runtime):
    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py: Linux 7.3.7\'s ath11k run-time data path',
           '  functions compiled on the host: hal_tx.c\'s ath11k_hal_tx_cmd_desc_setup for each hal_tx_info',
           '  (the 28 bytes of struct hal_tcl_data_cmd), dp_tx.c\'s ath11k_dp_tx_status_parse for each',
           '  hal_wbm_release_ring (its fields and the SW cookie), dp.h\'s ath11k_dp_get_mac_addr and',
           '  ath11k_dp_tx_htt_h2t_ppdu_stats_req (its result and HTC messages). Do not edit. }', '', 'const']
    out.append('  Ath11kRuntimeTransmitInfos: array[0..%d, 0..18] of QWord = (' % (len(TX_INFOS) - 1))
    out.append(',\n'.join('    (%s)' % ', '.join('$%X' % v for v in info) for info in TX_INFOS) + ');')
    out.append('  Ath11kRuntimeTransmitStatuses: array[0..%d, 0..7] of LongWord = (' % (len(TX_STATUSES) - 1))
    out.append(',\n'.join('    (%s)' % ', '.join('$%X' % v for v in words) for words in TX_STATUSES) + ');')
    out.append('  Ath11kRuntimePeerMaps: array[0..%d, 0..1] of LongWord = (' % (len(PEER_MAPS) - 1))
    out.append(',\n'.join('    ($%X, $%X)' % pair for pair in PEER_MAPS) + ');')
    out.append('  Ath11kRuntimePpduRequests: array[0..%d, 0..2] of LongWord = (' % (len(PPDU_REQUESTS) - 1))
    out.append(',\n'.join('    (%d, %d, $%X)' % row for row in PPDU_REQUESTS) + ');')
    out.append('  Ath11kRuntimeQueues: array[0..%d, 0..3] of LongWord = (' % (len(QUEUES) - 1))
    out.append(',\n'.join('    (%d, %d, $%X, %d)' % row for row in QUEUES) + ');')
    out.append('  Ath11kRuntimeResults: array[0..%d] of string = (' % (len(runtime) - 1))
    rows = []
    for line in runtime:
        line = line.rstrip()
        rows.append("    '" + "' +\n      '".join(line[i:i + 100] for i in range(0, len(line), 100)) + "'")
    out.append(',\n'.join(rows) + ');')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommDpRuntimeTrace.inc'), out)


def dp_trace(generator, linux):
    base = os.path.join(linux, generator.BASE)
    program = generator.Program()
    program.add(None, generator.PRELUDE + qualcomm_hal_trace.HAL_STUBS.replace(
        'static void *dma_alloc_coherent(struct device *d, size_t size, dma_addr_t *bus, int flags)\n{\n'
        '\tvoid *p = calloc(1, size);',
        'static void *dma_alloc_coherent(struct device *d, size_t size, dma_addr_t *bus, int flags)\n{\n'
        '\tvoid *p = aligned_alloc(4096, (size + 4095) & ~4095UL); memset(p, 0, size);') + DP_STUBS)
    for name in ['hal_desc.h', 'rx_desc.h', 'hal.h', 'hal_tx.h', 'hal_rx.h']:
        for item in generator.parse_file(os.path.join(base, name), name):
            if item.kind != 'forward':
                program.add(item, item.text)
    hw_h = generator.strip_comments(open(os.path.join(base, 'hw.h')).read())
    for define in re.findall(r'^#define (?:ATH11K_CE_OFFSET|ATH11K_EXT_IRQ_GRP_NUM_MAX)\b.*$', hw_h, re.M):
        program.add(None, define)
    for struct in ['ath11k_hw_regs', 'ath11k_hw_ring_mask', 'ath11k_hw_tcl2wbm_rbm_map', 'ath11k_hw_hal_params']:
        program.add(None, re.search(r'^struct %s \{.*?^\};' % struct, hw_h, re.M | re.S).group(0))
    core_h = generator.strip_comments(open(os.path.join(base, 'core.h')).read())
    for define in re.findall(r'^#define (?:MAX_RADIOS)\b.*$', core_h, re.M):
        program.add(None, define)
    program.add(None, 'enum wme_ac { WME_AC_BE, WME_AC_BK, WME_AC_VI, WME_AC_VO, WME_NUM_AC };')
    program.add(None, qualcomm_wmi_trace.function_text(core_h, 'ath11k_tid_to_ac'))
    dp_h = generator.strip_comments(open(os.path.join(base, 'dp.h')).read())
    for item in generator.parse_file(os.path.join(base, 'dp.h'), 'dp.h'):
        if item.kind in ('define', 'enum'):
            program.add(item, item.text)
    for struct in ['dp_srng', 'dp_rxdma_ring', 'dp_tx_ring', 'dp_link_desc_bank', 'htt_srng_setup_cmd',
                   'htt_rx_ring_selection_cfg_cmd', 'htt_rx_ring_tlv_filter', 'htt_ppdu_stats_cfg_cmd']:
        program.add(None, re.search(r'^struct %s \{.*?^\};' % struct, dp_h, re.M | re.S).group(0))
    hw_c = generator.strip_comments(open(os.path.join(base, 'hw.c')).read())
    for define in re.findall(r'^#define ATH11K_\w+\s.*$', hw_c, re.M):
        program.add(None, define)
    regs = sorted(set(s[1] for s in SCENARIOS))
    for name in regs:
        program.add(None, generator.block_after(hw_c, hw_c.index('const struct ath11k_hw_regs %s = ' % name)))
    for name in ['ath11k_hw_tcl2wbm_rbm_map_ipq8074', 'ath11k_hw_tcl2wbm_rbm_map_ipq5018']:
        program.add(None, generator.block_after(hw_c, hw_c.index(
            'const struct ath11k_hw_tcl2wbm_rbm_map %s[] = ' % name)).replace('const ', 'static const ', 1))
    for name in sorted(set(s[3] for s in SCENARIOS)) + sorted(set(s[4] for s in SCENARIOS)):
        kind = 'ath11k_hw_ring_mask' if 'ring_mask' in name else 'ath11k_hw_hal_params'
        program.add(None, generator.block_after(hw_c, hw_c.index('const struct %s %s = ' % (kind, name))))
    program.add(None, '#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))')
    program.add(None, DP_BASE)
    program.add(None, qualcomm_hal_trace.HAL_BASE[qualcomm_hal_trace.HAL_BASE.index('static u32 ath11k_hif_read32'):])
    hal_c = generator.strip_comments(open(os.path.join(base, 'hal.c')).read())
    hal_c = '\n'.join(line for line in hal_c.split('\n') if not line.startswith('#include'))
    program.add(None, hal_c[:hal_c.index('void ath11k_hal_dump_srng_stats')])
    for name in HW_C:
        program.add(None, qualcomm_wmi_trace.function_text(hw_c, name))
    hal_tx_c = generator.strip_comments(open(os.path.join(base, 'hal_tx.c')).read())
    program.add(None, '#define DSCP_TID_MAP_TBL_ENTRY_SIZE 64')
    program.add(None, generator.block_after(hal_tx_c, hal_tx_c.index('static const u8 dscp_tid_map')))
    program.add(None, 'int ath11k_dp_rx_pdev_alloc(struct ath11k_base *ab, int mac_id);\n'
                      'int ath11k_dp_rx_pdev_mon_attach(struct ath11k *ar);')
    for path, names in [('hal_tx.c', HAL_TX_C), ('hal_rx.c', HAL_RX_C), ('dp.c', DP_C), ('dp_tx.c', DP_TX_C),
                        ('dp_rx.c', DP_RX_C)]:
        text = generator.strip_comments(open(os.path.join(base, path)).read())
        for name in names:
            program.add(None, qualcomm_wmi_trace.function_text(text, name))
    program.add(None, '#define swab32(x) (x)\n#define swab16(x) (x)')
    program.add(None, qualcomm_wmi_trace.function_text(dp_h, 'ath11k_dp_get_mac_addr'))
    program.add(None, STATE)
    main = ['int main(void) {']
    for index, scenario in enumerate(SCENARIOS):
        (name, regs, shadow, mask, halp, reo, rxdma1, per_pdev, mac_buf, cacheable, msi, radios, _, _) = scenario
        main.append('{ static struct ath11k_base abv; struct ath11k_base *ab = &abv; '
                    'static struct ath11k arv[MAX_RADIOS]; char memory[4]; int i; '
                    'static const struct ath11k_hw_ops_stub ops = { %s }; '
                    'struct htt_rx_ring_tlv_filter f = { %s };' % (reo, ', '.join('0x%x' % v for v in FILTER)))
        main.append('memset(&abv, 0, sizeof(abv)); memset(arv, 0, sizeof(arv)); next_bus = 0x40000000; '
                    'next_rx_bus = 0x100000000ULL; trace_at = 0; trace[0] = 0;')
        main.append('ab->mem = ab->mem_ce = memory; ab->hw_params.regs = &%s; ab->hw_params.supports_shadow_regs = %d; '
                    'ab->hw_params.ring_mask = &%s; ab->hw_params.hal_params = &%s; '
                    'ab->hw_params.tx_ring_size = DP_TCL_DATA_RING_SIZE; ab->hw_params.alloc_cacheable_memory = %d; '
                    'ab->hw_params.hw_ops = &ops; ab->hw_params.rxdma1_enable = %d; '
                    'ab->hw_params.num_rxdma_per_pdev = %d; ab->hw_params.rx_mac_buf_ring = %d; ab->num_radios = %d; '
                    'ab->msi_count = %d; ab->msi_start = 0x%x; ab->msi_addr = 0x%xULL; ab->dp.eid = 2;' % (
                        regs, shadow, mask, halp, cacheable, rxdma1, per_pdev, mac_buf, radios, msi, MSI_START,
                        MSI_ADDRESS))
        main.append('for (i = 0; i < MAX_RADIOS; i++) { arv[i].ab = ab; ab->pdevs[i].ar = &arv[i]; }')
        main.append('ath11k_hal_srng_init(ab); if (ab->hw_params.supports_shadow_regs) '
                    'ath11k_hal_srng_shadow_config(ab);')
        main.append('TRACE("alloc%d ", ath11k_dp_alloc(ab)); ath11k_dp_pdev_pre_alloc(ab); '
                    'TRACE("reo%d ", ath11k_dp_pdev_reo_setup(ab)); TRACE("pdev%d ", ath11k_dp_pdev_alloc(ab));')
        main.append('TRACE("filter%d ", ath11k_dp_tx_htt_rx_filter_setup(ab, '
                    'arv[0].dp.rx_mon_status_refill_ring[0].refill_buf_ring.ring_id, 0, HAL_RXDMA_MONITOR_STATUS, '
                    'DP_RXDMA_REFILL_RING_SIZE, &f));')
        main.append('state(ab); printf("TRACE %d %%s\\n", trace); }' % index)
    main.append(runtime_main())
    main.append('return 0; }')
    program.add(None, RUNTIME_HELPERS)
    program.add(None, '\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        binary = generator.compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    traces = {}
    runtime = [line[8:] for line in output if line.startswith('RUNTIME ')]
    write_runtime(generator, runtime)
    for line in output:
        if line.startswith('TRACE '):
            _, index, trace = line.split(' ', 2)
            traces[int(index)] = trace
    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py: Linux 7.3.7\'s ath11k dp.c, dp_rx.c,',
           '  dp_tx.c, hal_tx.c, hal_rx.c and hw.c set-up functions over hal.c, compiled on the host:',
           '  ath11k_dp_alloc, ath11k_dp_pdev_reo_setup, ath11k_dp_pdev_alloc and one RX ring selection',
           '  message per chip; every register read (answered $A5A50000 or the offset\'s low 16 bits) and',
           '  write, every HTT message (h<endpoint>:<bytes>) and each ring\'s size, id, bus address and an',
           '  FNV-1a hash of its entries. DMA from $40000000 in whole pages, RX buffers mapped from',
           '  $100000000 every $800. Do not edit. }', '', 'type',
           '  TAth11kDpTraceScenario = record', '    Name: string;', '    ParameterName: string;',
           '    Operations: LongInt;', '    MsiVectors: LongWord;', '    Trace: string;', '  end;', '', 'const',
           '  Ath11kDpTraceMsiAddress = $%X;' % MSI_ADDRESS, '  Ath11kDpTraceMsiStart = $%X;' % MSI_START,
           '  Ath11kDpTraceFilter: array[0..4] of LongWord = (%s);' % ', '.join('$%X' % v for v in FILTER),
           '  Ath11kDpTraceScenarios: array[0..%d] of TAth11kDpTraceScenario = (' % (len(SCENARIOS) - 1)]
    rows = []
    for index, scenario in enumerate(SCENARIOS):
        trace = traces[index]
        parts = [trace[i:i + 100] for i in range(0, len(trace), 100)]
        rows.append("    (Name: '%s'; ParameterName: '%s'; Operations: Ath11kOperations%s; MsiVectors: %d; Trace:\n"
                    "      '%s')" % (scenario[0], scenario[12], scenario[13], scenario[10],
                                     "' +\n      '".join(parts)))
    out.append(',\n'.join(rows) + ');')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommDpTrace.inc'), out)
