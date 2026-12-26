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
                     'ath11k_wmi_set_sta_ps_param', 'ath11k_wmi_send_set_current_country_cmd']

COMMAND_BASE = r"""
struct ath11k {
	struct ath11k_base *ab;
	struct ath11k_pdev_wmi *wmi;
	struct ath11k_pdev *pdev;
	u8 pdev_idx;
	int state_11d;
	u8 mac_addr[6];
};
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
    return out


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
