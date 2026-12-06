/* Stand-ins for the Linux kernel's types, so that iwlwifi's firmware API
   headers (fw/api/*.h) compile on the host for make-iwlwifi-layouts.py.
   Only what those headers use. */
#ifndef STUB_LINUX_TYPES_H
#define STUB_LINUX_TYPES_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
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
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define __force
#define __bitwise
#define __counted_by(x)
#define __nonstring
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define GENMASK_ULL(h, l) GENMASK(h, l)
#define DECLARE_BITMAP(name, bits) unsigned long name[((bits) + 63) / 64]
#define static_assert(...)
#define BUILD_BUG_ON(x)
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define ETH_ALEN 6
#define IEEE80211_MAX_SSID_LEN 32
#define IEEE80211_NUM_ACS 4
#define IEEE80211_NUM_TIDS 16
#define IEEE80211_CCMP_PN_LEN 6
#define IEEE80211_MAX_DATA_LEN 2304
#define WLAN_KEY_LEN_TKIP 32
#define WLAN_KEY_LEN_CCMP 16
#define WLAN_KEY_LEN_GCMP_256 32
#define struct_group(name, ...) union { struct { __VA_ARGS__ }; struct { __VA_ARGS__ } name; }
#define DECLARE_FLEX_ARRAY(type, name) struct { struct { } __empty_##name; type name[]; }
#define IWL_MAX_TID_COUNT 8
#define le32_to_cpu(x) (x)
#define cpu_to_le32(x) (x)
#define u32_encode_bits(v, f) (v)
#define le32_encode_bits(v, f) (v)
#define le32_get_bits(v, f) (v)
#define u32_get_bits(v, f) (v)
struct in_addr { uint32_t s_addr; };
struct in6_addr { uint8_t s6_addr[16]; };
struct ieee80211_hdr { __le16 frame_control; __le16 duration_id; u8 addr1[6]; u8 addr2[6]; u8 addr3[6];
	__le16 seq_ctrl; u8 addr4[6]; } __packed __aligned(2);
struct ieee80211_p2p_noa_desc { u8 count; __le32 duration; __le32 interval; __le32 start_time; } __packed;
#endif
