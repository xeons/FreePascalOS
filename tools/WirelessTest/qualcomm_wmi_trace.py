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
Part of make-qualcomm-wlan.py: Linux's ath11k wmi.c functions themselves
(the TLV walk with its policy, the command send, the service ready, service
ready ext and ext2, service available and ready events, the init command and
set hardware mode) and hw.c's wmi_init_config, compiled on the host with
stubs for the kernel. Events are built with wmi.h's own structures, Linux
parses them and sends the init command; the events' bytes, the state Linux
keeps of them and every command's bytes go into
tools/WirelessTest/WirelessTest.QualcommWmiTrace.inc. The host test feeds
QualcommWireless.Wmi the same bytes and compares.
"""

import os
import re
import subprocess
import sys
import tempfile

STUBS = r"""
struct completion { int done; };
typedef int wait_queue_head_t;
typedef int spinlock_t;
struct list_head { void *n, *p; };
struct device { int unused; };
struct ieee80211_hw; struct ieee80211_vif; struct ath11k_vif;
#define init_completion(c) ((c)->done = 0)
#define complete(c) ((c)->done = 1)
#define init_waitqueue_head(w) (*(w) = 0)
#define might_sleep() do { } while (0)
#define wait_event_timeout(wq, cond, t) ((void)(cond))
#define test_bit(n, map) ((((const unsigned long *)(map))[(n) / 64] >> ((n) % 64)) & 1)
#define set_bit(n, map) (((unsigned long *)(map))[(n) / 64] |= 1UL << ((n) % 64))
static unsigned long find_first_bit(const unsigned long *map, unsigned long size)
{
	unsigned long i;
	for (i = 0; i < size; i++)
		if ((map[i / 64] >> (i % 64)) & 1)
			return i;
	return size;
}
#define ether_addr_copy(d, s) memcpy(d, s, 6)
#define kzalloc_objs(o, n, f) calloc(n, sizeof(o))
#define kfree free
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define roundup(x, y) ((((x) + (y) - 1) / (y)) * (y))
#define IS_ALIGNED(x, a) (((x) & ((a) - 1)) == 0)
#define trace_ath11k_wmi_cmd(...) do { } while (0)
#define trace_ath11k_wmi_event(...) do { } while (0)
#define ath11k_warn(ab, ...) do { } while (0)
#define ath11k_err(ab, ...) do { } while (0)
#define ath11k_dbg(ab, ...) do { } while (0)
#define WARN_ON(x) (x)
#define EINVAL 22
#define EPROTO 71
#define ENOBUFS 105
#define EAGAIN 11
#define ESHUTDOWN 108
#define EOPNOTSUPP 95
#define ETIMEDOUT 110
#define ATH11K_FLAG_CRASH_FLUSH 1
#define ATH11K_FLAG_RAW_MODE 2
#define DP_HW2SW_MACID(x) ((x) ? ((x) - 1) : 0)
struct sk_buff { u8 *data; u32 len; u8 cb[48]; u8 buf[8192]; };
static struct sk_buff *ath11k_htc_alloc_skb(struct ath11k_base *ab, int size)
{
	struct sk_buff *skb = calloc(1, sizeof(*skb));
	skb->data = skb->buf + 64;
	return skb;
}
#define skb_reserve(s, n) ((s)->data += (n))
#define skb_put(s, n) ((s)->len += (n))
static void *skb_push(struct sk_buff *s, u32 n) { s->data -= n; s->len += n; return s->data; }
#define skb_pull(s, n) ((s)->data += (n), (s)->len -= (n))
#define dev_kfree_skb(s) free(s)
struct ath11k_skb_cb { dma_addr_t paddr; u8 x[40]; };
#define ATH11K_SKB_CB(s) ((struct ath11k_skb_cb *)(s)->cb)
#define kzalloc(n, f) calloc(1, n)
struct ath11k_dbring_cap { u32 pdev_id; u32 id; u32 min_elem; u32 min_buf_sz; u32 min_buf_align; };
"""

BASE_STRUCT = r"""
struct ath11k_htc_stub { int wmi_ep_count; };
struct ath11k_hw_ops_stub { void (*wmi_init_config)(struct ath11k_base *, struct target_resource_config *); };
struct ath11k_base {
	struct ath11k_wmi_base wmi_ab;
	struct ath11k_targ_cap target_caps;
	struct { u32 num_vdevs, num_peers; bool single_pdev_only, credit_flow; u32 num_rxdma_per_pdev, max_radios;
		 const struct ath11k_hw_ops_stub *hw_ops; bool support_off_channel_tx; } hw_params;
	int num_radios;
	struct ath11k_pdev pdevs[MAX_RADIOS];
	struct { u8 supported_bands; u8 pdev_id; } target_pdev_ids[MAX_RADIOS];
	u8 target_pdev_count;
	struct ath11k_hal_reg_capabilities_ext hal_reg_cap[MAX_RADIOS];
	struct cur_regulatory_info *reg_info_store;
	u8 mac_addr[ETH_ALEN];
	bool pdevs_macaddr_valid;
	u32 pktlog_defs_checksum;
	struct ath11k_dbring_cap *db_caps;
	u32 num_db_cap;
	unsigned long dev_flags;
	struct ath11k_htc_stub htc;
};
static char trace[1 << 16];
static size_t trace_at;
#define TRACE(...) (trace_at += snprintf(trace + trace_at, sizeof(trace) - trace_at, __VA_ARGS__))
static int ath11k_htc_send(struct ath11k_htc_stub *htc, int eid, struct sk_buff *skb)
{
	u32 i;
	TRACE("e%d:", eid);
	for (i = 0; i < skb->len; i++)
		TRACE("%02x", skb->data[i]);
	TRACE(" ");
	return 0;
}
"""

# wmi.c's functions Linux runs here, in wmi.c's order.
WMI_FUNCTIONS = [
    'ath11k_wmi_tlv_iter', 'ath11k_wmi_cmd_send_nowait', 'ath11k_wmi_cmd_send', 'ath11k_pull_svc_ready_ext',
    'ath11k_pull_mac_phy_cap_svc_ready_ext', 'ath11k_pull_reg_cap_svc_rdy_ext', 'ath11k_pull_service_ready_tlv',
    'ath11k_wmi_service_bitmap_copy', 'ath11k_wmi_tlv_svc_rdy_parse', 'ath11k_service_ready_event',
    'ath11k_wmi_alloc_skb', 'ath11k_fill_band_to_mac_param', 'ath11k_wmi_copy_resource_config',
    'ath11k_init_cmd_send', 'ath11k_wmi_set_hw_mode', 'ath11k_wmi_cmd_init', 'ath11k_wmi_tlv_hw_mode_caps_parse',
    'ath11k_wmi_tlv_hw_mode_caps', 'ath11k_wmi_tlv_mac_phy_caps_parse', 'ath11k_wmi_tlv_ext_hal_reg_caps_parse',
    'ath11k_wmi_tlv_ext_hal_reg_caps', 'ath11k_wmi_tlv_ext_soc_hal_reg_caps_parse',
    'ath11k_wmi_tlv_dma_ring_caps_parse', 'ath11k_wmi_alloc_dbring_caps', 'ath11k_wmi_free_dbring_caps',
    'ath11k_wmi_tlv_dma_ring_caps', 'ath11k_wmi_tlv_svc_rdy_ext_parse', 'ath11k_service_ready_ext_event',
    'ath11k_wmi_tlv_svc_rdy_ext2_parse', 'ath11k_service_ready_ext2_event', 'ath11k_wmi_tlv_rdy_parse',
    'ath11k_ready_event', 'ath11k_wmi_tlv_services_parser', 'ath11k_service_available_event']
WMI_STRUCTS = ['wmi_tlv_policy', 'wmi_tlv_svc_ready_parse', 'wmi_tlv_dma_ring_caps_parse',
               'wmi_tlv_svc_rdy_ext_parse', 'wmi_tlv_svc_rdy_ext2_parse', 'wmi_tlv_rdy_parse']

# The events: each a C block filling buffer b (TLVs after the WMI header,
# length n) with wmi.h's structures. T(tag, length) writes a TLV header.
EVENTS = [
    ('WMI_SERVICE_READY_EVENTID', r"""
	{ struct wmi_service_ready_event *e = (void *)(b + n + 4); u32 *w = (u32 *)e, i;
	  T(WMI_TAG_SERVICE_READY_EVENT, sizeof(*e));
	  for (i = 0; i < sizeof(*e) / 4; i++) w[i] = 0x100 + i * 7;
	  e->num_rf_chains = 2; e->num_mem_reqs = 0; n += sizeof(*e); }
	{ u32 *w = (u32 *)(b + n + 4), i; T(WMI_TAG_ARRAY_UINT32, WMI_SERVICE_BM_SIZE * 4);
	  for (i = 0; i < WMI_SERVICE_BM_SIZE; i++) w[i] = 0x5a3c0000 | (i * 0x111);
	  n += WMI_SERVICE_BM_SIZE * 4; }
	T(WMI_TAG_ARRAY_STRUCT, 0);
"""),
    ('WMI_SERVICE_AVAILABLE_EVENTID', r"""
	{ struct wmi_service_available_event *e = (void *)(b + n + 4); T(WMI_TAG_SERVICE_AVAILABLE_EVENT, sizeof(*e));
	  e->wmi_service_segment_offset = WMI_MAX_SERVICE;
	  e->wmi_service_segment_bitmap[0] = 0x81234567; e->wmi_service_segment_bitmap[1] = 0x0f0f00f0;
	  e->wmi_service_segment_bitmap[2] = 0x10000001; e->wmi_service_segment_bitmap[3] = 0x00800000;
	  /* WMI_TLV_SERVICE_EXT2_MSG and WMI_TLV_SERVICE_REG_CC_EXT_EVENT_SUPPORT are set below. */
	  n += sizeof(*e); }
	{ u32 *w = (u32 *)(b + n + 4); T(WMI_TAG_ARRAY_UINT32, 16);
	  w[0] = 0x00000003 | (1u << ((WMI_TLV_SERVICE_REG_CC_EXT_EVENT_SUPPORT - WMI_MAX_EXT_SERVICE) % 32));
	  w[1] = 0x80000000; w[2] = 0; w[3] = 0x00010000; n += 16; }
	{ /* ext2 messages announced in the first segment. */ }
"""),
    ('WMI_SERVICE_READY_EXT_EVENTID', r"""
	{ struct wmi_service_ready_ext_event *e = (void *)(b + n + 4); u32 *w = (u32 *)e, i;
	  T(WMI_TAG_SERVICE_READY_EXT_EVENT, sizeof(*e));
	  for (i = 0; i < sizeof(*e) / 4; i++) w[i] = 0x2000 + i * 3; n += sizeof(*e); }
	{ struct wmi_soc_mac_phy_hw_mode_caps *e = (void *)(b + n + 4); T(WMI_TAG_SOC_MAC_PHY_HW_MODE_CAPS, sizeof(*e));
	  e->num_hw_modes = HW_MODES; e->num_chainmask_tables = 1; n += sizeof(*e); }
	{ u32 at = n, i; T(WMI_TAG_ARRAY_STRUCT, 0);
	  for (i = 0; i < HW_MODES; i++) {
		struct wmi_hw_mode_capabilities *c = (void *)(b + n);
		c->tlv_header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_HW_MODE_CAPABILITIES) |
				FIELD_PREP(WMI_TLV_LEN, sizeof(*c) - TLV_HDR_SIZE);
		c->hw_mode_id = hw_modes[i][0]; c->phy_id_map = hw_modes[i][1]; c->hw_mode_config_type = hw_modes[i][0];
		n += sizeof(*c);
	  }
	  ((struct wmi_tlv *)(b + at))->header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_ARRAY_STRUCT) |
						FIELD_PREP(WMI_TLV_LEN, n - at - 4); }
	{ u32 at = n, i, j; T(WMI_TAG_ARRAY_STRUCT, 0);
	  for (i = 0; i < MAC_PHYS; i++) {
		struct wmi_mac_phy_capabilities *c = (void *)(b + n + 4); u32 *w = (u32 *)c;
		T(WMI_TAG_MAC_PHY_CAPABILITIES, sizeof(*c));
		for (j = 0; j < sizeof(*c) / 4; j++) w[j] = 0x30000 + i * 0x1000 + j;
		c->hw_mode_id = mac_phys[i][0]; c->pdev_id = mac_phys[i][1]; c->phy_id = mac_phys[i][2];
		c->supported_bands = mac_phys[i][3]; c->tx_chain_mask_2g = 0x3 << (2 * i); c->rx_chain_mask_2g = 0x3;
		c->tx_chain_mask_5g = 0x30 << i; c->rx_chain_mask_5g = 0x6; c->nss_ratio = 0x1b;
		n += sizeof(*c);
	  }
	  ((struct wmi_tlv *)(b + at))->header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_ARRAY_STRUCT) |
						FIELD_PREP(WMI_TLV_LEN, n - at - 4); }
	{ struct wmi_soc_hal_reg_capabilities *e = (void *)(b + n + 4); T(WMI_TAG_SOC_HAL_REG_CAPABILITIES, sizeof(*e));
	  e->num_phy = NUM_PHY; n += sizeof(*e); }
	{ u32 at = n, i, j; T(WMI_TAG_ARRAY_STRUCT, 0);
	  for (i = 0; i < NUM_PHY; i++) {
		struct wmi_hal_reg_capabilities_ext *c = (void *)(b + n); u32 *w = (u32 *)c;
		for (j = 1; j < sizeof(*c) / 4; j++) w[j] = 0x4000 + i * 0x100 + j;
		c->tlv_header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_HAL_REG_CAPABILITIES_EXT) |
				FIELD_PREP(WMI_TLV_LEN, sizeof(*c) - TLV_HDR_SIZE);
		c->phy_id = i; c->low_2ghz_chan = 2412 + i; c->high_2ghz_chan = 2484 - i;
		c->low_5ghz_chan = 5180 + i; c->high_5ghz_chan = 5885 - i;
		n += sizeof(*c);
	  }
	  ((struct wmi_tlv *)(b + at))->header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_ARRAY_STRUCT) |
						FIELD_PREP(WMI_TLV_LEN, n - at - 4); }
	T(WMI_TAG_ARRAY_STRUCT, 0);
	T(WMI_TAG_ARRAY_STRUCT, 0);
	T(WMI_TAG_ARRAY_STRUCT, 0);
	{ u32 at = n, i; T(WMI_TAG_ARRAY_STRUCT, 0);
	  for (i = 0; i < 2; i++) {
		struct wmi_dma_ring_capabilities *c = (void *)(b + n);
		c->tlv_header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_DMA_RING_CAPABILITIES) |
				FIELD_PREP(WMI_TLV_LEN, sizeof(*c) - TLV_HDR_SIZE);
		c->pdev_id = i + 1; c->module_id = i; c->min_elem = 16 << i; c->min_buf_sz = 2048; c->min_buf_align = 8;
		n += sizeof(*c);
	  }
	  ((struct wmi_tlv *)(b + at))->header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_ARRAY_STRUCT) |
						FIELD_PREP(WMI_TLV_LEN, n - at - 4); }
"""),
    ('WMI_SERVICE_READY_EXT2_EVENTID', r"""
	{ u32 *w = (u32 *)(b + n + 4), i; T(WMI_TAG_ARRAY_UINT32, 40);
	  for (i = 0; i < 10; i++) w[i] = 0x7000 + i; n += 40; }
	T(WMI_TAG_ARRAY_STRUCT, 0);
"""),
    ('WMI_READY_EVENTID', r"""
	{ struct wmi_ready_event *e = (void *)(b + n + 4); u32 i;
	  T(WMI_TAG_READY_EVENT, sizeof(*e));
	  e->ready_event_min.status = 0; e->ready_event_min.num_extra_mac_addr = 3;
	  for (i = 0; i < 6; i++) e->ready_event_min.mac_addr.addr[i] = 0x10 + i;
	  e->max_ast_index = 0x800; e->pktlog_defs_checksum = 0xc0ffee; n += sizeof(*e); }
	{ struct wmi_mac_addr *a = (void *)(b + n + 4); u32 i, j;
	  T(WMI_TAG_ARRAY_FIXED_STRUCT, 3 * sizeof(*a));
	  for (i = 0; i < 3; i++) for (j = 0; j < 6; j++) a[i].addr[j] = 0x20 + i * 0x10 + j;
	  n += 3 * sizeof(*a); }
"""),
]

STATE = r"""
static void state(struct ath11k_base *ab)
{
	u32 i, j, k, *w;
	w = (u32 *)&ab->target_caps;
	TRACE("caps");
	for (i = 0; i < sizeof(ab->target_caps) / 4; i++) TRACE(",%x", w[i]);
	TRACE(" svc");
	for (i = 0; i < WMI_MAX_EXT2_SERVICE / 32; i++)
		TRACE(",%x", (u32)(ab->wmi_ab.svc_map[i / 2] >> (32 * (i % 2))));
	TRACE(" mode%d radios%d", ab->wmi_ab.preferred_hw_mode, ab->num_radios);
	for (i = 0; i < MAX_RADIOS; i++) {
		struct ath11k_pdev_cap *c = &ab->pdevs[i].cap;
		TRACE(" pdev%d,%x,%x,%x,%x,%x,%x,%x,%x,%x", ab->pdevs[i].pdev_id, c->supported_bands, c->ampdu_density,
		      c->vht_cap, c->vht_mcs, c->he_mcs, c->tx_chain_mask, c->rx_chain_mask, c->tx_chain_mask_shift,
		      c->rx_chain_mask_shift);
		for (j = 0; j < NUM_NL80211_BANDS; j++) {
			struct ath11k_band_cap *d = &c->band[j];
			TRACE(";%x,%x,%x,%x,%x,%x", d->phy_id, d->max_bw_supported, d->ht_cap_info, d->he_cap_info[0],
			      d->he_cap_info[1], d->he_mcs);
			for (k = 0; k < PSOC_HOST_MAX_PHY_SIZE; k++) TRACE(",%x", d->he_cap_phy_info[k]);
			w = (u32 *)&d->he_ppet;
			for (k = 0; k < sizeof(d->he_ppet) / 4; k++) TRACE(",%x", w[k]);
		}
		TRACE(";%d,%x,%02x%02x%02x%02x%02x%02x", c->nss_ratio_enabled, c->nss_ratio_info, ab->pdevs[i].mac_addr[0],
		      ab->pdevs[i].mac_addr[1], ab->pdevs[i].mac_addr[2], ab->pdevs[i].mac_addr[3],
		      ab->pdevs[i].mac_addr[4], ab->pdevs[i].mac_addr[5]);
	}
	TRACE(" targets%d", ab->target_pdev_count);
	for (i = 0; i < ab->target_pdev_count; i++)
		TRACE(",%x/%x", ab->target_pdev_ids[i].pdev_id, ab->target_pdev_ids[i].supported_bands);
	TRACE(" reg");
	for (i = 0; i < MAX_RADIOS; i++) {
		w = (u32 *)&ab->hal_reg_cap[i];
		for (k = 0; k < sizeof(ab->hal_reg_cap[i]) / 4; k++) TRACE(",%x", w[k]);
	}
	TRACE(" db%d", ab->num_db_cap);
	for (i = 0; i < ab->num_db_cap; i++)
		TRACE(",%x/%x/%x/%x/%x", ab->db_caps[i].id, ab->db_caps[i].pdev_id, ab->db_caps[i].min_elem,
		      ab->db_caps[i].min_buf_sz, ab->db_caps[i].min_buf_align);
	TRACE(" mac%02x%02x%02x%02x%02x%02x,%d,%x ready%d,%d ", ab->mac_addr[0], ab->mac_addr[1], ab->mac_addr[2],
	      ab->mac_addr[3], ab->mac_addr[4], ab->mac_addr[5], ab->pdevs_macaddr_valid, ab->pktlog_defs_checksum,
	      ab->wmi_ab.service_ready.done, ab->wmi_ab.unified_ready.done);
}
"""

# hw.c's ath11k_hw_params values the scenario takes: name, the init config
# (hw.c's), num_vdevs, num_peers, single_pdev_only, num_rxdma_per_pdev,
# max_radios, credit_flow, the hardware modes and mac phys the firmware lists.
SCENARIOS = [
    ('wcn6855', 'ath11k_init_wmi_config_qca6390', 'qca6390', 2 + 1, 512, 1, 2, 3, 1,
     [('WMI_HOST_HW_MODE_SINGLE', 1), ('WMI_HOST_HW_MODE_DBS', 3)],
     [('WMI_HOST_HW_MODE_SINGLE', 1, 0, 'WMI_HOST_WLAN_2G_5G_CAP'),
      ('WMI_HOST_HW_MODE_DBS', 1, 0, 'WMI_HOST_WLAN_2G_CAP'),
      ('WMI_HOST_HW_MODE_DBS', 2, 1, 'WMI_HOST_WLAN_5G_CAP')], 2),
    ('qcn9074', 'ath11k_init_wmi_config_ipq8074', 'ipq8074', 8, 128, 0, 1, 1, 0,
     [('WMI_HOST_HW_MODE_SINGLE', 1)],
     [('WMI_HOST_HW_MODE_SINGLE', 1, 0, 'WMI_HOST_WLAN_5G_CAP')], 1),
    ('dbs', 'ath11k_init_wmi_config_ipq8074', 'ipq8074', 16, 512, 0, 1, 3, 0,
     [('WMI_HOST_HW_MODE_SINGLE', 1), ('WMI_HOST_HW_MODE_DBS', 3)],
     [('WMI_HOST_HW_MODE_SINGLE', 1, 0, 'WMI_HOST_WLAN_2G_5G_CAP'),
      ('WMI_HOST_HW_MODE_DBS', 1, 0, 'WMI_HOST_WLAN_2G_CAP'),
      ('WMI_HOST_HW_MODE_DBS', 2, 1, 'WMI_HOST_WLAN_5G_CAP')], 2),
]


def function_text(source, name):
    match = re.search(r'^(?:static\s+)?(?:const\s+)?[\w \*]*?\n?\b%s\(' % name, source, re.M)
    if not match:
        sys.exit('no %s in wmi.c' % name)
    start = source.rfind('\n\n', 0, match.start()) + 2
    open_at = source.index('{', match.end())
    depth = 0
    for index in range(open_at, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise ValueError(name)


def wmi_trace(generator, linux):
    base = os.path.join(linux, generator.BASE)
    program = generator.Program()
    program.add(None, generator.PRELUDE + STUBS)
    items = []
    for name in ['htc.h', 'wmi.h']:
        items += [item for item in generator.parse_file(os.path.join(base, name), name) if item.kind != 'forward']
    for path, names in [('include/uapi/linux/nl80211.h', ['nl80211_band'])]:
        for item in generator.parse_file(os.path.join(linux, path), path, True):
            if item.kind == 'enum' and item.name in names:
                items.insert(0, item)
    for item in items:
        if item.kind == 'define':
            program.add(item, item.text)
    for item in items:
        if item.kind == 'enum':
            program.add(item, item.text)
    for item in items:
        if item.kind not in ('define', 'enum'):
            program.add(item, item.text)
    core_h = generator.strip_comments(open(os.path.join(base, 'core.h')).read())
    for struct in ['ath11k_band_cap', 'ath11k_pdev_cap', 'ath11k_pdev']:
        text = re.search(r'^struct %s \{.*?^\};' % struct, core_h, re.M | re.S).group(0)
        program.add(generator.Item('stub', struct, text, 'core.h', required=True), text)
    program.add(None, BASE_STRUCT)
    wmi_c = generator.strip_comments(open(os.path.join(base, 'wmi.c')).read())
    for struct in WMI_STRUCTS:
        program.add(None, re.search(r'^struct %s \{.*?^\};' % struct, wmi_c, re.M | re.S).group(0))
    program.add(None, generator.block_after(wmi_c, wmi_c.index('static const struct wmi_tlv_policy wmi_tlv_policies')))
    program.add(None, re.search(r'^#define PRIMAP.*?\n.*?\n', wmi_c, re.M).group(0))
    program.add(None, generator.block_after(wmi_c, wmi_c.index('static const int ath11k_hw_mode_pri_map')))
    hw_c = generator.strip_comments(open(os.path.join(base, 'hw.c')).read())
    hw_h = generator.strip_comments(open(os.path.join(base, 'hw.h')).read())
    for define in re.findall(r'^#define TARGET_\w+(?:\(.*?\))?\s.*$', hw_h, re.M):
        program.add(None, define)
    for config in ['ath11k_init_wmi_config_qca6390', 'ath11k_init_wmi_config_ipq8074']:
        program.add(None, function_text(hw_c, config))
    for name in WMI_FUNCTIONS:
        program.add(None, function_text(wmi_c, name))
    program.add(None, STATE)
    main = ['int main(void) {', 'static u8 b[16384]; u32 n, i;',
            '#define T(tag, len) (*(u32 *)(b + n) = FIELD_PREP(WMI_TLV_TAG, tag) | FIELD_PREP(WMI_TLV_LEN, len), '
            'n += 4)']
    for index, (name, config, ops, vdevs, peers, single, rxdma, radios, credit, modes, phys, num_phy) in \
            enumerate(SCENARIOS):
        main.append('{ static struct ath11k_base abv; struct ath11k_base *ab = &abv; '
                    'static const struct ath11k_hw_ops_stub ops = { %s };' % config)
        main.append('static const u32 hw_modes[][2] = { %s }; static const u32 mac_phys[][4] = { %s };' % (
            ', '.join('{ %s, %d }' % mode for mode in modes),
            ', '.join('{ %s, %d, %d, %s }' % phy for phy in phys)))
        main.append('enum { HW_MODES = %d, MAC_PHYS = %d, NUM_PHY = %d };' % (len(modes), len(phys), num_phy))
        main.append('memset(&abv, 0, sizeof(abv)); trace_at = 0; trace[0] = 0; ab->hw_params.hw_ops = &ops; '
                    'ab->hw_params.num_vdevs = %d; ab->hw_params.num_peers = %d; ab->hw_params.single_pdev_only = %d; '
                    'ab->hw_params.num_rxdma_per_pdev = %d; ab->hw_params.max_radios = %d; '
                    'ab->hw_params.credit_flow = %d; ab->htc.wmi_ep_count = 1;' % (
                        vdevs, peers, single, rxdma, radios, credit))
        main.append('ab->wmi_ab.ab = ab; ab->wmi_ab.wmi[0].wmi_ab = &ab->wmi_ab; '
                    'ab->wmi_ab.wmi[0].eid = 1; ab->wmi_ab.preferred_hw_mode = WMI_HOST_HW_MODE_MAX; '
                    'if (ab->hw_params.single_pdev_only && ab->hw_params.num_rxdma_per_pdev > 1) '
                    'ab->wmi_ab.preferred_hw_mode = WMI_HOST_HW_MODE_SINGLE;')
        for event, (eid, builder) in enumerate(EVENTS):
            main.append('{ struct sk_buff skb; n = 0; memset(b, 0, sizeof(b)); %s' % builder)
            main.append('printf("EVENT %d %d %%s ", "%s"); for (i = 0; i < n; i++) printf("%%02x", b[i]); '
                        'printf("\\n");' % (index, event, eid))
            main.append('skb.data = b; skb.len = n; ')
            handler = {'WMI_SERVICE_READY_EVENTID': 'ath11k_service_ready_event',
                       'WMI_SERVICE_AVAILABLE_EVENTID': 'ath11k_service_available_event',
                       'WMI_SERVICE_READY_EXT_EVENTID': 'ath11k_service_ready_ext_event',
                       'WMI_SERVICE_READY_EXT2_EVENTID': 'ath11k_service_ready_ext2_event',
                       'WMI_READY_EVENTID': 'ath11k_ready_event'}[eid]
            main.append('%s(ab, &skb); }' % handler)
        main.append('state(ab); ath11k_wmi_cmd_init(ab); ath11k_wmi_set_hw_mode(ab, WMI_HOST_HW_MODE_DBS);')
        main.append('printf("TRACE %d %%s\\n", trace); }' % index)
    main.append('return 0; }')
    program.add(None, '\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        binary = generator.compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    events = {}
    traces = {}
    for line in output:
        if line.startswith('EVENT '):
            _, index, event, name, data = line.split(' ', 4)
            events.setdefault(int(index), []).append((name, data))
        elif line.startswith('TRACE '):
            _, index, trace = line.split(' ', 2)
            traces[int(index)] = trace
    camel = generator.camel

    def chunks(text):
        parts = [text[i:i + 100] for i in range(0, len(text), 100)] or ['']
        return "'%s'" % "' +\n      '".join(parts)

    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py: Linux 7.3.7\'s ath11k wmi.c and hw.c',
           '  compiled on the host; each scenario\'s events (built with wmi.h\'s structures) as Linux',
           '  parsed them, the state Linux kept, then the init and set hardware mode commands as',
           '  ath11k_htc_send got them (endpoint, then the bytes with the WMI header). Do not edit. }', '',
           'type',
           '  TAth11kWmiTraceEvent = record', '    Id: LongWord;', '    Data: string;', '  end;',
           '  TAth11kWmiTraceScenario = record', '    Name: string;', '    InitOperation: Byte;',
           '    VdevCount, PeerCount: LongWord;', '    SinglePdevOnly: Boolean;',
           '    RxdmaPerPdev, MaximumRadios: LongWord;', '    CreditFlow: Boolean;',
           '    Events: array[0..%d] of TAth11kWmiTraceEvent;' % (len(EVENTS) - 1), '    Trace: string;',
           '  end;', '', 'const',
           '  Ath11kWmiTraceScenarios: array[0..%d] of TAth11kWmiTraceScenario = (' % (len(SCENARIOS) - 1)]
    rows = []
    for index, (name, config, ops, vdevs, peers, single, rxdma, radios, credit, modes, phys, num_phy) in \
            enumerate(SCENARIOS):
        event_rows = []
        for event_name, data in events[index]:
            event_rows.append('      (Id: %s; Data:\n      %s)' % (camel(event_name), chunks(data)))
        rows.append("    (Name: '%s'; InitOperation: Ath11kHardwareOperation%s; VdevCount: %d; PeerCount: %d;\n"
                    "     SinglePdevOnly: %s; RxdmaPerPdev: %d; MaximumRadios: %d; CreditFlow: %s;\n"
                    "     Events: (\n%s);\n     Trace:\n      %s)" % (
                        name, camel(config.replace('ath11k_', '')), vdevs, peers, 'True' if single else 'False',
                        rxdma, radios, 'True' if credit else 'False', ',\n'.join(event_rows), chunks(traces[index])))
    out.append(',\n'.join(rows) + ');')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommWmiTrace.inc'), out)
