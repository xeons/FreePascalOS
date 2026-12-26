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
Part of make-qualcomm-wlan.py: the WMI commands of a station up to
scanning, as Linux's ath11k wmi.c builds them (compiled on the host over
the stubs of qualcomm_wmi_trace.py). Each command below is a C call of
Linux's function and the Pascal call of QualcommWireless.WmiCommands'
with the same arguments; the bytes Linux sent go with the Pascal call into
tools/WirelessTest/WirelessTest.QualcommWmiCommands.inc, a procedure the
host test runs. The scan requests are filled as ath11k_mac_op_hw_scan
fills scan_req_params after ath11k_wmi_start_scan_init.
"""

import os
import re
import subprocess
import tempfile

import qualcomm_wmi_trace

COMMAND_FUNCTIONS = ['ath11k_wmi_cmd_send_nowait', 'ath11k_wmi_cmd_send', 'ath11k_wmi_alloc_skb',
                     'ath11k_wmi_pdev_set_param', 'ath11k_wmi_vdev_set_param_cmd', 'ath11k_wmi_vdev_create',
                     'ath11k_wmi_vdev_delete', 'ath11k_wmi_scan_prob_req_oui',
                     'ath11k_wmi_send_dfs_phyerr_offload_enable_cmd', 'ath11k_wmi_pdev_lro_cfg',
                     'ath11k_wmi_send_scan_chan_list_cmd', 'ath11k_wmi_copy_scan_event_cntrl_flags',
                     'ath11k_wmi_send_scan_start_cmd', 'ath11k_wmi_start_scan_init', 'ath11k_wmi_send_scan_stop_cmd',
                     'ath11k_wmi_set_sta_ps_param', 'ath11k_wmi_send_set_current_country_cmd',
                     'ath11k_wmi_vdev_stop', 'ath11k_wmi_vdev_down', 'ath11k_wmi_put_wmi_channel',
                     'ath11k_wmi_vdev_start', 'ath11k_wmi_vdev_up', 'ath11k_wmi_send_peer_create_cmd',
                     'ath11k_wmi_send_peer_delete_cmd', 'ath11k_wmi_pdev_set_ps_mode',
                     'ath11k_wmi_set_peer_param', 'ath11k_wmi_send_peer_flush_tids_cmd',
                     'ath11k_wmi_peer_rx_reorder_queue_setup', 'ath11k_wmi_vdev_install_key',
                     'ath11k_wmi_copy_peer_flags', 'ath11k_wmi_send_peer_assoc_cmd', 'ath11k_wmi_mgmt_get_freq',
                     'ath11k_wmi_mgmt_send', 'ath11k_wmi_send_wmm_update_cmd_tlv', 'ath11k_wmi_sta_keepalive']

COMMAND_BASE = r"""
struct ath11k {
	struct ath11k_base *ab;
	struct ath11k_pdev_wmi *wmi;
	struct ath11k_pdev *pdev;
	u8 pdev_idx;
	int state_11d;
	u8 mac_addr[6];
	struct { bool is_roc; u32 roc_freq; } scan;
};
#define NL80211_IFTYPE_STATION 2
struct ieee80211_bss_conf { bool nontransmitted; u8 transmitter_bssid[6]; u8 bssid_index; u8 bssid_indicator; };
struct ieee80211_vif { int type; struct ieee80211_bss_conf bss_conf; };
struct ath11k_vif { struct ieee80211_vif *vif; };
static struct ath11k_vif *ath11k_mac_get_arvif(struct ath11k *ar, u32 vdev_id) { return NULL; }
struct ieee80211_tx_info { u32 flags; };
#define IEEE80211_SKB_CB(s) ((struct ieee80211_tx_info *)((s)->cb + 40))
#define IEEE80211_TX_CTL_TX_OFFCHAN 2
#define ath11k_ce_byte_swap(p, n) do { } while (0)
#define ATH11K_FLAG_HW_CRYPTO_DISABLED 3
#define lower_32_bits(n) ((u32)(n))
#define upper_32_bits(n) ((u32)((u64)(n) >> 32))
static u32 seeds[16];
static void get_random_bytes(void *p, int n)
{
	memcpy(p, seeds, n);
}
#define eth_broadcast_addr(a) memset(a, 0xff, 6)
#define ATH11K_11D_PREPARING 1
"""

# The hw_scan fill of mac.c for a request: channels (frequency, only if RNR
# found), SSIDs, extra elements, random address, duration, single pdev,
# 11d preparing; then ath11k_wmi_send_scan_start_cmd. TRACE("t%u") is the
# timeout ath11k_mac_op_hw_scan arms.
HW_SCAN = r"""{
	static const u32 freqs[] = { %(freqs)s }; static const int rnr[] = { %(rnr)s };
	static const char *ssids[] = { %(ssids)s }; static const u8 ie[] = { %(ie)s };
	struct scan_req_params *arg = calloc(1, sizeof(*arg) + sizeof(u32) * 64);
	u32 timeout; int i, nssid = %(nssid)d, nchan = %(nchan)d, nie = %(nie)d;
	ar.state_11d = %(prep)d;
	arg->num_chan = nchan;
	ath11k_wmi_start_scan_init(&ar, arg);
	arg->vdev_id = %(vdev)d;
	arg->scan_id = ATH11K_SCAN_ID;
	if (%(single)d) arg->scan_f_filter_prb_req = 1;
	if (nie) { arg->extraie.ptr = (u8 *)ie; arg->extraie.len = nie; }
	if (nssid) {
		arg->num_ssids = nssid;
		for (i = 0; i < nssid; i++) { arg->ssid[i].length = strlen(ssids[i]); memcpy(arg->ssid[i].ssid, ssids[i], strlen(ssids[i])); }
	} else
		arg->scan_f_passive = 1;
	for (i = 0; i < nchan; i++) {
		if (test_bit(WMI_TLV_SERVICE_SCAN_CONFIG_PER_CHANNEL, ab->wmi_ab.svc_map)) {
			arg->chan_list[i] = FIELD_PREP(WMI_SCAN_CONFIG_PER_CHANNEL_MASK, freqs[i]);
			if (rnr[i]) arg->chan_list[i] |= WMI_SCAN_CH_FLAG_SCAN_ONLY_IF_RNR_FOUND;
		} else
			arg->chan_list[i] = freqs[i];
	}
	if (%(random)d) {
		static const u8 a[6] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55 }, m[6] = { 0xff, 0xff, 0xff, 0, 0, 0 };
		arg->scan_f_add_spoofed_mac_in_probe = 1;
		memcpy(arg->mac_addr.addr, a, 6); memcpy(arg->mac_mask.addr, m, 6);
	}
	if (%(duration)d) {
		arg->dwell_time_active = %(duration)d; arg->dwell_time_active_2g = %(duration)d;
		arg->dwell_time_active_6g = %(duration)d; arg->dwell_time_passive = %(duration)d;
		arg->dwell_time_passive_6g = %(duration)d; arg->burst_duration = %(duration)d;
		timeout = min_t(u32, arg->max_rest_time * (arg->num_chan - 1) + (%(duration)d + 10) * arg->num_chan,
				arg->max_scan_time);
	} else
		timeout = arg->max_scan_time;
	timeout += 200;
	TRACE("r%%d ", ath11k_wmi_send_scan_start_cmd(&ar, arg)); TRACE("t%%u ", timeout);
	free(arg);
}"""

HW_SCAN_PASCAL = """  FillChar(Request, SizeOf(Request), 0);
  Request.VdevId := %(vdev)d;
  Request.SinglePdevOnly := %(singleb)s;
  Request.Preparing11d := %(prepb)s;
  Request.ChannelCount := %(nchan)d;
%(pchan)s  Request.SsidCount := %(nssid)d;
%(pssid)s  Request.ElementsLength := %(nie)d;
%(pie)s  Request.RandomAddress := %(randomb)s;
  Request.Address[0] := $02; Request.Address[1] := $11; Request.Address[2] := $22; Request.Address[3] := $33;
  Request.Address[4] := $44; Request.Address[5] := $55;
  Request.AddressMask[0] := $FF; Request.AddressMask[1] := $FF; Request.AddressMask[2] := $FF;
  if not Request.RandomAddress then
  begin
    FillChar(Request.Address, 6, 0);
    FillChar(Request.AddressMask, 6, 0);
  end;
  Request.Duration := %(duration)d;
  Say('r' + IntToStr(Ath11kWmiStartScan(Wmi, 0, Request, Timeout)) + ' ');
  Say('t' + IntToStr(Timeout) + ' ');
"""


def hw_scan(vdev, single, prep, freqs, rnr, ssids, ie, random, duration):
    values = dict(vdev=vdev, single=single, prep=prep, freqs=', '.join(str(f) for f in freqs) or '0',
                  rnr=', '.join(str(r) for r in rnr) or '0', nchan=len(freqs),
                  ssids=', '.join('"%s"' % s for s in ssids) or '0', nssid=len(ssids),
                  ie=', '.join('0x%02x' % b for b in ie) or '0', nie=len(ie), random=random, duration=duration,
                  singleb='True' if single else 'False', prepb='True' if prep else 'False',
                  randomb='True' if random else 'False')
    values['pchan'] = ''.join('  Request.Frequencies[%d] := %d; Request.OnlyIfRnr[%d] := %s;\n' % (
        i, f, i, 'True' if r else 'False') for i, (f, r) in enumerate(zip(freqs, rnr)))
    values['pssid'] = ''.join("  Request.SsidLengths[%d] := %d; Move(PChar('%s')^, Request.Ssids[%d, 0], %d);\n" % (
        i, len(s), s, i, len(s)) for i, s in enumerate(ssids))
    values['pie'] = ''.join('  Request.Elements[%d] := $%02X;\n' % (i, b) for i, b in enumerate(ie))
    return HW_SCAN % values, HW_SCAN_PASCAL % values


def chan_list(pdev, channels):
    """channels: (mhz, passive, dfs, phy, cfreq1, maxpower, maxregpower, antenna, psc)."""
    c = ['{ struct scan_chan_list_params *p = calloc(1, sizeof(*p) + %d * sizeof(struct channel_param)); '
         'p->pdev_id = %d; p->nallchans = %d;' % (len(channels), pdev, len(channels))]
    pas = []
    for i, (mhz, passive, dfs, phy, cfreq1, maxpower, maxreg, antenna, psc) in enumerate(channels):
        c.append('p->ch_param[%d].mhz = %d; p->ch_param[%d].is_chan_passive = %d; p->ch_param[%d].dfs_set = %d; '
                 'p->ch_param[%d].allow_ht = 1; p->ch_param[%d].allow_vht = 1; p->ch_param[%d].allow_he = 1; '
                 'p->ch_param[%d].phy_mode = %d; p->ch_param[%d].cfreq1 = %d; p->ch_param[%d].maxpower = %d; '
                 'p->ch_param[%d].maxregpower = %d; p->ch_param[%d].antennamax = %d; p->ch_param[%d].psc_channel = %d;'
                 % (i, mhz, i, passive, i, dfs, i, i, i, i, phy, i, cfreq1, i, maxpower, i, maxreg, i, antenna, i,
                    psc))
        pas.append('  Channels[%d].Mhz := %d; Channels[%d].Passive := %s; Channels[%d].DfsSet := %s; '
                   'Channels[%d].AllowHt := True; Channels[%d].AllowVht := True; Channels[%d].AllowHe := True;\n'
                   '  Channels[%d].PhyMode := %d; Channels[%d].CenterFrequency1 := %d; Channels[%d].MaximumPower := %d; '
                   'Channels[%d].MaximumRegulatoryPower := %d; Channels[%d].AntennaMaximum := %d; '
                   'Channels[%d].PscChannel := %s;\n' % (
                       i, mhz, i, 'True' if passive else 'False', i, 'True' if dfs else 'False', i, i, i, i, phy, i,
                       cfreq1, i, maxpower, i, maxreg, i, antenna, i, 'True' if psc else 'False'))
    c.append('TRACE("r%d ", ath11k_wmi_send_scan_chan_list_cmd(&ar, p)); free(p); }')
    return (' '.join(c), '  FillChar(Channels, SizeOf(Channels), 0);\n' + ''.join(pas) +
            "  Say('r' + IntToStr(Ath11kWmiScanChannelList(Wmi, 0, %d, @Channels[0], %d)) + ' ');\n" % (
                pdev, len(channels)))


def simple(c_call, pascal_call):
    return 'TRACE("r%%d ", %s);' % c_call, "  Say('r' + IntToStr(%s) + ' ');\n" % pascal_call


def assign(c_var, p_var, fields):
    """fields: (C member, Pascal member, value); a bool value is a Pascal Boolean."""
    c, pas = [], []
    for c_field, p_field, value in fields:
        if isinstance(value, bool):
            c.append('%s.%s = %d;' % (c_var, c_field, int(value)))
            pas.append('  %s.%s := %s;\n' % (p_var, p_field, 'True' if value else 'False'))
        else:
            c.append('%s.%s = %d;' % (c_var, c_field, value))
            pas.append('  %s.%s := %d;\n' % (p_var, p_field, value))
    return ' '.join(c), ''.join(pas)


def byte_array(c_name, p_name, data):
    c = 'static const u8 %s[] = { %s };' % (c_name, ', '.join('0x%02x' % b for b in data) or '0')
    pas = ''.join('  %s[%d] := $%02X;\n' % (p_name, i, b) for i, b in enumerate(data))
    return c, pas


def vdev_start(restart, crypto_off, channel, fields, ssid):
    c_channel, p_channel = assign('a.channel', 'Start.Channel', channel)
    c_fields, p_fields = assign('a', 'Start', fields)
    c_ssid, p_ssid = byte_array('ssid', 'Start.Ssid', ssid)
    c = ('{ %s struct wmi_vdev_start_req_arg a = { 0 }; %s %s if (%d) { a.ssid = (u8 *)ssid; a.ssid_len = %d; } '
         'if (%d) set_bit(ATH11K_FLAG_HW_CRYPTO_DISABLED, &ab->dev_flags); '
         'TRACE("r%%d ", ath11k_wmi_vdev_start(&ar, &a, %d)); ab->dev_flags = 0; }' % (
             c_ssid, c_channel, c_fields, len(ssid), len(ssid), crypto_off, restart))
    pas = ('  FillChar(Start, SizeOf(Start), 0);\n' + p_channel + p_fields + p_ssid +
           '  Start.SsidLength := %d;\n  Start.HardwareCryptoDisabled := %s;\n' % (
               len(ssid), 'True' if crypto_off else 'False') +
           "  Say('r' + IntToStr(Ath11kWmiVdevStart(Wmi, 0, Start, %s)) + ' ');\n" % (
               'True' if restart else 'False'))
    return c, pas


def peer_assoc(crypto_off, fields, legacy, ht, he):
    c_fields, p_fields = assign('a', 'Assoc', fields)
    c = ['{ struct peer_assoc_params a; int i; memset(&a, 0, sizeof(a)); %s' % c_fields]
    pas = ['  FillChar(Assoc, SizeOf(Assoc), 0);\n' + p_fields]
    for name, pname, rates in [('peer_legacy_rates', 'PeerLegacyRates', legacy), ('peer_ht_rates', 'PeerHtRates', ht)]:
        c.append('a.%s.num_rates = %d;' % (name, len(rates)))
        c.extend('a.%s.rates[%d] = %d;' % (name, i, r) for i, r in enumerate(rates))
        pas.append('  Assoc.%s.NumRates := %d;\n' % (pname, len(rates)))
        pas.extend('  Assoc.%s.Rates[%d] := %d;\n' % (pname, i, r) for i, r in enumerate(rates))
    c.append('a.peer_he_mcs_count = %d;' % len(he))
    pas.append('  Assoc.PeerHeMcsCount := %d;\n' % len(he))
    for i, (rx, tx) in enumerate(he):
        c.append('a.peer_he_rx_mcs_set[%d] = 0x%x; a.peer_he_tx_mcs_set[%d] = 0x%x;' % (i, rx, i, tx))
        pas.append('  Assoc.PeerHeRxMcsSet[%d] := $%X; Assoc.PeerHeTxMcsSet[%d] := $%X;\n' % (i, rx, i, tx))
    c.append('for (i = 0; i < 6; i++) a.peer_mac[i] = 0x10 + i; for (i = 0; i < 3; i++) '
             'a.peer_he_cap_phyinfo[i] = 0x01020304 * (i + 1); a.peer_ppet.numss_m1 = 1; a.peer_ppet.ru_bit_mask = 0x7; '
             'for (i = 0; i < 8; i++) a.peer_ppet.ppet16_ppet8_ru3_ru0[i] = 0x11 * i;')
    pas.append('  for Index := 0 to 5 do\n    Assoc.PeerMac[Index] := $10 + Index;\n'
               '  for Index := 0 to 2 do\n    Assoc.PeerHeCapPhyinfo[Index] := LongWord($01020304 * (Index + 1));\n'
               '  Assoc.PeerPpet.NumssM1 := 1; Assoc.PeerPpet.RuBitMask := 7;\n'
               '  for Index := 0 to 7 do\n    Assoc.PeerPpet.Ppet16Ppet8Ru3Ru0[Index] := $11 * Index;\n')
    c.append('if (%d) set_bit(ATH11K_FLAG_HW_CRYPTO_DISABLED, &ab->dev_flags); '
             'TRACE("r%%d ", ath11k_wmi_send_peer_assoc_cmd(&ar, &a)); ab->dev_flags = 0; }' % crypto_off)
    pas.append("  Say('r' + IntToStr(Ath11kWmiPeerAssoc(Wmi, 0, Assoc, %s)) + ' ');\n" % (
        'True' if crypto_off else 'False'))
    return ' '.join(c), ''.join(pas)


def install_key(fields, key, rsc):
    c_fields, p_fields = assign('a', 'Key', fields)
    c_key, p_key = byte_array('key', 'Key.Key', key + [0] * (36 - len(key)))
    c = ('{ %s static const u8 mac[6] = { 0x00, 0x11, 0x22, 0x33, 0x44, 0x55 }; struct wmi_vdev_install_key_arg a = { 0 }; '
         '%s a.macaddr = mac; a.key_len = %d; a.key_data = key; a.key_rsc_counter = 0x%xULL; '
         'TRACE("r%%d ", ath11k_wmi_vdev_install_key(&ar, &a)); }' % (c_key, c_fields, len(key), rsc))
    pas = ('  FillChar(Key, SizeOf(Key), 0);\n' + p_fields + p_key +
           '  Key.Address[0] := $00; Key.Address[1] := $11; Key.Address[2] := $22; Key.Address[3] := $33; '
           'Key.Address[4] := $44; Key.Address[5] := $55;\n'
           '  Key.KeyLength := %d;\n  Key.ReceiveSequenceCounter := QWord($%X);\n' % (len(key), rsc) +
           "  Say('r' + IntToStr(Ath11kWmiVdevInstallKey(Wmi, 0, Key)) + ' ');\n")
    return c, pas


def mgmt_send(vdev, desc, frame, bus, params, roc):
    c_frame, p_frame = byte_array('frame', 'Frame', frame)
    c = ('{ %s struct sk_buff *f = calloc(1, sizeof(*f)); f->data = f->buf; memcpy(f->data, frame, %d); f->len = %d; '
         'ATH11K_SKB_CB(f)->paddr = 0x%xULL; IEEE80211_SKB_CB(f)->flags = %s; ab->hw_params.support_off_channel_tx = %d; '
         'ar.scan.is_roc = %d; ar.scan.roc_freq = 2437; '
         'TRACE("r%%d ", ath11k_wmi_mgmt_send(&ar, %d, %d, f, %d)); free(f); ar.scan.is_roc = 0; }' % (
             c_frame, len(frame), len(frame), bus, 'IEEE80211_TX_CTL_TX_OFFCHAN' if roc else '0', int(roc),
             int(roc), vdev, desc, int(params)))
    pas = (p_frame + "  Say('r' + IntToStr(Ath11kWmiManagementSend(Wmi, 0, %d, %d, @Frame[0], %d, QWord($%X), %d, %s)) "
           "+ ' ');\n" % (vdev, desc, len(frame), bus, 2437 if roc else 0, 'True' if params else 'False'))
    return c, pas


def wmm(vdev, kind, acs):
    names = [('ac_be', 'AcBe'), ('ac_bk', 'AcBk'), ('ac_vi', 'AcVi'), ('ac_vo', 'AcVo')]
    c = ['{ struct wmi_wmm_params_all_arg a; memset(&a, 0, sizeof(a));']
    pas = ['  FillChar(Wmm, SizeOf(Wmm), 0);\n']
    for (cn, pn), (acm, aifs, cwmin, cwmax, txop, noack) in zip(names, acs):
        c.append('a.%s.acm = %d; a.%s.aifs = %d; a.%s.cwmin = %d; a.%s.cwmax = %d; a.%s.txop = %d; a.%s.no_ack = %d;'
                 % (cn, acm, cn, aifs, cn, cwmin, cn, cwmax, cn, txop, cn, noack))
        pas.append('  Wmm.%s.Acm := %d; Wmm.%s.Aifs := %d; Wmm.%s.Cwmin := %d; Wmm.%s.Cwmax := %d; Wmm.%s.Txop := %d; '
                   'Wmm.%s.NoAck := %d;\n' % (pn, acm, pn, aifs, pn, cwmin, pn, cwmax, pn, txop, pn, noack))
    c.append('TRACE("r%%d ", ath11k_wmi_send_wmm_update_cmd_tlv(&ar, %d, &a, %d)); }' % (vdev, kind))
    pas.append("  Say('r' + IntToStr(Ath11kWmiWmmUpdate(Wmi, 0, %d, Wmm, %d)) + ' ');\n" % (vdev, kind))
    return ' '.join(c), ''.join(pas)


def keepalive(vdev, enabled, method, interval):
    c = ('{ struct wmi_sta_keepalive_arg a = { 0 }; static const u8 d[6] = { 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff }; '
         'a.vdev_id = %d; a.enabled = %d; a.method = %d; a.interval = %d; a.src_ip4_addr = 0x0a000002; '
         'a.dest_ip4_addr = 0x0a000001; memcpy(a.dest_mac_addr, d, 6); '
         'TRACE("r%%d ", ath11k_wmi_sta_keepalive(&ar, &a)); }' % (vdev, enabled, method, interval))
    pas = ('  FillChar(Keepalive, SizeOf(Keepalive), 0);\n'
           '  Keepalive.VdevId := %d; Keepalive.Enabled := %d; Keepalive.Method := %d; Keepalive.Interval := %d;\n'
           '  Keepalive.SrcIp4Addr := $0A000002; Keepalive.DestIp4Addr := $0A000001;\n'
           '  Keepalive.DestMacAddr[0] := $AA; Keepalive.DestMacAddr[1] := $BB; Keepalive.DestMacAddr[2] := $CC; '
           'Keepalive.DestMacAddr[3] := $DD; Keepalive.DestMacAddr[4] := $EE; Keepalive.DestMacAddr[5] := $FF;\n'
           "  Say('r' + IntToStr(Ath11kWmiStationKeepalive(Wmi, 0, Keepalive)) + ' ');\n" % (
               vdev, enabled, method, interval))
    return c, pas


BSSID = "static const u8 bssid[6] = { 0x02, 0x00, 0x00, 0xaa, 0xbb, 0xcc };"
BSSID_PASCAL = ("  Address[0] := $02; Address[1] := $00; Address[2] := $00; Address[3] := $AA; Address[4] := $BB; "
                "Address[5] := $CC;\n")


def station_commands():
    he80 = [('freq', 'Freq', 5180), ('band_center_freq1', 'BandCenterFreq1', 5210), ('mode', 'Mode', 0x11),
            ('allow_ht', 'AllowHt', True), ('allow_vht', 'AllowVht', True), ('allow_he', 'AllowHe', True),
            ('max_power', 'MaxPower', 23), ('max_reg_power', 'MaxRegPower', 24),
            ('max_antenna_gain', 'MaxAntennaGain', 3)]
    he160 = [('freq', 'Freq', 5500), ('band_center_freq1', 'BandCenterFreq1', 5570), ('mode', 'Mode', 0x14),
             ('allow_he', 'AllowHe', True), ('chan_radar', 'ChanRadar', True), ('passive', 'Passive', True),
             ('max_power', 'MaxPower', 20), ('max_reg_power', 'MaxRegPower', 23)]
    vht8080 = [('freq', 'Freq', 5180), ('band_center_freq1', 'BandCenterFreq1', 5210),
               ('band_center_freq2', 'BandCenterFreq2', 5530), ('mode', 'Mode', 0xe), ('ht40plus', 'Ht40plus', True),
               ('freq2_radar', 'Freq2Radar', True), ('allow_ibss', 'AllowIbss', True), ('max_power', 'MaxPower', 17)]
    g = [('freq', 'Freq', 2437), ('band_center_freq1', 'BandCenterFreq1', 2437), ('mode', 'Mode', 0x3),
         ('allow_ht', 'AllowHt', True), ('max_power', 'MaxPower', 30), ('max_reg_power', 'MaxRegPower', 30)]
    fields = [('vdev_id', 'VdevId', 0), ('bcn_intval', 'BeaconInterval', 100), ('dtim_period', 'DtimPeriod', 3),
              ('pref_rx_streams', 'PreferredReceiveStreams', 2), ('pref_tx_streams', 'PreferredTransmitStreams', 2),
              ('pmf_enabled', 'PmfEnabled', True), ('he_ops', 'HeOperations', 0x3fff0),
              ('regdomain', 'RegulatoryDomain', 0)]
    ap = [('vdev_id', 'VdevId', 1), ('bcn_intval', 'BeaconInterval', 200), ('dtim_period', 'DtimPeriod', 1),
          ('hidden_ssid', 'HiddenSsid', True), ('bcn_tx_rate', 'BeaconTransmitRate', 0x43),
          ('cac_duration_ms', 'CacDuration', 60000), ('regdomain', 'RegulatoryDomain', 3),
          ('num_noa_descriptors', 'NoaDescriptors', 1), ('mbssid_flags', 'MbssidFlags', 4),
          ('mbssid_tx_vdev_id', 'MbssidTransmitVdev', 2)]
    assoc_he = [('vdev_id', 'VdevId', 0), ('peer_new_assoc', 'PeerNewAssoc', 1), ('peer_associd', 'PeerAssocid', 0xc001),
                ('peer_caps', 'PeerCaps', 0x1411), ('peer_listen_intval', 'PeerListenIntval', 1),
                ('peer_ht_caps', 'PeerHtCaps', 0x19ef), ('peer_max_mpdu', 'PeerMaxMpdu', 65535),
                ('peer_mpdu_density', 'PeerMpduDensity', 4), ('peer_rate_caps', 'PeerRateCaps', 0x2),
                ('peer_nss', 'PeerNss', 2), ('peer_vht_caps', 'PeerVhtCaps', 0x338b79b2), ('peer_phymode', 'PeerPhymode', 0x11),
                ('rx_max_rate', 'RxMaxRate', 866), ('rx_mcs_set', 'RxMcsSet', 0xfffa), ('tx_max_rate', 'TxMaxRate', 780),
                ('tx_mcs_set', 'TxMcsSet', 0xfffe), ('vht_capable', 'VhtCapable', 1), ('min_data_rate', 'MinDataRate', 6),
                ('peer_bw_rxnss_override', 'PeerBwRxnssOverride', 0x80000001),
                ('is_pmf_enabled', 'IsPmfEnabled', True), ('is_wme_set', 'IsWmeSet', True), ('qos_flag', 'QosFlag', True),
                ('apsd_flag', 'ApsdFlag', True), ('ht_flag', 'HtFlag', True), ('bw_40', 'Bw40', True),
                ('bw_80', 'Bw80', True), ('stbc_flag', 'StbcFlag', True), ('ldpc_flag', 'LdpcFlag', True),
                ('spatial_mux_flag', 'SpatialMuxFlag', True), ('vht_flag', 'VhtFlag', True), ('he_flag', 'HeFlag', True),
                ('twt_requester', 'TwtRequester', True), ('need_ptk_4_way', 'NeedPtk4Way', True),
                ('need_gtk_2_way', 'NeedGtk2Way', True), ('auth_flag', 'AuthFlag', True), ('is_assoc', 'IsAssoc', True),
                ('peer_he_cap_macinfo[0]', 'PeerHeCapMacinfo[0]', 0x12345678),
                ('peer_he_cap_macinfo[1]', 'PeerHeCapMacinfo[1]', 0x9a),
                ('peer_he_cap_macinfo_internal', 'PeerHeCapMacinfoInternal', 0x55),
                ('peer_he_caps_6ghz', 'PeerHeCaps6ghz', 0x3a), ('peer_he_ops', 'PeerHeOps', 0x44f0)]
    assoc_open = [('vdev_id', 'VdevId', 2), ('peer_new_assoc', 'PeerNewAssoc', 1), ('peer_associd', 'PeerAssocid', 3),
                  ('peer_caps', 'PeerCaps', 0x21), ('peer_listen_intval', 'PeerListenIntval', 10),
                  ('peer_nss', 'PeerNss', 1), ('peer_phymode', 'PeerPhymode', 0x3), ('is_wme_set', 'IsWmeSet', False),
                  ('ht_flag', 'HtFlag', True), ('qos_flag', 'QosFlag', True), ('auth_flag', 'AuthFlag', True),
                  ('static_mimops_flag', 'StaticMimopsFlag', True), ('dynamic_mimops_flag', 'DynamicMimopsFlag', True),
                  ('bw_160', 'Bw160', True), ('twt_responder', 'TwtResponder', True),
                  ('need_ptk_4_way', 'NeedPtk4Way', True), ('safe_mode_enabled', 'SafeModeEnabled', True),
                  ('need_gtk_2_way', 'NeedGtk2Way', True), ('is_assoc', 'IsAssoc', True)]
    legacy = [0x8c, 0x12, 0x98, 0x24, 0xb0, 0x48, 0x60, 0x6c]
    out = [
        ('vdev start he80', vdev_start(0, 0, he80, fields, list(b'home-network'))),
        ('vdev start he160 crypto off', vdev_start(0, 1, he160, ap, list(b'x' * 32))),
        ('vdev start vht80+80', vdev_start(0, 0, vht8080, fields, [])),
        ('vdev restart', vdev_start(1, 0, g, ap, list(b'ignored'))),
        ('vdev up', ('{ %s TRACE("r%%d ", ath11k_wmi_vdev_up(&ar, 0, 7, bssid, NULL, 0, 0)); }' % BSSID,
                     BSSID_PASCAL +
                     "  Say('r' + IntToStr(Ath11kWmiVdevUp(Wmi, 0, 0, 7, Address, nil, 0, 0)) + ' ');\n")),
        ('vdev up mbssid', ('{ %s static u8 tx[6] = { 0x02, 0, 0, 0xaa, 0xbb, 0xc0 }; '
                            'TRACE("r%%d ", ath11k_wmi_vdev_up(&ar, 1, 0, bssid, tx, 2, 4)); }' % BSSID,
                            BSSID_PASCAL +
                            '  Frame[0] := $02; Frame[1] := 0; Frame[2] := 0; Frame[3] := $AA; Frame[4] := $BB; '
                            'Frame[5] := $C0;\n'
                            "  Say('r' + IntToStr(Ath11kWmiVdevUp(Wmi, 0, 1, 0, Address, @Frame[0], 2, 4)) + ' ');\n")),
        ('vdev down', simple('ath11k_wmi_vdev_down(&ar, 1)', 'Ath11kWmiVdevDown(Wmi, 0, 1)')),
        ('vdev stop', simple('ath11k_wmi_vdev_stop(&ar, 2)', 'Ath11kWmiVdevStop(Wmi, 0, 2)')),
        ('peer create', ('{ %s struct peer_create_params p = { .peer_addr = bssid, .peer_type = WMI_PEER_TYPE_DEFAULT, '
                         '.vdev_id = 1 }; TRACE("r%%d ", ath11k_wmi_send_peer_create_cmd(&ar, &p)); }' % BSSID,
                         BSSID_PASCAL + "  Say('r' + IntToStr(Ath11kWmiPeerCreate(Wmi, 0, Address, WmiPeerTypeDefault, "
                         "1)) + ' ');\n")),
        ('peer delete', ('{ %s TRACE("r%%d ", ath11k_wmi_send_peer_delete_cmd(&ar, bssid, 1)); }' % BSSID,
                         BSSID_PASCAL + "  Say('r' + IntToStr(Ath11kWmiPeerDelete(Wmi, 0, Address, 1)) + ' ');\n")),
        ('peer set param', ('{ %s TRACE("r%%d ", ath11k_wmi_set_peer_param(&ar, bssid, 0, WMI_PEER_AUTHORIZE, 1)); }'
                            % BSSID, BSSID_PASCAL + "  Say('r' + IntToStr(Ath11kWmiPeerSetParam(Wmi, 0, Address, 0, "
                            "WmiPeerAuthorize, 1)) + ' ');\n")),
        ('peer flush', ('{ %s u8 a[6]; struct peer_flush_params p = { .peer_tid_bitmap = 0xff, .vdev_id = 3 }; '
                        'memcpy(a, bssid, 6); TRACE("r%%d ", ath11k_wmi_send_peer_flush_tids_cmd(&ar, a, &p)); }'
                        % BSSID, BSSID_PASCAL + "  Say('r' + IntToStr(Ath11kWmiPeerFlushTids(Wmi, 0, Address, $FF, 3)) "
                        "+ ' ');\n")),
        ('reorder queue', ('{ %s TRACE("r%%d ", ath11k_wmi_peer_rx_reorder_queue_setup(&ar, 0, bssid, '
                           '0x123456780ULL, 6, 1, 64)); }' % BSSID,
                           BSSID_PASCAL + "  Say('r' + IntToStr(Ath11kWmiPeerReorderQueueSetup(Wmi, 0, 0, Address, "
                           "QWord($123456780), 6, 1, 64)) + ' ');\n")),
        ('peer assoc he', peer_assoc(0, assoc_he, legacy, list(range(16)), [(0xfffa, 0xfffa), (0xffaa, 0xff00)])),
        ('peer assoc he crypto off', peer_assoc(1, assoc_he, legacy[:5], list(range(7)), [(1, 2)])),
        ('peer assoc open', peer_assoc(0, assoc_open, legacy[:3], [], [])),
        ('install key ccmp', install_key([('vdev_id', 'VdevId', 0), ('key_idx', 'KeyIndex', 0),
                                          ('key_flags', 'KeyFlags', 1), ('key_cipher', 'KeyCipher', 4)],
                                         list(range(0x40, 0x50)), 0)),
        ('install key gcmp-256 group', install_key([('vdev_id', 'VdevId', 0), ('key_idx', 'KeyIndex', 2),
                                                    ('key_flags', 'KeyFlags', 2), ('key_cipher', 'KeyCipher', 10)],
                                                   list(range(0x80, 0xa0)), 0x0000112233445566)),
        ('install key tkip', install_key([('vdev_id', 'VdevId', 1), ('key_idx', 'KeyIndex', 1),
                                          ('key_flags', 'KeyFlags', 2), ('key_cipher', 'KeyCipher', 3),
                                          ('key_txmic_len', 'TransmitMicLength', 8),
                                          ('key_rxmic_len', 'ReceiveMicLength', 8)],
                                         list(range(1, 33)), 0x7)),
        ('install key odd', install_key([('vdev_id', 'VdevId', 0), ('key_idx', 'KeyIndex', 3),
                                         ('key_flags', 'KeyFlags', 0), ('key_cipher', 'KeyCipher', 1)],
                                        list(range(9, 22)), 0)),
        ('mgmt auth', mgmt_send(0, 5, [0xb0, 0, 0x3a, 1] + [0x02, 0, 0, 0xaa, 0xbb, 0xcc] * 3 + [0x10, 0] +
                                [0, 0, 1, 0, 0, 0], 0x7fe01234, False, False)),
        ('mgmt assoc long', mgmt_send(0, 0x10003, [0x00, 0, 0, 0] + list(range(150)), 0x87654321, True, False)),
        ('mgmt off channel', mgmt_send(1, 7, [0xd0, 0, 0, 0] + list(range(60)), 0x1000, False, True)),
        ('ps mode', simple('ath11k_wmi_pdev_set_ps_mode(&ar, 0, WMI_STA_PS_MODE_ENABLED)',
                           'Ath11kWmiSetPowerSaveMode(Wmi, 0, 0, WmiStaPsModeEnabled)')),
        ('wmm', wmm(0, 0, [(0, 3, 15, 1023, 0, 0), (0, 7, 15, 1023, 0, 0), (0, 2, 7, 15, 94, 0),
                           (1, 2, 3, 7, 47, 1)])),
        ('wmm mu edca', wmm(1, 1, [(0, 8, 9, 10, 255, 0), (0, 15, 9, 10, 255, 0), (0, 5, 5, 7, 255, 0),
                                   (0, 5, 5, 5, 255, 0)])),
        ('keepalive null', keepalive(0, 1, 1, 30)),
        ('keepalive arp', keepalive(1, 1, 2, 60)),
        ('keepalive gratuitous', keepalive(2, 0, 4, 0)),
    ]
    return out


def commands():
    two_g = [(2412 + 5 * i, 0, 0, 1, 2412 + 5 * i, 40, 40, 0, 0) for i in range(11)]
    five_g = [(5180, 0, 0, 0, 5180, 46, 46, 0, 0), (5260, 1, 1, 0, 5260, 46, 46, 6, 0),
              (5745, 1, 0, 0, 5745, -2, -4, 0, 0), (5955, 1, 0, 0, 5955, 24, 24, 0, 1)]
    many = [(5000 + i * 5, i & 1, i % 3 == 0, i % 24, 5000 + i * 5, i - 20, i, i & 7, i % 4 == 1)
            for i in range(80)]
    out = [
        ('pdev pmf qos', simple('ath11k_wmi_pdev_set_param(&ar, WMI_PDEV_PARAM_PMF_QOS, 1, 0)',
                                'Ath11kWmiPdevSetParam(Wmi, 0, WmiPdevParamPmfQos, 1, 0)')),
        ('pdev dynamic bw', simple('ath11k_wmi_pdev_set_param(&ar, WMI_PDEV_PARAM_DYNAMIC_BW, 1, 1)',
                                   'Ath11kWmiPdevSetParam(Wmi, 0, WmiPdevParamDynamicBw, 1, 1)')),
        ('vdev set param', simple('ath11k_wmi_vdev_set_param_cmd(&ar, 0, WMI_VDEV_PARAM_TX_ENCAP_TYPE, 1)',
                                  'Ath11kWmiVdevSetParam(Wmi, 0, 0, WmiVdevParamTxEncapType, 1)')),
        ('vdev create', ('{ static u8 a[6] = { 0x00, 0x03, 0x7f, 0x12, 0x34, 0x56 }; struct vdev_create_params p = { 0 }; '
                         'p.if_id = 0; p.type = WMI_VDEV_TYPE_STA; p.subtype = 0; p.pdev_id = 0; '
                         'p.chains[NL80211_BAND_2GHZ].tx = 2; p.chains[NL80211_BAND_2GHZ].rx = 2; '
                         'p.chains[NL80211_BAND_5GHZ].tx = 2; p.chains[NL80211_BAND_5GHZ].rx = 1; '
                         'TRACE("r%d ", ath11k_wmi_vdev_create(&ar, a, &p)); }',
                         "  Address[0] := $00; Address[1] := $03; Address[2] := $7F; Address[3] := $12; "
                         "Address[4] := $34; Address[5] := $56;\n"
                         "  Say('r' + IntToStr(Ath11kWmiVdevCreate(Wmi, 0, Address, 0, WmiVdevTypeSta, 0, 0, 0, 0, "
                         "2, 2, 2, 1)) + ' ');\n")),
        ('vdev delete', simple('ath11k_wmi_vdev_delete(&ar, 3)', 'Ath11kWmiVdevDelete(Wmi, 0, 3)')),
        ('probe oui', ('{ static u8 a[6] = { 0x00, 0x03, 0x7f, 0x12, 0x34, 0x56 }; '
                       'TRACE("r%d ", ath11k_wmi_scan_prob_req_oui(&ar, a)); }',
                       "  Say('r' + IntToStr(Ath11kWmiScanProbeRequestOui(Wmi, 0, Address)) + ' ');\n")),
        ('dfs offload', simple('ath11k_wmi_send_dfs_phyerr_offload_enable_cmd(&ar, 0)',
                               'Ath11kWmiDfsPhyErrorOffloadEnable(Wmi, 0, 0)')),
        ('lro', ('{ int i; for (i = 0; i < 16; i++) seeds[i] = 0x1234567 * (i + 1); '
                 'TRACE("r%d ", ath11k_wmi_pdev_lro_cfg(&ar, 0)); }',
                 '  for Index := 0 to 15 do\n    Seeds[Index] := LongWord(QWord($1234567) * QWord(Index + 1));\n'
                 "  Say('r' + IntToStr(Ath11kWmiPdevLroConfig(Wmi, 0, 0, @Seeds[0], @Seeds[0])) + "
                 "' ');\n")),
        ('chan list 2 GHz', chan_list(0, two_g)),
        ('chan list 5 and 6 GHz', chan_list(1, five_g)),
        ('chan list split', chan_list(0, many)),
        ('scan active', hw_scan(0, 1, 0, [2412, 2437, 2462, 5180], [0, 0, 0, 0], [''],
                                [0x01, 0x04, 0x02, 0x04, 0x0b, 0x16, 0x2d, 0x1a, 0xef, 0x01], 0, 0)),
        ('scan passive', hw_scan(1, 0, 1, [5180, 5200, 5955], [0, 0, 1], [], [], 0, 0)),
        ('scan ssids', hw_scan(0, 1, 0, [2412, 5745], [0, 0], ['home', 'office-net'], [0xdd, 0x01, 0x02], 1, 40)),
        ('scan stop', simple('ath11k_wmi_send_scan_stop_cmd(&ar, &(struct scan_cancel_param){ .req_type = '
                             'WLAN_SCAN_CANCEL_SINGLE, .scan_id = ATH11K_SCAN_ID, .pdev_id = 0 })',
                             'Ath11kWmiStopScan(Wmi, 0, 0, 0, 0, Ath11kScanId, WlanScanCancelSingle)')),
        ('scan stop vdev', simple('ath11k_wmi_send_scan_stop_cmd(&ar, &(struct scan_cancel_param){ .requester = 7, '
                                  '.req_type = WLAN_SCAN_CANCEL_VDEV_ALL, .scan_id = 9, .vdev_id = 2, .pdev_id = 1 })',
                                  'Ath11kWmiStopScan(Wmi, 0, 7, 2, 1, 9, WlanScanCancelVdevAll)')),
        ('sta ps', simple('ath11k_wmi_set_sta_ps_param(&ar, 0, WMI_STA_PS_PARAM_RX_WAKE_POLICY, '
                          'WMI_STA_PS_RX_WAKE_POLICY_WAKE)',
                          'Ath11kWmiSetStationPowerSaveParam(Wmi, 0, 0, WmiStaPsParamRxWakePolicy, '
                          'WmiStaPsRxWakePolicyWake)')),
        ('country', ('{ struct wmi_set_current_country_params p = { .alpha2 = "DE" }; '
                     'TRACE("r%d ", ath11k_wmi_send_set_current_country_cmd(&ar, &p)); }',
                     "  Say('r' + IntToStr(Ath11kWmiSetCurrentCountry(Wmi, 0, 0, 'D', 'E')) + ' ');\n")),
    ]
    return out + station_commands()


# Services the scenario's firmware announces (bits of svc_map): per-channel
# scan configuration and the passive scan start time enhancement, then none.
SERVICE_SETS = [('services', ['WMI_TLV_SERVICE_SCAN_CONFIG_PER_CHANNEL',
                              'WMI_TLV_SERVICE_PASSIVE_SCAN_START_TIME_ENHANCE']), ('none', [])]


def command_trace(generator, linux):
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
    program.add(None, re.search(r'^enum wme_ac \{.*?^\};', core_h, re.M | re.S).group(0))
    program.add(None, qualcomm_wmi_trace.BASE_STRUCT)
    program.add(None, COMMAND_BASE)
    wmi_c = generator.strip_comments(open(os.path.join(base, 'wmi.c')).read())
    for name in COMMAND_FUNCTIONS:
        text = qualcomm_wmi_trace.function_text(wmi_c, name)
        program.add(None, text.replace('static inline void', 'static void'))
    entries = commands()
    main = ['int main(void) {', 'static struct ath11k_base abv; struct ath11k_base *ab = &abv; struct ath11k ar;']
    for index, (name, services) in enumerate(SERVICE_SETS):
        main.append('memset(&abv, 0, sizeof(abv)); memset(&ar, 0, sizeof(ar)); ab->wmi_ab.ab = ab; '
                    'ab->wmi_ab.wmi[0].wmi_ab = &ab->wmi_ab; ab->wmi_ab.wmi[0].eid = 1; '
                    'ab->wmi_ab.max_msg_len[0] = 1488; ar.ab = ab; ar.wmi = &ab->wmi_ab.wmi[0]; '
                    'ar.pdev = &ab->pdevs[0]; ab->pdevs[0].pdev_id = 0;')
        for service in services:
            main.append('set_bit(%s, ab->wmi_ab.svc_map);' % service)
        for label, (c, _) in entries:
            main.append('trace_at = 0; trace[0] = 0; %s printf("CMD %d %%s\\n", trace);' % (c, index))
    main.append('return 0; }')
    program.add(None, '\n'.join(main))
    with tempfile.TemporaryDirectory() as scratch:
        binary = generator.compile_until_clean(program, scratch)
        output = subprocess.run([binary], check=True, capture_output=True, text=True).stdout.splitlines()
    traces = {}
    for line in output:
        if line.startswith('CMD '):
            _, index, trace = line.split(' ', 2)
            traces.setdefault(int(index), []).append(trace)
    camel = generator.camel

    def chunks(text):
        parts = [text[i:i + 100] for i in range(0, len(text), 100)] or ['']
        return "'%s'" % "' +\n      '".join(parts)

    out = ['{ Generated by tools/WirelessTest/make-qualcomm-wlan.py (qualcomm_wmi_command_trace.py): the',
           '  commands of Linux 7.3.7\'s ath11k wmi.c compiled on the host, each with the bytes',
           '  ath11k_htc_send got (e<endpoint>:<WMI header and TLVs>), and the QualcommWireless.WmiCommands',
           '  call with the same arguments. Do not edit. }', '',
           'procedure RunWmiCommandTrace(var Wmi: TAth11kWmi; ServiceSet: Integer; const SetName: string);',
           'var', '  Request: TAth11kScanRequest;', '  Channels: array[0..95] of TAth11kChannelParameter;',
           '  Address: array[0..5] of Byte;', '  Seeds: array[0..15] of LongWord;', '  Timeout: LongWord;',
           '  Start: TAth11kVdevStartArgument;', '  Assoc: TPeerAssocParams;', '  Key: TAth11kInstallKeyArgument;',
           '  Frame: array[0..255] of Byte;', '  Wmm: TWmiWmmParamsAllArg;', '  Keepalive: TWmiStaKeepaliveArg;',
           '  Index: Integer;', 'begin', '  Index := 0;', '  FillChar(Address, SizeOf(Address), 0);',
           '  FillChar(Seeds, SizeOf(Seeds), 0);']
    for set_index, (set_name, services) in enumerate(SERVICE_SETS):
        out.append('  if ServiceSet = %d then' % set_index)
        out.append('  begin')
        for service in services:
            out.append('    Wmi.ServiceMap[%s div 32] := Wmi.ServiceMap[%s div 32] or (LongWord(1) shl (%s mod 32));'
                       % (camel(service), camel(service), camel(service)))
        out.append('  end;')
        for (label, (_, pascal)), trace in zip(entries, traces[set_index]):
            out.append("  if ServiceSet = %d then" % set_index)
            out.append('  begin')
            out.append('  WmiTrace := \'\';')
            out.append(pascal.rstrip('\n'))
            out.append("  CompareCommand(SetName + ': %s', %s);" % (label, chunks(trace)))
            out.append('  end;')
    out.append('end;')
    generator.write(os.path.join(generator.HERE, 'WirelessTest.QualcommWmiCommands.inc'), out)
