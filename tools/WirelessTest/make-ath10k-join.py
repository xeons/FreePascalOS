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

"""
Writes tools/WirelessTest/WirelessTest.AtherosJoinLinux.inc: what Linux
7.3.7's ath10k sends for a station's WPA2 keys and data frames, from its
own functions compiled on the host. The host test
(WirelessTest.AtherosJoin) gives the port's functions the same input and
compares every byte.

  - Keys: mac.c's ath10k_set_key (with ath10k_install_key, ath10k_send_key
    and ath10k_set_key_h_def_keyidx) for the pairwise key (sta set: the
    access point's address, WMI_KEY_PAIRWISE, then the peer's authorize
    parameter), the group key (sta NULL on a station: the BSSID,
    WMI_KEY_GROUP), a TKIP pairwise key and the pairwise key's DISABLE_KEY,
    each through wmi-tlv.c's ath10k_wmi_tlv_op_gen_vdev_install_key with
    wmi.c's wmi_tlv_key_cipher_suites and wmi-tlv.c's
    wmi_tlv_peer_param_map: the WMI command's bytes and every
    peer_set_param and vdev_set_param ath10k_set_key makes.
  - Data: mac.c's ath10k_mac_tx_h_fill_cb and ath10k_tx_h_nwifi, then
    htt_tx.c's ath10k_htt_tx_32 (with ath10k_htt_tx_get_vdev_id and
    ath10k_htt_tx_get_tid) in native wifi mode, the prefetch length of
    htt.c's ath10k_htt_init: the frame as the firmware gets it and the
    40-byte ath10k_htt_txbuf_32, for a protected QoS data frame, an EAPOL
    frame sent before the pairwise key and a protected non-QoS frame.

    make-ath10k-join.py [LINUX_DIRECTORY [LINUX_TARBALL]]

LINUX_DIRECTORY (~/Downloads/sources/linux-ath11k/linux-7.3.7) holds
drivers/net/wireless/ath/ath10k and include/linux/ieee80211.h;
include/net/mac80211.h and include/uapi/linux/nl80211.h are read from
LINUX_TARBALL (~/Downloads/sources/linux-7.3.7.tar.xz). The kernel's
helpers around those functions (locks, DMA mapping, the HIF, the
completion) are stand-ins below; nothing of the functions' own logic is
rewritten, except two textual substitutions in ath10k_htt_tx_32 and
ath10k_htt_tx_get_tid for fields the stand-in sk_buff does not have
(skb->priority, msdu->ip_summed).
"""

import os
import re
import subprocess
import sys
import tarfile
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-ath11k/linux-7.3.7')
TARBALL = os.path.expanduser('~/Downloads/sources/linux-7.3.7.tar.xz')
OUTPUT = os.path.join(HERE, 'WirelessTest.AtherosJoinLinux.inc')
STUBS = os.path.join(HERE, 'ath10k-stubs')


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    return re.sub(r'//[^\n]*', ' ', text)


def braced(text, start):
    """From start to the brace closing the first one (inclusive)."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return text[start:index + 1]
    raise ValueError('unclosed block')


def function(text, name):
    """A function's definition: its return type's line to its closing brace."""
    match = re.search(r'^(?:static\s+)?[\w \*]+\n' + name + r'\s*\(', text, re.M)
    if not match:
        match = re.search(r'^(?:static\s+)?(?:inline\s+)?[\w \*]*?\b' + name + r'\s*\(', text, re.M)
    if not match:
        raise ValueError('no function ' + name)
    return braced(text, match.start())


def declaration(text, pattern):
    match = re.search(pattern, text, re.M)
    if not match:
        raise ValueError('nothing like ' + pattern)
    body = braced(text, match.start())
    return body + ';'


def defines(text, prefixes):
    lines = []
    for match in re.finditer(r'^#define\s+((?:' + '|'.join(prefixes) + r')\w*)\s+([^\n]+)$', text, re.M):
        if '(' in match.group(1):
            continue
        lines.append('#define %s %s' % (match.group(1), match.group(2).strip()))
    return '\n'.join(lines)


def read_tar_members(tarball, names):
    found = {}
    with tarfile.open(tarball, 'r|xz') as archive:
        for member in archive:
            short = member.name.split('/', 1)[-1]
            if short in names:
                found[short] = archive.extractfile(member).read().decode()
                if len(found) == len(names):
                    break
    missing = set(names) - set(found)
    if missing:
        raise ValueError('not in the tarball: ' + ', '.join(sorted(missing)))
    return found


PRELUDE = r'''#include <linux/types.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#define _CORE_H_
#define _HIF_H_
#define _DEBUG_H_
#define _AHB_H_
struct ath10k;
struct ath10k_hif_sg_item;
struct ath10k_ahb { int unused; };
#include "htc.h"
#include "hw.h"
#include "targaddrs.h"
struct ath10k_htt;
struct ath10k {
	void *ce_priv;
	const struct ath10k_hw_regs *regs;
	const struct ath10k_hw_values *hw_values;
	u8 drv_priv[8];
	void *dev;
	const u8 *wmi_key_cipher;
	struct { const struct wmi_peer_param_map *peer_param; const struct wmi_vdev_param_map *vdev_param; } wmi;
	unsigned long dev_flags;
	struct { bool continuous_frag_desc; } hw_params;
	struct { struct { int ul_pipe_id; } endpoint[8]; } htc;
	struct { u32 roc_freq; u32 vdev_id; } scan;
	bool monitor_started;
	u32 monitor_vdev_id;
	int conf_mutex, data_lock, install_key_done;
	struct ath10k_htt *htt_pointer;
};
#include "rx_desc.h"
#include "wmi.h"
#include "wmi-tlv.h"
#include "htt.h"
'''

STANDINS = r'''
/* ---- Stand-ins for the kernel and mac80211 ---- */
#define ATH10K_FLAG_RAW_MODE 7
#define ATH10K_DBG_MAC 0
#define ATH10K_DBG_HTT 0
#define ATH10K_DBG_HTT_DUMP 0
#define ATH10K_DBG_WMI 0
#define ath10k_dbg(...) do { } while (0)
#define ath10k_dbg_dump(...) do { } while (0)
#define ath10k_warn(...) do { } while (0)
#define trace_ath10k_htt_tx(...) do { } while (0)
#define trace_ath10k_tx_hdr(...) do { } while (0)
#define trace_ath10k_tx_payload(...) do { } while (0)
#define lockdep_assert_held(x) do { } while (0)
#define mutex_lock(x) do { } while (0)
#define mutex_unlock(x) do { } while (0)
#define spin_lock_bh(x) do { } while (0)
#define spin_unlock_bh(x) do { } while (0)
#define reinit_completion(x) do { } while (0)
#define wait_for_completion_timeout(x, t) (1)
#define ERR_PTR(e) ((void *)(long)(e))
#define IS_ERR(p) ((unsigned long)(p) > (unsigned long)-4096L)
#define PTR_ERR(p) ((long)(p))
#define EINVAL 22
#define ENOMEM 12
#define ENOSPC 28
#define ETIMEDOUT 110
#define EIO 5
#define DMA_TO_DEVICE 1
#define CHECKSUM_PARTIAL 3
#define dev_kfree_skb_any(s) do { } while (0)
#define dma_unmap_single(...) do { } while (0)
#define SM(v, f) (((v) << f##_LSB) & f##_MASK)
#define MS(v, f) (((v) & f##_MASK) >> f##_LSB)
#define ether_addr_copy(d, s) memcpy((d), (s), 6)

typedef struct { long long counter; } atomic64_t;
struct ieee80211_key_conf {
	atomic64_t tx_pn;
	u32 cipher;
	u8 icv_len;
	u8 iv_len;
	u8 hw_key_idx;
	s8 keyidx;
	u16 flags;
	s8 link_id;
	u8 keylen;
	u8 key[32];
};
struct ieee80211_bss_conf { u8 bssid[6]; };
struct ieee80211_vif { int type; u8 addr[6]; struct ieee80211_bss_conf bss_conf; u8 drv_priv[256]; };
struct ieee80211_sta { u8 addr[6]; bool tdls; u8 drv_priv[256]; };
struct ieee80211_txq { int unused; };
struct ieee80211_hw { void *priv; };
struct ieee80211_tx_info { u32 flags; struct { struct ieee80211_key_conf *hw_key; } control; };

struct ath10k_vif {
	struct ath10k *ar;
	u32 vdev_id;
	int vdev_type;
	bool nohwcrypt;
	int def_wep_key_idx;
	struct ieee80211_key_conf *wep_keys[4];
	struct ieee80211_vif *vif;
	u8 noack[16];
};
struct ath10k_sta { u32 ucast_cipher; u8 noack[16]; };
struct ath10k_peer { struct ieee80211_key_conf *keys[4]; };
struct ath10k_hif_sg_item { u16 transfer_id; void *transfer_context; void *vaddr; u32 paddr; u16 len; };

static struct ath10k_skb_cb the_cb;
static struct ieee80211_tx_info the_info;
static u32 skb_priority;
static int skb_ip_summed;
#define ATH10K_SKB_CB(s) (&the_cb)
#define IEEE80211_SKB_CB(s) (&the_info)

static struct sk_buff wmi_skb;
static u8 wmi_bytes[512];
struct sk_buff *ath10k_wmi_alloc_skb(struct ath10k *ar, u32 len)
{
	memset(wmi_bytes, 0, sizeof(wmi_bytes));
	wmi_skb.data = wmi_bytes;
	wmi_skb.len = len;
	return &wmi_skb;
}
static void *skb_put(struct sk_buff *skb, unsigned int len)
{
	void *tail = skb->data + skb->len;
	skb->len += len;
	return tail;
}
static void *skb_pull(struct sk_buff *skb, unsigned int len)
{
	skb->len -= len;
	skb->data += len;
	return skb->data;
}
static void get_random_bytes(void *p, int n) { memset(p, 0x5A, n); }

static struct ath10k_peer the_peer;
static struct ath10k_peer *ath10k_peer_find(struct ath10k *ar, int vdev_id, const u8 *addr) { return &the_peer; }
static int ath10k_clear_vdev_key(struct ath10k_vif *arvif, struct ieee80211_key_conf *key) { return 0; }
static void ath10k_mac_vif_update_wep_key(struct ath10k_vif *arvif, struct ieee80211_key_conf *key) { }

static void print_bytes(const char *kind, int index, const u8 *data, int len)
{
	int i;
	printf("%s %d %d", kind, index, len);
	for (i = 0; i < len; i++)
		printf(" %d", data[i]);
	printf("\n");
}
static int key_command;
static struct sk_buff *ath10k_wmi_tlv_op_gen_vdev_install_key(struct ath10k *ar,
							       const struct wmi_vdev_install_key_arg *arg);
static int ath10k_wmi_vdev_install_key(struct ath10k *ar, const struct wmi_vdev_install_key_arg *arg)
{
	struct sk_buff *skb = ath10k_wmi_tlv_op_gen_vdev_install_key(ar, arg);
	if (IS_ERR(skb))
		return PTR_ERR(skb);
	print_bytes("install_key", key_command, skb->data, skb->len);
	return 0;
}
static int ath10k_wmi_peer_set_param(struct ath10k *ar, u32 vdev_id, const u8 *addr, u32 id, u32 value)
{
	printf("peer_set_param %d %u %u %u %d %d %d %d %d %d\n", key_command, vdev_id, id, value, addr[0], addr[1],
	       addr[2], addr[3], addr[4], addr[5]);
	return 0;
}
static int ath10k_wmi_vdev_set_param(struct ath10k *ar, u32 vdev_id, u32 id, u32 value)
{
	printf("vdev_set_param %d %u %u %u\n", key_command, vdev_id, id, value);
	return 0;
}

static u32 next_msdu_id = 3;
int ath10k_htt_tx_alloc_msdu_id(struct ath10k_htt *htt, struct sk_buff *skb) { return next_msdu_id; }
void ath10k_htt_tx_free_msdu_id(struct ath10k_htt *htt, u16 id) { }
#define dma_map_single(dev, data, len, dir) ((dma_addr_t)0x23450000)
#define dma_mapping_error(dev, addr) (0)
static bool frm_has_freq;
static bool ath10k_mac_tx_frm_has_freq(struct ath10k *ar) { return frm_has_freq; }
static struct ath10k_hif_sg_item sent_items[2];
static int sent_count;
static int ath10k_hif_tx_sg(struct ath10k *ar, u8 pipe, struct ath10k_hif_sg_item *items, int n)
{
	memcpy(sent_items, items, n * sizeof(*items));
	sent_count = n;
	printf("tx_sg_pipe %d\n", pipe);
	return 0;
}
'''

MAIN = r'''
/* ---- The calls ---- */
static struct ath10k ar_instance;
static struct ath10k_vif *arvif_of(struct ieee80211_vif *vif) { return (struct ath10k_vif *)vif->drv_priv; }

static void setup(struct ieee80211_hw *hw, struct ieee80211_vif *vif)
{
	struct ath10k_vif *arvif = arvif_of(vif);
	ar_instance.wmi_key_cipher = wmi_tlv_key_cipher_suites;
	ar_instance.wmi.peer_param = &wmi_tlv_peer_param_map;
	ar_instance.wmi.vdev_param = &wmi_tlv_vdev_param_map;
	hw->priv = &ar_instance;
	memset(vif, 0, sizeof(*vif));
	vif->type = NL80211_IFTYPE_STATION;
	memcpy(vif->addr, "\x02\x11\x22\x33\x44\x55", 6);
	memcpy(vif->bss_conf.bssid, "\x00\x0c\x43\x26\x60\x00", 6);
	arvif->ar = &ar_instance;
	arvif->vdev_id = 0;
	arvif->vdev_type = WMI_VDEV_TYPE_STA;
	arvif->def_wep_key_idx = -1;
	arvif->vif = vif;
}

static void key(int command, struct ieee80211_hw *hw, struct ieee80211_vif *vif, struct ieee80211_sta *sta,
		enum set_key_cmd cmd, u32 cipher, int index, int length, u8 seed, bool pairwise)
{
	static struct ieee80211_key_conf conf;
	int i, ret;
	memset(&conf, 0, sizeof(conf));
	conf.cipher = cipher;
	conf.keyidx = index;
	conf.keylen = length;
	for (i = 0; i < length; i++)
		conf.key[i] = seed + i;
	if (pairwise)
		conf.flags |= IEEE80211_KEY_FLAG_PAIRWISE;
	key_command = command;
	ret = ath10k_set_key(hw, cmd, vif, sta, &conf);
	printf("set_key %d %d %u\n", command, ret, conf.flags);
}

/* ath10k_mac_op_tx's work up to the HTT for a data frame: fill_cb,
   nwifi, ath10k_htt_tx_32 in native wifi mode. */
static void data(int index, struct ieee80211_vif *vif, struct ieee80211_sta *sta, const u8 *frame, int length,
		 bool hardware_key, u32 priority)
{
	static u8 bytes[2048];
	static struct sk_buff skb;
	static struct ieee80211_key_conf hw_key;
	static struct ath10k_htt_txbuf_32 txbufs[8];
	struct ath10k_htt htt;
	int ret;

	memset(&htt, 0, sizeof(htt));
	/* dma_alloc_coherent's memory: zeroed. */
	memset(txbufs, 0, sizeof(txbufs));
	memcpy(bytes, frame, length);
	skb.data = bytes;
	skb.len = length;
	memset(&the_info, 0, sizeof(the_info));
	memset(&the_cb, 0, sizeof(the_cb));
	the_info.control.hw_key = hardware_key ? &hw_key : NULL;
	skb_priority = priority;
	skb_ip_summed = 0;
	ath10k_mac_tx_h_fill_cb(&ar_instance, vif, NULL, sta, &skb, 0);
	ath10k_tx_h_nwifi(NULL, &skb);
	print_bytes("frame", index, skb.data, skb.len);
	htt.ar = &ar_instance;
	htt.eid = 1;
	ar_instance.htc.endpoint[1].ul_pipe_id = 4;
	PREFETCH_SETUP;
	htt.txbuf.vaddr_txbuff_32 = txbufs;
	htt.txbuf.paddr = 0x30000000;
	ret = ath10k_htt_tx_32(&htt, ATH10K_HW_TXRX_NATIVE_WIFI, &skb);
	printf("htt_tx %d %d %u %u %d\n", index, ret, the_cb.flags, htt.prefetch_len, (int)sizeof(struct ath10k_htt_txbuf_32));
	print_bytes("txbuf", index, (const u8 *)&txbufs[next_msdu_id], sizeof(struct ath10k_htt_txbuf_32));
	printf("sg %d %d %u %d %u %d\n", index, sent_count, sent_items[0].paddr, sent_items[0].len, sent_items[1].paddr,
	       sent_items[1].len);
}

int main(void)
{
	static struct ieee80211_hw hw;
	static struct ieee80211_vif vif;
	static struct ieee80211_sta sta;
	/* A protected QoS data frame to the access point (to DS), TID 0;
	   the EAPOL message 2 as voice traffic (TID 7) before the key;
	   a protected non-QoS data frame. */
	static const u8 qos_data[] = {
		0x88, 0x41, 0x2c, 0x00, 0x00, 0x0c, 0x43, 0x26, 0x60, 0x00, 0x02, 0x11, 0x22, 0x33, 0x44, 0x55,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x30, 0x01, 0x00, 0x00, 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00,
		0x08, 0x00, 0x45, 0x00, 0x01, 0x48, 0x12, 0x34, 0x00, 0x00, 0x40, 0x11, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0x00, 0x44, 0x00, 0x43, 0x01, 0x34, 0x00, 0x00, 0x01, 0x01,
		0x06, 0x00, 0xde, 0xad, 0xbe, 0xef };
	static const u8 eapol[] = {
		0x88, 0x01, 0x2c, 0x00, 0x00, 0x0c, 0x43, 0x26, 0x60, 0x00, 0x02, 0x11, 0x22, 0x33, 0x44, 0x55,
		0x00, 0x0c, 0x43, 0x26, 0x60, 0x00, 0x10, 0x00, 0x07, 0x00, 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00,
		0x88, 0x8e, 0x02, 0x03, 0x00, 0x75, 0x02, 0x01, 0x0a, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x01 };
	static const u8 plain_data[] = {
		0x08, 0x41, 0x2c, 0x00, 0x00, 0x0c, 0x43, 0x26, 0x60, 0x00, 0x02, 0x11, 0x22, 0x33, 0x44, 0x55,
		0x00, 0x0c, 0x43, 0x26, 0x60, 0x01, 0x40, 0x00, 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x08, 0x06,
		0x00, 0x01, 0x08, 0x00, 0x06, 0x04, 0x00, 0x01 };

	setup(&hw, &vif);
	memcpy(sta.addr, vif.bss_conf.bssid, 6);
	printf("value WMI_KEY_PAIRWISE %d\n", WMI_KEY_PAIRWISE);
	printf("value WMI_KEY_GROUP %d\n", WMI_KEY_GROUP);
	printf("value peer_authorize %u\n", wmi_tlv_peer_param_map.authorize);
	printf("value key_flag_generate_iv_mgmt %u\n", (unsigned)IEEE80211_KEY_FLAG_GENERATE_IV_MGMT);
	/* wpa_supplicant's order: the PTK after message 4, then the GTK. */
	key(0, &hw, &vif, &sta, SET_KEY, WLAN_CIPHER_SUITE_CCMP, 0, 16, 0x10, true);
	key(1, &hw, &vif, NULL, SET_KEY, WLAN_CIPHER_SUITE_CCMP, 1, 16, 0x40, false);
	key(2, &hw, &vif, &sta, SET_KEY, WLAN_CIPHER_SUITE_TKIP, 0, 32, 0x70, true);
	key(3, &hw, &vif, &sta, DISABLE_KEY, WLAN_CIPHER_SUITE_CCMP, 0, 16, 0x10, true);
	key(4, &hw, &vif, NULL, SET_KEY, WLAN_CIPHER_SUITE_CCMP, 2, 16, 0xA0, false);
	frm_has_freq = true;
	data(0, &vif, &sta, qos_data, sizeof(qos_data), true, 0);
	data(1, &vif, &sta, eapol, sizeof(eapol), false, 7);
	data(2, &vif, &sta, plain_data, sizeof(plain_data), true, 0);
	frm_has_freq = false;
	data(3, &vif, &sta, qos_data, sizeof(qos_data), true, 0);
	return 0;
}
'''


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    tarball = sys.argv[2] if len(sys.argv) > 2 else TARBALL
    ath10k = os.path.join(linux, 'drivers/net/wireless/ath/ath10k')

    def source(name):
        with open(os.path.join(ath10k, name)) as handle:
            return strip_comments(handle.read())

    mac = source('mac.c')
    wmi_tlv = source('wmi-tlv.c')
    wmi = source('wmi.c')
    htt_tx = source('htt_tx.c')
    htt = source('htt.c')
    core_h = source('core.h')
    with open(os.path.join(linux, 'include/linux/ieee80211.h')) as handle:
        ieee80211 = strip_comments(handle.read())
    headers = read_tar_members(tarball, ['include/net/mac80211.h', 'include/uapi/linux/nl80211.h'])
    mac80211 = strip_comments(headers['include/net/mac80211.h'])
    nl80211 = strip_comments(headers['include/uapi/linux/nl80211.h'])

    parts = [PRELUDE]
    # include/linux/ieee80211.h: the frame control macros, the header
    # structures and the inline tests the functions use.
    parts.append(defines(ieee80211, ['IEEE80211_FCTL_', 'IEEE80211_FTYPE_', 'IEEE80211_STYPE_',
                                     'IEEE80211_QOS_CTL_', 'IEEE80211_CCMP_', 'WLAN_OUI_', 'IEEE80211_SCTL_']))
    parts.append('#define SUITE(oui, id) (((oui) << 8) | (id))')
    parts.append(defines(ieee80211, ['WLAN_CIPHER_SUITE_']))
    # struct ieee80211_hdr is the stand-ins' (the same fields, without the
    # struct_group).
    for name in ['ieee80211_qos_hdr', 'ieee80211_qos_hdr_4addr']:
        parts.append(declaration(ieee80211, r'^struct ' + name + r'\s*\{'))
    for name in ['ieee80211_has_tods', 'ieee80211_has_fromds', 'ieee80211_has_a4', 'ieee80211_has_protected',
                 'ieee80211_has_order', 'ieee80211_is_mgmt', 'ieee80211_is_data', 'ieee80211_is_data_qos',
                 'ieee80211_is_data_present', 'ieee80211_is_disassoc', 'ieee80211_is_deauth', 'ieee80211_is_action',
                 'ieee80211_is_nullfunc', 'ieee80211_is_qos_nullfunc', 'ieee80211_get_qos_ctl']:
        parts.append(function(ieee80211, name))
    # mac80211.h's and nl80211.h's enums.
    parts.append(declaration(mac80211, r'^enum ieee80211_key_flags\s*\{'))
    parts.append(declaration(mac80211, r'^enum set_key_cmd\s*\{'))
    parts.append(declaration(mac80211, r'^enum mac80211_tx_info_flags\s*\{'))
    parts.append(declaration(nl80211, r'^enum nl80211_iftype\s*\{'))
    # core.h's skb control block and its flags.
    parts.append(declaration(core_h, r'^enum ath10k_skb_flags\s*\{'))
    parts.append('struct ath10k_skb_cb { dma_addr_t paddr; u8 flags; u8 eid; u16 msdu_id; u16 airtime_est; '
                 'struct ieee80211_vif *vif; struct ieee80211_txq *txq; u32 ucast_cipher; } __packed;')
    match = re.search(r'^struct ath10k_skb_cb\s*\{', core_h, re.M)
    fields = re.findall(r'\b(\w+);', braced(core_h, match.start()))
    if fields != ['paddr', 'flags', 'eid', 'msdu_id', 'airtime_est', 'vif', 'txq', 'ucast_cipher']:
        raise ValueError('core.h\'s ath10k_skb_cb changed: ' + ', '.join(fields))
    parts.append(STANDINS)
    # wmi.c's and wmi-tlv.c's tables.
    parts.append(declaration(wmi, r'^static const u8 wmi_tlv_key_cipher_suites\[\]\s*=\s*\{'))
    parts.append(declaration(wmi_tlv, r'^static struct wmi_peer_param_map wmi_tlv_peer_param_map\s*=\s*\{'))
    parts.append(declaration(wmi_tlv, r'^static struct wmi_vdev_param_map wmi_tlv_vdev_param_map\s*=\s*\{'))
    parts.append(function(wmi_tlv, 'ath10k_wmi_tlv_op_gen_vdev_install_key'))
    for name in ['ath10k_send_key', 'ath10k_install_key', 'ath10k_set_key_h_def_keyidx', 'ath10k_set_key',
                 'ath10k_tx_h_use_hwcrypto', 'ath10k_mac_tx_h_fill_cb', 'ath10k_tx_h_nwifi']:
        parts.append(function(mac, name))
    get_tid = function(htt_tx, 'ath10k_htt_tx_get_tid').replace('skb->priority', 'skb_priority')
    tx_32 = function(htt_tx, 'ath10k_htt_tx_32').replace('msdu->ip_summed', 'skb_ip_summed')
    parts += [function(htt_tx, 'ath10k_htt_tx_get_vdev_id'), get_tid, tx_32]
    # htt.c's ath10k_htt_init: the prefetch length.
    match = re.search(r'htt->prefetch_len\s*=([^;]*);', htt)
    parts.append(MAIN.replace('PREFETCH_SETUP', 'htt.prefetch_len = ' + match.group(1).strip()))

    with tempfile.TemporaryDirectory() as work:
        program = os.path.join(work, 'join.c')
        with open(program, 'w') as handle:
            handle.write('\n'.join(parts))
        binary = os.path.join(work, 'join')
        result = subprocess.run(['cc', '-std=gnu11', '-w', '-I', STUBS, '-I', ath10k, '-o', binary, program],
                                capture_output=True, text=True)
        if result.returncode != 0:
            sys.stderr.write(result.stderr[:6000])
            raise SystemExit('make-ath10k-join: the C program did not compile')
        output = subprocess.run([binary], capture_output=True, text=True, check=True).stdout

    values = []
    keys = {}
    peer = {}
    vdev = {}
    set_key = {}
    frames = {}
    htt_tx_lines = {}
    txbufs = {}
    sgs = {}
    pipe = None
    for line in output.splitlines():
        words = line.split()
        if words[0] == 'value':
            values.append((words[1], int(words[2])))
        elif words[0] == 'install_key':
            keys[int(words[1])] = [int(x) for x in words[3:]]
        elif words[0] == 'peer_set_param':
            peer[int(words[1])] = [int(x) for x in words[2:]]
        elif words[0] == 'vdev_set_param':
            vdev[int(words[1])] = [int(x) for x in words[2:]]
        elif words[0] == 'set_key':
            set_key[int(words[1])] = [int(x) for x in words[2:]]
        elif words[0] == 'frame':
            frames[int(words[1])] = [int(x) for x in words[3:]]
        elif words[0] == 'txbuf':
            txbufs[int(words[1])] = [int(x) for x in words[3:]]
        elif words[0] == 'htt_tx':
            htt_tx_lines[int(words[1])] = [int(x) for x in words[2:]]
        elif words[0] == 'sg':
            sgs[int(words[1])] = [int(x) for x in words[2:]]
        elif words[0] == 'tx_sg_pipe':
            pipe = int(words[1])

    def byte_array(name, data):
        rows = []
        for start in range(0, len(data), 16):
            rows.append('    ' + ', '.join('$%02X' % b for b in data[start:start + 16]))
        return ['  %s: array[0..%d] of Byte = (' % (name, len(data) - 1), ',\n'.join(rows) + ');']

    lines = ['{ Generated by tools/WirelessTest/make-ath10k-join.py from Linux 7.3.7\'s ath10k',
             '  (mac.c\'s ath10k_set_key, ath10k_mac_tx_h_fill_cb and ath10k_tx_h_nwifi, wmi-tlv.c\'s',
             '  ath10k_wmi_tlv_op_gen_vdev_install_key, htt_tx.c\'s ath10k_htt_tx_32) compiled on the',
             '  host: the bytes Linux sends for a station\'s keys and data frames. Do not edit; run',
             '  the script again. }', 'const']
    for name, value in values:
        lines.append('  AthJoin_%s = %d;' % (name, value))
    lines.append('  AthJoin_htt_pipe = %d;' % pipe)
    for index in sorted(set_key):
        lines.append('  AthJoin_set_key_%d_result = %d;' % (index, set_key[index][0]))
        lines.append('  AthJoin_set_key_%d_flags = %d;' % (index, set_key[index][1]))
        lines.append('  AthJoin_set_key_%d_peer_set_param = %d;' % (index, int(index in peer)))
        lines.append('  AthJoin_set_key_%d_vdev_set_param = %d;' % (index, int(index in vdev)))
        if index in peer:
            vdev_id, param, value = peer[index][:3]
            lines.append('  AthJoin_set_key_%d_peer_param_vdev = %d;' % (index, vdev_id))
            lines.append('  AthJoin_set_key_%d_peer_param_id = %d;' % (index, param))
            lines.append('  AthJoin_set_key_%d_peer_param_value = %d;' % (index, value))
            lines += byte_array('AthJoin_set_key_%d_peer_param_address' % index, peer[index][3:])
        if index in keys:
            lines += byte_array('AthJoin_install_key_%d' % index, keys[index])
    for index in sorted(frames):
        ret, flags, prefetch, size = htt_tx_lines[index]
        lines.append('  AthJoin_data_%d_result = %d;' % (index, ret))
        lines.append('  AthJoin_data_%d_cb_flags = %d;' % (index, flags))
        lines.append('  AthJoin_data_%d_prefetch_len = %d;' % (index, prefetch))
        if index == 0:
            lines.append('  AthJoin_txbuf_size = %d;' % size)
        count, paddr0, len0, paddr1, len1 = sgs[index]
        lines.append('  AthJoin_data_%d_sg_count = %d;' % (index, count))
        lines.append('  AthJoin_data_%d_sg0_paddr = $%X;' % (index, paddr0))
        lines.append('  AthJoin_data_%d_sg0_len = %d;' % (index, len0))
        lines.append('  AthJoin_data_%d_sg1_paddr = $%X;' % (index, paddr1))
        lines.append('  AthJoin_data_%d_sg1_len = %d;' % (index, len1))
        lines += byte_array('AthJoin_data_%d_frame' % index, frames[index])
        lines += byte_array('AthJoin_data_%d_txbuf' % index, txbufs[index])
    with open(OUTPUT, 'w') as handle:
        handle.write('\n'.join(lines) + '\n')
    print('make-ath10k-join: %d keys, %d frames written to %s' % (len(keys), len(frames), OUTPUT))


main()
