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
Part of make-qualcomm-wlan.py: the WMI events of a station as Linux's
ath11k wmi.c reads them. Each event is built in C with wmi.h's structures,
then handed to Linux's own ath11k_pull_* function (compiled on the host
over ath11k_wmi_tlv_iter and its policy table); the event's bytes and what
Linux made of it go into tools/WirelessTest/WirelessTest.QualcommWmiEvents.inc
for the host test to run QualcommWireless.WmiEvents on.
"""

import os
import re
import subprocess
import tempfile

import qualcomm_wmi_trace

FUNCTIONS = ['ath11k_wmi_tlv_iter', 'ath11k_wmi_tlv_iter_parse', 'ath11k_wmi_tlv_parse',
             'ath11k_wmi_tlv_parse_alloc', 'ath11k_pull_vdev_start_resp_tlv', 'create_reg_rules_from_wmi',
             'ath11k_pull_reg_chan_list_update_ev', 'create_ext_reg_rules_from_wmi',
             'ath11k_invalid_5ghz_reg_ext_rules_from_wmi', 'ath11k_pull_reg_chan_list_ext_update_ev',
             'ath11k_pull_peer_del_resp_ev', 'ath11k_pull_vdev_del_resp_ev', 'ath11k_pull_vdev_stopped_param_tlv',
             'ath11k_wmi_tlv_mgmt_rx_parse', 'ath11k_pull_mgmt_rx_params_tlv', 'ath11k_pull_mgmt_tx_compl_param_tlv',
             'ath11k_pull_scan_ev', 'ath11k_pull_peer_sta_kickout_ev', 'ath11k_pull_roam_ev',
             'ath11k_pull_vdev_install_key_compl_ev', 'ath11k_pull_peer_assoc_conf_ev']

EXTRA = r"""
#define IS_ERR(p) ((unsigned long)(p) > (unsigned long)-4096)
#define PTR_ERR(p) ((long)(p))
#define ERR_PTR(e) ((void *)(long)(e))
#define ENOMEM 12
#define GFP_ATOMIC 0
typedef int gfp_t;
#define ath11k_print_reg_rule(...) do { } while (0)
#define ath11k_6ghz_client_type_to_str(i) ""
#define ath11k_6ghz_ap_type_to_str(i) ""
#define ath11k_sub_reg_6ghz_to_str(i) ""
#define u32_get_bits(v, m) FIELD_GET(m, v)
#define skb_trim(s, n) ((s)->len = (n))
#undef skb_pull
static void *skb_pull(struct sk_buff *s, u32 n) { s->data += n; s->len -= n; return s->data; }
#define ath11k_ce_byte_swap(p, n) do { } while (0)
static void hex(const void *p, size_t n) { size_t i; for (i = 0; i < n; i++) TRACE("%02x", ((const u8 *)p)[i]); }
static void rules(const struct cur_reg_rule *r, u32 n) { u32 i; for (i = 0; i < n; i++) { TRACE("|"); hex(&r[i], sizeof(r[i])); } }
static void reginfo(struct cur_regulatory_info *g)
{
	int i, j;
	TRACE("s%u p%u,%u d%u,%u a", g->status_code, g->num_phy, g->phy_id, g->reg_dmn_pair, g->ctry_code);
	hex(g->alpha2, 2);
	TRACE(" f%u,%u b%u,%u,%u,%u n%u,%u", g->dfs_region, g->phybitmap, g->min_bw_2ghz, g->max_bw_2ghz,
	      g->min_bw_5ghz, g->max_bw_5ghz, g->num_2ghz_reg_rules, g->num_5ghz_reg_rules);
	rules(g->reg_rules_2ghz_ptr, g->num_2ghz_reg_rules); TRACE(" "); rules(g->reg_rules_5ghz_ptr, g->num_5ghz_reg_rules);
	TRACE(" x%u", g->is_ext_reg_event);
	if (!g->is_ext_reg_event) return;
	TRACE(" c%u,%u,%u,%u", g->client_type, g->rnr_tpe_usable, g->unspecified_ap_usable, g->domain_code_6ghz_super_id);
	for (i = 0; i < WMI_REG_CURRENT_MAX_AP_TYPE; i++) {
		TRACE(" ap%u,%u,%u,%u", g->domain_code_6ghz_ap[i], g->min_bw_6ghz_ap[i], g->max_bw_6ghz_ap[i],
		      g->num_6ghz_rules_ap[i]);
		rules(g->reg_rules_6ghz_ap_ptr[i], g->num_6ghz_rules_ap[i]);
		for (j = 0; j < WMI_REG_MAX_CLIENT_TYPE; j++) {
			TRACE(" cl%u,%u,%u,%u", g->domain_code_6ghz_client[i][j], g->min_bw_6ghz_client[i][j],
			      g->max_bw_6ghz_client[i][j], g->num_6ghz_rules_client[i][j]);
			rules(g->reg_rules_6ghz_client_ptr[i][j], g->num_6ghz_rules_client[i][j]);
		}
	}
}
"""

# name, Pascal kind, the C that builds the event into b (n bytes; T(tag, len) writes a TLV header), the call.
RULE = 'R(%d, %d, %d, %d, %d, %d)'
EXT_RULE = 'E(%d, %d, %d, %d, %d, %d, %d, %d)'


def rule(start, end, bw, power, gain, flags):
    return RULE % (start, end, bw, power, gain, flags)


def ext_rule(start, end, bw, power, gain, flags, psd, eirp):
    return EXT_RULE % (start, end, bw, power, gain, flags, psd, eirp)


EVENTS = [
    ('scan started', 'Scan', 'F(WMI_TAG_SCAN_EVENT, struct wmi_scan_event, e->event_type = WMI_SCAN_EVENT_STARTED; '
     'e->reason = 0; e->channel_freq = 2412; e->scan_req_id = 0xa001; e->scan_id = 0xa000; e->vdev_id = 0; '
     'e->tsf_timestamp = 0x12345)', 'struct wmi_scan_event o = {0}; r = ath11k_pull_scan_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('scan two events', 'Scan', 'F(WMI_TAG_SCAN_EVENT, struct wmi_scan_event, e->event_type = WMI_SCAN_EVENT_FOREIGN_CHAN; '
     'e->channel_freq = 5180) F(WMI_TAG_SCAN_EVENT, struct wmi_scan_event, e->event_type = WMI_SCAN_EVENT_COMPLETED; '
     'e->reason = WMI_SCAN_REASON_COMPLETED; e->vdev_id = 1)',
     'struct wmi_scan_event o = {0}; r = ath11k_pull_scan_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('scan short', 'Scan', 'T(WMI_TAG_SCAN_EVENT, 8); n += 8;',
     'struct wmi_scan_event o = {0}; r = ath11k_pull_scan_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('scan missing', 'Scan', 'F(WMI_TAG_ROAM_EVENT, struct wmi_roam_event, e->vdev_id = 1)',
     'struct wmi_scan_event o = {0}; r = ath11k_pull_scan_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('mgmt rx beacon', 'ManagementReceive',
     'F(WMI_TAG_MGMT_RX_HDR, struct wmi_mgmt_rx_hdr, e->channel = 6; e->snr = 40; e->rate = 1000; e->phy_mode = 3; '
     'e->buf_len = 61; e->status = 0; e->rssi_ctl[0] = 0x11223344; e->rssi_ctl[1] = 0x55; e->flags = 2; e->rssi = -50; '
     'e->tsf_delta = 77; e->pdev_id = 0x101; e->chan_freq = 2437) A(WMI_TAG_ARRAY_BYTE, 64, 0x80) '
     'A(WMI_TAG_ARRAY_BYTE, 8, 0x55)', None),
    ('mgmt rx no frame', 'ManagementReceive',
     'F(WMI_TAG_MGMT_RX_HDR, struct wmi_mgmt_rx_hdr, e->channel = 36; e->buf_len = 10)', None),
    ('mgmt rx too long', 'ManagementReceive',
     'F(WMI_TAG_MGMT_RX_HDR, struct wmi_mgmt_rx_hdr, e->channel = 36; e->buf_len = 30) A(WMI_TAG_ARRAY_BYTE, 24, 1)',
     None),
    ('mgmt tx compl', 'ManagementTransmitCompletion',
     'F(WMI_TAG_MGMT_TX_COMPL_EVENT, struct wmi_mgmt_tx_compl_event, e->desc_id = 0x10005; e->status = 1; '
     'e->pdev_id = 2; e->ppdu_id = 99; e->ack_rssi = 61)',
     'struct wmi_mgmt_tx_compl_event o = {0}; r = ath11k_pull_mgmt_tx_compl_param_tlv(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('vdev start resp', 'VdevStartResponse',
     'F(WMI_TAG_VDEV_START_RESPONSE_EVENT, struct wmi_vdev_start_resp_event, e->vdev_id = 1; e->requestor_id = 2; '
     'e->resp_type = 1; e->status = 0; e->chain_mask = 3; e->smps_mode = 4; e->mac_id = 5; e->cfgd_tx_streams = 2; '
     'e->cfgd_rx_streams = 2; e->max_allowed_tx_power = -3)',
     'struct wmi_vdev_start_resp_event o = {0}; r = ath11k_pull_vdev_start_resp_tlv(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('vdev stopped', 'VdevStopped', 'F(WMI_TAG_VDEV_STOPPED_EVENT, struct wmi_vdev_stopped_event, e->vdev_id = 3)',
     'u32 o = 0; r = ath11k_pull_vdev_stopped_param_tlv(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('vdev delete resp', 'VdevDeleteResponse',
     'F(WMI_TAG_VDEV_DELETE_RESP_EVENT, struct wmi_vdev_delete_resp_event, e->vdev_id = 2)',
     'struct wmi_vdev_delete_resp_event o = {0}; r = ath11k_pull_vdev_del_resp_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('peer delete resp', 'PeerDeleteResponse',
     'F(WMI_TAG_PEER_DELETE_RESP_EVENT, struct wmi_peer_delete_resp_event, e->vdev_id = 1; '
     'memcpy(e->peer_macaddr.addr, "\\x02\\x00\\x00\\xaa\\xbb\\xcc", 6); e->peer_macaddr.addr[6] = 9)',
     'struct wmi_peer_delete_resp_event o = {0}; r = ath11k_pull_peer_del_resp_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('install key compl', 'InstallKeyComplete',
     'F(WMI_TAG_VDEV_INSTALL_KEY_COMPLETE_EVENT, struct wmi_vdev_install_key_compl_event, e->vdev_id = 0; '
     'memcpy(e->peer_macaddr.addr, "\\x02\\x00\\x00\\xaa\\xbb\\xcc", 6); e->key_idx = 2; e->key_flags = 2; e->status = 1)',
     'struct wmi_vdev_install_key_complete_arg a = {0}; r = ath11k_pull_vdev_install_key_compl_ev(ab, &skb, &a); '
     'TRACE("%u,%u,%u,%u,", a.vdev_id, a.key_idx, a.key_flags, a.status); if (a.macaddr) hex(a.macaddr, 6);'),
    ('peer assoc conf', 'PeerAssocConfirm',
     'F(WMI_TAG_PEER_ASSOC_CONF_EVENT, struct wmi_peer_assoc_conf_event, e->vdev_id = 2; '
     'memcpy(e->peer_macaddr.addr, "\\x02\\x00\\x00\\xaa\\xbb\\xcc", 6))',
     'struct wmi_peer_assoc_conf_arg a = {0}; r = ath11k_pull_peer_assoc_conf_ev(ab, &skb, &a); '
     'TRACE("%u,", a.vdev_id); if (a.macaddr) hex(a.macaddr, 6);'),
    ('roam', 'Roam', 'F(WMI_TAG_ROAM_EVENT, struct wmi_roam_event, e->vdev_id = 1; e->reason = WMI_ROAM_REASON_BEACON_MISS; '
     'e->rssi = 0xffffffb0)',
     'struct wmi_roam_event o = {0}; r = ath11k_pull_roam_ev(ab, &skb, &o); hex(&o, sizeof(o));'),
    ('kickout', 'Kickout', 'F(WMI_TAG_PEER_STA_KICKOUT_EVENT, struct wmi_peer_sta_kickout_event, '
     'memcpy(e->peer_macaddr.addr, "\\x02\\x00\\x00\\xaa\\xbb\\xcc", 6))',
     'struct wmi_peer_sta_kickout_arg a = {0}; r = ath11k_pull_peer_sta_kickout_ev(ab, &skb, &a); '
     'if (a.mac_addr) hex(a.mac_addr, 6);'),
    ('reg chan list', 'Regulatory',
     'F(WMI_TAG_REG_CHAN_LIST_CC_EVENT, struct wmi_reg_chan_list_cc_event, e->status_code = WMI_REG_SET_CC_STATUS_PASS; '
     'e->phy_id = 0; memcpy(&e->alpha2, "US", 2); e->num_phy = 1; e->country_id = 840; e->domain_code = 0x3a; '
     'e->dfs_region = 1; e->phybitmap = 0; e->min_bw_2ghz = 20; e->max_bw_2ghz = 40; e->min_bw_5ghz = 20; '
     'e->max_bw_5ghz = 160; e->num_2ghz_reg_rules = 1; e->num_5ghz_reg_rules = 3) T(WMI_TAG_ARRAY_STRUCT, 64); ' +
     ' '.join([rule(2402, 2472, 40, 30, 0, 0), rule(5170, 5250, 80, 23, 6, 0x100), rule(5250, 5330, 80, 23, 6, 0x10),
               rule(5735, 5835, 80, 30, 6, 0x2)]),
     'struct cur_regulatory_info g; memset(&g, 0, sizeof(g)); r = ath11k_pull_reg_chan_list_update_ev(ab, &skb, &g); '
     'if (!r) reginfo(&g);'),
    ('reg chan list ext', 'RegulatoryExtended',
     'F(WMI_TAG_REG_CHAN_LIST_CC_EXT_EVENT, struct wmi_reg_chan_list_cc_ext_event, e->status_code = 7; e->phy_id = 1; '
     'memcpy(&e->alpha2, "DE", 2); e->num_phy = 1; e->country_id = 276; e->domain_code = 0x37; e->dfs_region = 2; '
     'e->min_bw_2ghz = 20; e->max_bw_2ghz = 40; e->min_bw_5ghz = 20; e->max_bw_5ghz = 160; e->num_2ghz_reg_rules = 1; '
     'e->num_5ghz_reg_rules = 3; e->client_type = 1; e->rnr_tpe_usable = 1; e->unspecified_ap_usable = 0; '
     'e->domain_code_6ghz_ap_lpi = 5; e->domain_code_6ghz_ap_sp = 6; e->domain_code_6ghz_ap_vlp = 7; '
     'e->domain_code_6ghz_client_lpi[0] = 8; e->domain_code_6ghz_client_lpi[1] = 9; e->domain_code_6ghz_client_sp[0] = 10; '
     'e->domain_code_6ghz_client_vlp[1] = 11; e->domain_code_6ghz_super_id = 0x21; e->min_bw_6ghz_ap_sp = 20; '
     'e->max_bw_6ghz_ap_sp = 160; e->min_bw_6ghz_ap_lpi = 20; e->max_bw_6ghz_ap_lpi = 80; e->min_bw_6ghz_ap_vlp = 20; '
     'e->max_bw_6ghz_ap_vlp = 40; e->min_bw_6ghz_client_sp[0] = 20; e->max_bw_6ghz_client_sp[0] = 160; '
     'e->min_bw_6ghz_client_lpi[1] = 20; e->max_bw_6ghz_client_lpi[1] = 320; e->max_bw_6ghz_client_vlp[0] = 40; '
     'e->num_6ghz_reg_rules_ap_lpi = 1; e->num_6ghz_reg_rules_ap_sp = 1; e->num_6ghz_reg_rules_ap_vlp = 0; '
     'e->num_6ghz_reg_rules_client_lpi[0] = 1; e->num_6ghz_reg_rules_client_sp[0] = 1; '
     'e->num_6ghz_reg_rules_client_vlp[1] = 2) T(WMI_TAG_ARRAY_STRUCT, 200); ' +
     ' '.join([ext_rule(2402, 2482, 40, 20, 0, 0, 0, 0), ext_rule(5170, 5330, 160, 23, 0, 0x10, 0, 0),
               ext_rule(5945, 6425, 160, 23, 0, 0, 1, -1), ext_rule(5490, 5730, 160, 30, 0, 0x10, 0, 0),
               ext_rule(5945, 6425, 320, 23, 0, 0x40, 1, 11), ext_rule(5945, 6425, 160, 36, 0, 0, 1, 23),
               ext_rule(5945, 6425, 320, 24, 0, 0x40, 1, -1), ext_rule(5945, 6425, 160, 30, 0, 0, 1, 17),
               ext_rule(5945, 6105, 80, 14, 0, 0, 1, -5), ext_rule(6105, 6425, 160, 14, 0, 0, 1, -6)]),
     'struct cur_regulatory_info g; memset(&g, 0, sizeof(g)); r = ath11k_pull_reg_chan_list_ext_update_ev(ab, &skb, &g); '
     'if (!r) reginfo(&g);'),
    ('reg chan list ext none', 'RegulatoryExtended',
     'F(WMI_TAG_REG_CHAN_LIST_CC_EXT_EVENT, struct wmi_reg_chan_list_cc_ext_event, memcpy(&e->alpha2, "00", 2))',
     'struct cur_regulatory_info g; memset(&g, 0, sizeof(g)); r = ath11k_pull_reg_chan_list_ext_update_ev(ab, &skb, &g); '
     'if (!r) reginfo(&g);'),
    ('reg chan list ext too many', 'RegulatoryExtended',
     'F(WMI_TAG_REG_CHAN_LIST_CC_EXT_EVENT, struct wmi_reg_chan_list_cc_ext_event, e->num_5ghz_reg_rules = 11)',
     'struct cur_regulatory_info g; memset(&g, 0, sizeof(g)); r = ath11k_pull_reg_chan_list_ext_update_ev(ab, &skb, &g); '
     'if (!r) reginfo(&g);'),
]

MGMT_CALL = ('struct mgmt_rx_event_params o; memset(&o, 0, sizeof(o)); r = ath11k_pull_mgmt_rx_params_tlv(ab, &skb, &o); '
             'hex(&o, sizeof(o)); if (!r) TRACE(" o%u,%u", (u32)(skb.data - b), skb.len);')


def event_trace(generator, linux):
    base = os.path.join(linux, generator.BASE)
    program = generator.Program()
    program.add(None, generator.PRELUDE + qualcomm_wmi_trace.STUBS)
    items = []
    for name in ['htc.h', 'wmi.h']:
        items += [item for item in generator.parse_file(os.path.join(base, name), name) if item.kind != 'forward']
    for path, names in [('include/uapi/linux/nl80211.h', ['nl80211_band'])]:
        for item in generator.parse_file(os.path.join(linux, path), path, True):
            if item.kind == 'enum' and item.name in names:
                items.insert(0, item)
    for kinds in [('define',), ('enum',)]:
        for item in items:
            if item.kind in kinds:
                program.add(item, item.text)
    for item in items:
        if item.kind not in ('define', 'enum'):
            program.add(item, item.text)
    core_h = generator.strip_comments(open(os.path.join(base, 'core.h')).read())
    for struct in ['ath11k_band_cap', 'ath11k_pdev_cap', 'ath11k_pdev']:
        text = re.search(r'^struct %s \{.*?^\};' % struct, core_h, re.M | re.S).group(0)
        program.add(generator.Item('stub', struct, text, 'core.h', required=True), text)
    for define in re.findall(r'^#define ATH11K_(?:MIN|MAX)_6G_FREQ\b.*$', core_h, re.M):
        program.add(None, define)
    program.add(None, qualcomm_wmi_trace.BASE_STRUCT)
    program.add(None, EXTRA)
    wmi_h = generator.strip_comments(open(os.path.join(base, 'wmi.h')).read())
    program.add(None, qualcomm_wmi_trace.function_text(wmi_h, 'ath11k_wmi_cc_setting_code_to_reg'))
    wmi_c = generator.strip_comments(open(os.path.join(base, 'wmi.c')).read())
    for struct in ['wmi_tlv_policy', 'wmi_tlv_mgmt_rx_parse']:
        program.add(None, re.search(r'^struct %s \{.*?^\};' % struct, wmi_c, re.M | re.S).group(0))
    program.add(None, generator.block_after(wmi_c, wmi_c.index('static const struct wmi_tlv_policy wmi_tlv_policies')))
    for name in FUNCTIONS:
        program.add(None, qualcomm_wmi_trace.function_text(wmi_c, name))
    main = ['int main(void) {', 'static struct ath11k_base abv; struct ath11k_base *ab = &abv; static u8 b[4096]; '
            'u32 n, i; int r; struct sk_buff skb;',
            '#define T(tag, len) (*(u32 *)(b + n) = FIELD_PREP(WMI_TLV_TAG, tag) | FIELD_PREP(WMI_TLV_LEN, len), n += 4)',
            '#define F(tag, type, body) { type *e = (type *)(b + n + 4); T(tag, sizeof(type)); body; n += sizeof(type); }',
            '#define A(tag, len, first) { u32 k; T(tag, len); for (k = 0; k < (len); k++) b[n + k] = (first) + k; '
            'n += (len); }',
            '#define R(s, e, bw, p, g, f) { struct wmi_regulatory_rule_struct *x = (void *)(b + n); '
            'x->tlv_header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_REGULATORY_RULE_STRUCT) | FIELD_PREP(WMI_TLV_LEN, 12); '
            'x->freq_info = FIELD_PREP(REG_RULE_START_FREQ, s) | FIELD_PREP(REG_RULE_END_FREQ, e); '
            'x->bw_pwr_info = FIELD_PREP(REG_RULE_MAX_BW, bw) | FIELD_PREP(REG_RULE_REG_PWR, p) | '
            'FIELD_PREP(REG_RULE_ANT_GAIN, g); x->flag_info = FIELD_PREP(REG_RULE_FLAGS, f); n += sizeof(*x); }',
            '#define E(s, e, bw, p, g, f, psd, eirp) { struct wmi_regulatory_ext_rule *x = (void *)(b + n); '
            'x->tlv_header = FIELD_PREP(WMI_TLV_TAG, WMI_TAG_REGULATORY_RULE_EXT_STRUCT) | FIELD_PREP(WMI_TLV_LEN, 16); '
            'x->freq_info = FIELD_PREP(REG_RULE_START_FREQ, s) | FIELD_PREP(REG_RULE_END_FREQ, e); '
            'x->bw_pwr_info = FIELD_PREP(REG_RULE_MAX_BW, bw) | FIELD_PREP(REG_RULE_REG_PWR, p) | '
            'FIELD_PREP(REG_RULE_ANT_GAIN, g); x->flag_info = FIELD_PREP(REG_RULE_FLAGS, f); '
            'x->psd_power_info = FIELD_PREP(REG_RULE_PSD_INFO, psd) | FIELD_PREP(REG_RULE_PSD_EIRP, (u8)(eirp)); '
            'n += sizeof(*x); }']
    for index, (label, kind, build, call) in enumerate(EVENTS):
        main.append('{ n = 0; memset(b, 0, sizeof(b)); memset(&abv, 0, sizeof(abv)); trace_at = 0; trace[0] = 0; %s' % build)
        main.append('printf("EVENT %d "); for (i = 0; i < n; i++) printf("%%02x", b[i]); printf("\\n");' % index)
        main.append('skb.data = b; skb.len = n; %s printf("RESULT %d r%%d %%s\\n", r, trace); }' % (
            call or MGMT_CALL, index))
    main.append('return 0; }')
    program.add(None, '\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        binary = generator.compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    events, results = {}, {}
    for line in output:
        kind, index, rest = line.split(' ', 2)
        (events if kind == 'EVENT' else results)[int(index)] = rest

    def chunks(text):
        parts = [text[i:i + 100] for i in range(0, len(text), 100)] or ['']
        return "'%s'" % "' +\n      '".join(parts)

    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py (qualcomm_wmi_event_trace.py): events',
           '  built with Linux 7.3.7\'s wmi.h and what its ath11k_pull_* functions, compiled on the host,',
           '  made of them (r<return> and the result\'s bytes). Do not edit. }', '', 'type',
           '  TAth11kWmiEventKind = (WmiEventScan, WmiEventManagementReceive, WmiEventManagementTransmitCompletion,',
           '    WmiEventVdevStartResponse, WmiEventVdevStopped, WmiEventVdevDeleteResponse, WmiEventPeerDeleteResponse,',
           '    WmiEventInstallKeyComplete, WmiEventPeerAssocConfirm, WmiEventRoam, WmiEventKickout,',
           '    WmiEventRegulatory, WmiEventRegulatoryExtended);',
           '  TAth11kWmiEventCase = record', '    Name: string;', '    Kind: TAth11kWmiEventKind;', '    Data: string;',
           '    Linux: string;', '  end;', '', 'const',
           '  Ath11kWmiEventCases: array[0..%d] of TAth11kWmiEventCase = (' % (len(EVENTS) - 1)]
    rows = []
    for index, (label, kind, _, _) in enumerate(EVENTS):
        rows.append("    (Name: '%s'; Kind: WmiEvent%s; Data:\n      %s;\n     Linux:\n      %s)" % (
            label, kind, chunks(events[index]), chunks(results[index])))
    out.append(',\n'.join(rows) + ');')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommWmiEvents.inc'), out)
