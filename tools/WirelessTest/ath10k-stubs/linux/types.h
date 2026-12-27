/* Stand-ins for the Linux kernel's types and helpers, so that ath10k's
   headers (htc.h, ce.h, bmi.h, htt.h, wmi.h, wmi-tlv.h, hw.h,
   rx_desc.h, targaddrs.h) compile on the host for
   make-ath10k-layouts.py. Only what those headers use; the kernel's
   objects they hold by value are opaque blocks here, as only the wire
   structures are measured. */
#ifndef STUB_LINUX_TYPES_H
#define STUB_LINUX_TYPES_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <limits.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t s8;
typedef int16_t s16;
typedef int32_t s32;
typedef int64_t s64;
typedef uint16_t __le16;
typedef uint32_t __le32;
typedef uint64_t __le64;
typedef uint16_t __be16;
typedef uint32_t __be32;
typedef uint64_t __be64;
typedef uint8_t __u8;
typedef uint16_t __u16;
typedef uint32_t __u32;
typedef uint64_t __u64;
typedef int8_t __s8;
typedef int16_t __s16;
typedef int32_t __s32;
typedef uint64_t dma_addr_t;
typedef int64_t ktime_t;
typedef int atomic_t;
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define __force
#define __bitwise
#define __iomem
#define __rcu
#define __counted_by(x)
#define __counted_by_le(x)
#define __nonstring
#define __always_inline inline
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define GENMASK_ULL(h, l) GENMASK(h, l)
#define BITS_PER_LONG 64
#define BITS_TO_LONGS(n) (((n) + 63) / 64)
#define DECLARE_BITMAP(name, bits) unsigned long name[BITS_TO_LONGS(bits)]
#define DECLARE_HASHTABLE(name, bits) void *name[1 << (bits)]
#define DECLARE_KFIFO_PTR(name, type) void *name
#define static_assert(...)
#define BUILD_BUG_ON(x)
#define BUILD_BUG_ON_ZERO(x) 0
#define WARN_ON(x) (x)
#define WARN_ON_ONCE(x) (x)
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define ALIGN(x, a) (((x) + (a) - 1) & ~((a) - 1))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define ETH_ALEN 6
#define HZ 100
#define IEEE80211_MAX_SSID_LEN 32
#define IEEE80211_NUM_ACS 4
#define IEEE80211_NUM_TIDS 16
#define IEEE80211_CCMP_PN_LEN 6
#define IEEE80211_MAX_DATA_LEN 2304
#define IEEE80211_HT_MCS_MASK_LEN 10
#define IEEE80211_VHT_NSS_MAX 8
#define NL80211_MAX_SUPP_RATES 32
#define WLAN_KEY_LEN_TKIP 32
#define WLAN_KEY_LEN_CCMP 16
#define WLAN_MAX_KEY_LEN 32
#define struct_group(name, ...) union { struct { __VA_ARGS__ }; struct { __VA_ARGS__ } name; }
#define DECLARE_FLEX_ARRAY(type, name) struct { struct { } __empty_##name; type name[]; }
#define FIELD_GET(m, v) (((v) & (m)) / ((m) & -(m)))
#define FIELD_PREP(m, v) (((v) * ((m) & -(m))) & (m))
#define le16_to_cpu(x) (x)
#define le32_to_cpu(x) (x)
#define cpu_to_le16(x) (x)
#define cpu_to_le32(x) (x)
#define __le16_to_cpu(x) (x)
#define __le32_to_cpu(x) (x)
#define __cpu_to_le16(x) (x)
#define __cpu_to_le32(x) (x)
#define likely(x) (x)
#define unlikely(x) (x)
#define offsetofend(t, m) (offsetof(t, m) + sizeof(((t *)0)->m))
#define fallthrough
#define EXPORT_SYMBOL(x)
#define EOPNOTSUPP 95
#define __set_bit(n, a) ((a)[(n) / 64] |= 1UL << ((n) % 64))
#define test_bit(n, a) (((a)[(n) / 64] >> ((n) % 64)) & 1)
#define roundup(x, y) ((((x) + ((y) - 1)) / (y)) * (y))
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define pr_warn(...)
struct opaque_kernel_object { uint64_t words[16]; };
typedef struct opaque_kernel_object spinlock_t;
typedef struct opaque_kernel_object wait_queue_head_t;
typedef struct opaque_kernel_object rwlock_t;
struct sk_buff { u8 *data; unsigned int len; u8 cb[48]; };
struct sk_buff_head { uint64_t words[4]; };
struct list_head { struct list_head *next, *prev; };
struct hlist_head { void *first; };
struct completion { uint64_t words[4]; };
struct mutex { uint64_t words[4]; };
struct timer_list { uint64_t words[8]; };
struct work_struct { uint64_t words[8]; };
struct delayed_work { uint64_t words[16]; };
struct tasklet_struct { uint64_t words[8]; };
struct napi_struct { uint64_t words[64]; };
struct net_device { uint64_t words[8]; };
struct idr { uint64_t words[4]; };
struct dma_pool;
struct device;
struct ieee80211_hdr { __le16 frame_control; __le16 duration_id; u8 addr1[6]; u8 addr2[6]; u8 addr3[6];
	__le16 seq_ctrl; u8 addr4[6]; } __packed __aligned(2);
struct ieee80211_rx_status { uint64_t words[8]; };
struct ieee80211_channel { uint64_t words[8]; };
struct ieee80211_sta;
struct ieee80211_vif;
struct ieee80211_txq;
struct ieee80211_tx_control;
struct ieee80211_hw;
struct ieee80211_sta_vht_cap { uint64_t words[2]; };
struct ieee80211_sta_ht_cap { uint64_t words[4]; };
struct ieee80211_supported_band { uint64_t words[32]; };
struct cfg80211_chan_def { uint64_t words[4]; };
struct ieee80211_key_conf;
struct ieee80211_bss_conf;
struct station_info;
enum nl80211_band { NL80211_BAND_2GHZ, NL80211_BAND_5GHZ, NL80211_BAND_60GHZ, NL80211_BAND_6GHZ,
	NL80211_BAND_S1GHZ, NL80211_BAND_LC, NUM_NL80211_BANDS };
enum nl80211_chan_width { NL80211_CHAN_WIDTH_20_NOHT };
enum nl80211_dfs_regions { NL80211_DFS_UNSET };
#endif
