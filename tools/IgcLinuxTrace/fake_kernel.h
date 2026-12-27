/* What Linux's igc_mac.c, igc_phy.c, igc_nvm.c, igc_i225.c and
   igc_base.c need of the kernel, for the trace harness (harness.c):
   plain C types, readl and writel on the harness's model of the
   I225/I226, the waits the harness logs. */
#ifndef FAKE_KERNEL_H
#define FAKE_KERNEL_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <errno.h>

typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64;
typedef uint16_t __le16; typedef uint32_t __le32; typedef uint64_t __le64;
typedef u64 dma_addr_t;

#define __iomem
#define unlikely(x) (x)
#define likely(x) (x)
#define fallthrough __attribute__((fallthrough))
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define __bf_shf(x) (__builtin_ffsll(x) - 1)
#define FIELD_PREP(mask, val) (((typeof(mask))(val) << __bf_shf(mask)) & (mask))
#define FIELD_GET(mask, reg) ((typeof(mask))(((reg) & (mask)) >> __bf_shf(mask)))
#define READ_ONCE(x) (x)
#define ETH_ALEN 6
#define ETH_HLEN 14
#define ETH_FCS_LEN 4
#define VLAN_HLEN 4
#define ETH_FRAME_LEN 1514
#define ETH_ZLEN 60
#define ETH_P_8021Q 0x8100
#define WARN_ON(x) (x)

struct net_device;
struct pci_dev;
#define netdev_dbg(dev, ...) do { (void)(dev); } while (0)
#define pr_debug(...) do {} while (0)

/* The harness's model and its log. */
u32 model_readl(u32 offset);
void model_writel(u32 value, u32 offset);
void model_wait(const char *kind, unsigned long minimum, unsigned long maximum);
extern u8 model_space[];
#define readl(address) model_readl((u32)((const u8 *)(address) - model_space))
#define writel(value, address) model_writel((value), (u32)((const u8 *)(address) - model_space))
#define udelay(x) model_wait("udelay", (x), 0)
#define mdelay(x) model_wait("mdelay", (x), 0)
#define msleep(x) model_wait("msleep", (x), 0)
#define usleep_range(a, b) model_wait("usleep_range", (a), (b))

static inline bool is_valid_ether_addr(const u8 *a)
{
	return !(a[0] & 1) && (a[0] | a[1] | a[2] | a[3] | a[4] | a[5]);
}
#endif
