/* What r8152.c's extracted code needs of the kernel, for the trace
   harness (harness.c): plain C types, the USB control transfer and the
   sleeps the harness logs, the network stack as no-ops. */
#ifndef FAKE_KERNEL_H
#define FAKE_KERNEL_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>

typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64;
typedef uint8_t __u8; typedef uint16_t __u16; typedef uint32_t __u32; typedef uint64_t __u64;
typedef uint16_t __le16; typedef uint32_t __le32; typedef uint64_t __le64;
typedef uint16_t __be16; typedef uint32_t __be32;
typedef unsigned int gfp_t;
typedef u64 netdev_features_t;
typedef int acpi_status;
typedef u32 acpi_object_type;
typedef struct { int counter; } atomic_t;
typedef int spinlock_t;
typedef long long ktime_t;

#define __init
#define __exit
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define __always_inline inline
#define unlikely(x) (x)
#define likely(x) (x)
#define fallthrough __attribute__((fallthrough))
#define BIT(n) (1UL << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define ALIGN(x, a) (((x) + ((a) - 1)) & ~((typeof(x))(a) - 1))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define cpu_to_le16(x) ((u16)(x))
#define cpu_to_le32(x) ((u32)(x))
#define le16_to_cpu(x) ((u16)(x))
#define le32_to_cpu(x) ((u32)(x))
#define __le16_to_cpu(x) ((u16)(x))
#define __le32_to_cpu(x) ((u32)(x))
#define le16_to_cpus(p) do {} while (0)
#define htons(x) __builtin_bswap16(x)
#define ntohs(x) __builtin_bswap16(x)
#define swab16(x) __builtin_bswap16(x)
#define swab32(x) __builtin_bswap32(x)
#define __swab32(x) __builtin_bswap32(x)
#define get_unaligned_le16(p) (((const u8 *)(p))[0] | (((const u8 *)(p))[1] << 8))
#define WARN_ON(x) (x)
#define WARN_ON_ONCE(x) (x)
#define BUILD_BUG_ON(x)
#define static_assert(...)
#define offsetof(t, m) __builtin_offsetof(t, m)
#define struct_size(p, m, n) (sizeof(*(p)) + sizeof((p)->m[0]) * (n))
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define IS_ERR_OR_NULL(p) ((p) == NULL || (unsigned long)(p) > (unsigned long)-4096)
#define IS_ERR(p) ((unsigned long)(p) > (unsigned long)-4096)
#define PTR_ERR(p) ((long)(p))
#define ERR_PTR(e) ((void *)(long)(e))
#define IS_ENABLED(x) 0
#define IS_BUILTIN(x) 0
#define IS_REACHABLE(x) 0
#define USB_STATE_NOTATTACHED 0
#define __cpu_to_le32(x) ((u32)(x))
#define __cpu_to_le16(x) ((u16)(x))
#define EXPORT_SYMBOL_GPL(x)
#define MODULE_FIRMWARE(x)
#define MODULE_DEVICE_TABLE(a, b)
#define MODULE_AUTHOR(x)
#define MODULE_DESCRIPTION(x)
#define MODULE_LICENSE(x)
#define module_init(x)
#define module_exit(x)
#define GFP_KERNEL 0
#define GFP_ATOMIC 0
#define GFP_NOIO 0
#define HZ 1000
#define USB_CTRL_GET_TIMEOUT 5000
#define USB_CTRL_SET_TIMEOUT 5000
#define ETH_ALEN 6
#define ETH_HLEN 14
#define ETH_ZLEN 60
#define ETH_DATA_LEN 1500
#define ETH_FCS_LEN 4
#define ETH_FRAME_LEN 1514
#define VLAN_ETH_FRAME_LEN 1518
#define ETH_MIN_MTU 68
#define VLAN_HLEN 4
#define VLAN_ETH_HLEN 18
#define ETH_P_IP 0x0800
#define ETH_P_IPV6 0x86DD
#define ETH_P_8021Q 0x8100
#define IFF_PROMISC 0x100
#define IFF_ALLMULTI 0x200
#define IFF_MULTICAST 0x1000
#define IFF_UP 0x1
#define NETIF_F_RXCSUM BIT_ULL(0)
#define NETIF_F_HW_VLAN_CTAG_RX BIT_ULL(1)
#define NETIF_F_HW_VLAN_CTAG_TX BIT_ULL(2)
#define NETIF_F_SG BIT_ULL(3)
#define NETIF_F_TSO BIT_ULL(4)
#define NETIF_F_TSO6 BIT_ULL(5)
#define NETIF_F_IP_CSUM BIT_ULL(6)
#define NETIF_F_IPV6_CSUM BIT_ULL(7)
#define NETIF_F_FRAGLIST BIT_ULL(8)
#define NETIF_F_HIGHDMA BIT_ULL(9)
#define NETIF_F_CSUM_MASK (NETIF_F_IP_CSUM | NETIF_F_IPV6_CSUM)
#define NETIF_F_GSO_MASK 0
#define CHECKSUM_NONE 0
#define CHECKSUM_UNNECESSARY 1
#define CHECKSUM_PARTIAL 3
#define TSO_LEGACY_MAX_SIZE 65536
#define GSO_LEGACY_MAX_SIZE 65536
#define MAX_SKB_FRAGS 17
#define NET_IP_ALIGN 0
#define SPEED_10 10
#define SPEED_100 100
#define SPEED_1000 1000
#define SPEED_2500 2500
#define SPEED_5000 5000
#define SPEED_10000 10000
#define SPEED_UNKNOWN -1
#define DUPLEX_HALF 0
#define DUPLEX_FULL 1
#define AUTONEG_DISABLE 0
#define AUTONEG_ENABLE 1
#define USB_SPEED_LOW 1
#define USB_SPEED_FULL 2
#define USB_SPEED_HIGH 3
#define USB_SPEED_WIRELESS 4
#define USB_SPEED_SUPER 5
#define USB_SPEED_SUPER_PLUS 6
#define USB_CLASS_VENDOR_SPEC 0xff
#define USB_CONFIG_ATT_WAKEUP 0x20
#define WAKE_PHY BIT(0)
#define WAKE_UCAST BIT(1)
#define WAKE_MCAST BIT(2)
#define WAKE_BCAST BIT(3)
#define WAKE_ARP BIT(4)
#define WAKE_MAGIC BIT(5)
#define ACPI_TYPE_STRING 2
#define ACPI_TYPE_BUFFER 3
/* No ACPI namespace: \\MACA and \\_SB.AMAC are not there. */
#define ACPI_ALLOCATE_BUFFER ((u32)-1)
#define ACPI_SUCCESS(s) ((s) == 0)
struct acpi_buffer { u32 length; void *pointer; };
union acpi_object { u32 type; struct { u32 type; u32 length; char *pointer; } string; };
#define acpi_evaluate_object(h, n, a, b) (harness_event("acpi"), 5)
/* uapi/linux/mii.h */
#define MII_BMCR 0x00
#define MII_BMSR 0x01
#define MII_PHYSID1 0x02
#define MII_PHYSID2 0x03
#define MII_ADVERTISE 0x04
#define MII_LPA 0x05
#define MII_EXPANSION 0x06
#define MII_CTRL1000 0x09
#define MII_STAT1000 0x0a
#define BMCR_RESV 0x003f
#define BMCR_SPEED1000 0x0040
#define BMCR_CTST 0x0080
#define BMCR_FULLDPLX 0x0100
#define BMCR_ANRESTART 0x0200
#define BMCR_ISOLATE 0x0400
#define BMCR_PDOWN 0x0800
#define BMCR_ANENABLE 0x1000
#define BMCR_SPEED100 0x2000
#define BMCR_LOOPBACK 0x4000
#define BMCR_RESET 0x8000
#define BMCR_SPEED10 0x0000
#define BMSR_LSTATUS 0x0004
#define ADVERTISE_10HALF 0x0020
#define ADVERTISE_10FULL 0x0040
#define ADVERTISE_100HALF 0x0080
#define ADVERTISE_100FULL 0x0100
#define ADVERTISE_PAUSE_CAP 0x0400
#define ADVERTISE_PAUSE_ASYM 0x0800
#define ADVERTISE_1000FULL 0x0200
#define ADVERTISE_1000HALF 0x0100
/* uapi/linux/mdio.h */
#define MDIO_MMD_PCS 3
#define MDIO_MMD_AN 7
#define MDIO_PCS_EEE_ABLE 20
#define MDIO_AN_EEE_ADV 60
#define MDIO_AN_EEE_LPABLE 61
#define MDIO_AN_EEE_ADV2 62
#define MDIO_AN_EEE_LPABLE2 63
#define MDIO_EEE_100TX 0x0002
#define MDIO_EEE_1000T 0x0004
#define MDIO_EEE_10GT 0x0008
#define MDIO_EEE_2_5GT 0x0001
#define MDIO_EEE_5GT 0x0002
#define MDIO_AN_10GBT_CTRL_ADV2_5G 0x0080
#define MDIO_AN_10GBT_CTRL_ADV5G 0x0100
#define MDIO_AN_10GBT_CTRL_ADV10G 0x1000
#define MDIO_AN_10GBT_STAT_LP2_5G 0x0020
#define MDIO_AN_10GBT_STAT_LP5G 0x0040
#define MDIO_AN_10GBT_STAT_LP10G 0x0800

struct list_head { struct list_head *next, *prev; };
struct sk_buff_head { int qlen; };
struct sk_buff { int len; int ip_summed; };
struct page { int count; };
struct urb { int status; int actual_length; void *context; void *transfer_buffer; };
struct napi_struct { int unused; };
struct tasklet_struct { int unused; };
struct work_struct { int unused; };
struct delayed_work { struct work_struct work; };
struct mutex { int unused; };
struct notifier_block { void *notifier_call; };
struct firmware { size_t size; const u8 *data; };
struct ethtool_keee { int unused; };
struct ethtool_wolinfo { u32 supported, wolopts; };
struct sockaddr_storage { u16 ss_family; u8 __data[126]; };
struct device { int unused; };
struct usb_device_descriptor { u16 idVendor, idProduct, bcdDevice; u8 bNumConfigurations; };
struct usb_config_descriptor { u8 bmAttributes; u8 bNumInterfaces; u8 bConfigurationValue; };
struct usb_host_config { struct usb_config_descriptor desc; };
struct usb_device {
	int speed;
	int state;
	struct usb_device *parent;
	struct usb_device_descriptor descriptor;
	struct usb_host_config *actconfig;
	char *serial;
	struct device dev;
};
struct usb_interface { struct device dev; };
struct mii_if_info {
	int phy_id, phy_id_mask, reg_num_mask, advertising;
	unsigned int full_duplex : 1, force_media : 1, supports_gmii : 1;
	void *dev, *mdio_read, *mdio_write;
};
struct net_device_stats { unsigned long rx_dropped, tx_dropped, rx_packets, rx_bytes; };
struct net_device {
	netdev_features_t features, hw_features;
	unsigned int flags, mtu, min_mtu, max_mtu, type;
	u8 dev_addr[6];
	struct net_device_stats stats;
	int addr_assign_type;
};
struct netdev_hw_addr { u8 addr[6]; };
struct skb_shared_info { unsigned int gso_size, gso_segs; };
struct iphdr { u8 protocol; };
struct ipv6hdr { u8 nexthdr; };
static struct skb_shared_info harness_shinfo;
static struct iphdr harness_iphdr;
static struct ipv6hdr harness_ipv6hdr;
#define skb_vlan_tag_present(s) 0
#define skb_vlan_tag_get(s) 0
#define __vlan_hwaccel_put_tag(s, p, t)
#define skb_shinfo(s) (&harness_shinfo)
#define skb_transport_offset(s) 0
#define vlan_get_protocol(s) 0
#define skb_cow_head(s, n) 0
#define tcp_v6_gso_csum_prep(s)
#define ip_hdr(s) (&harness_iphdr)
#define ipv6_hdr(s) (&harness_ipv6hdr)
#define IPPROTO_TCP 6
#define IPPROTO_UDP 17
#define IPPROTO_RAW 255

/* The harness's (harness.c). */
int harness_control(u8 request_type, u16 value, u16 index, void *data, u16 size);
void harness_sleep(unsigned long minimum_us, unsigned long maximum_us);
u64 harness_clock_us(void);
void harness_event(const char *what);
extern int harness_carrier;

#define usb_rcvctrlpipe(d, e) 0x80
#define usb_sndctrlpipe(d, e) 0x00
static inline int usb_control_msg(struct usb_device *dev, unsigned int pipe, u8 request, u8 request_type,
	u16 value, u16 index, void *data, u16 size, int timeout)
{ (void)dev; (void)pipe; (void)request; (void)timeout; return harness_control(request_type, value, index, data, size); }
#define msleep(ms) harness_sleep((ms) * 1000UL, (ms) * 1000UL)
#define usleep_range(a, b) harness_sleep((a), (b))
#define udelay(us) harness_sleep((us), (us))
#define mdelay(ms) harness_sleep((ms) * 1000UL, (ms) * 1000UL)
#define ktime_get() ((ktime_t)harness_clock_us() * 1000)
#define ktime_add_us(t, us) ((t) + (ktime_t)(us) * 1000)
#define ktime_compare(a, b) ((a) < (b) ? -1 : (a) > (b) ? 1 : 0)
#define might_sleep_if(c)
#define poll_timeout_us(op, cond, sleep_us, timeout_us, sleep_before_op) ({ \
	u64 __timeout_us = (timeout_us); unsigned long __sleep_us = (sleep_us); \
	ktime_t __timeout = ktime_add_us(ktime_get(), __timeout_us); int ___ret; \
	if ((sleep_before_op) && __sleep_us) usleep_range((__sleep_us >> 2) + 1, __sleep_us); \
	for (;;) { bool __expired = __timeout_us && ktime_compare(ktime_get(), __timeout) > 0; \
		op; if (cond) { ___ret = 0; break; } if (__expired) { ___ret = -ETIMEDOUT; break; } \
		if (__sleep_us) usleep_range((__sleep_us >> 2) + 1, __sleep_us); } ___ret; })
#define read_poll_timeout(op, val, cond, sleep_us, timeout_us, sleep_before_read, args...) \
	poll_timeout_us((val) = op(args), cond, sleep_us, timeout_us, sleep_before_read)

#define kmalloc(size, flags) calloc(1, (size))
#define kzalloc(size, flags) calloc(1, (size))
#define kcalloc(n, size, flags) calloc((n), (size))
#define kmalloc_obj(x) calloc(1, sizeof(x))
#define kmemdup(p, size, flags) memcpy(malloc(size), (p), (size))
#define kfree(p) free((void *)(p))
#define test_bit(n, p) ((*(p) >> (n)) & 1)
#define set_bit(n, p) (*(p) |= 1UL << (n))
#define clear_bit(n, p) (*(p) &= ~(1UL << (n)))
static inline int test_and_clear_bit(int n, unsigned long *p) { int b = (*p >> n) & 1; *p &= ~(1UL << n); return b; }
static inline int test_and_set_bit(int n, unsigned long *p) { int b = (*p >> n) & 1; *p |= 1UL << n; return b; }
#define smp_mb__after_atomic()
#define smp_mb__before_atomic()
#define atomic_read(p) ((p)->counter)
#define atomic_set(p, v) ((p)->counter = (v))
#define mutex_lock(m)
#define mutex_unlock(m)
#define mutex_init(m)
#define spin_lock(l)
#define spin_unlock(l)
#define spin_lock_irqsave(l, f) ((void)(f))
#define spin_unlock_irqrestore(l, f) ((void)(f))
#define INIT_LIST_HEAD(l)
#define list_empty(l) 1
#define skb_queue_len(q) ((q)->qlen)
#define skb_queue_empty(q) ((q)->qlen == 0)
#define dev_err(d, ...) harness_event("log")
#define dev_info(d, ...) harness_event("log")
#define dev_warn(d, ...) harness_event("log")
#define dev_dbg(d, ...) do {} while (0)
#define netif_err(t, k, d, ...) harness_event("log")
#define netif_info(t, k, d, ...) harness_event("log")
#define netif_warn(t, k, d, ...) harness_event("log")
#define netif_notice(t, k, d, ...) harness_event("log")
#define netif_dbg(t, k, d, ...) do {} while (0)
#define net_ratelimit() 0
#define netif_carrier_ok(d) (harness_carrier)
#define netif_carrier_on(d) (harness_carrier = 1, harness_event("carrier on"))
#define netif_carrier_off(d) (harness_carrier = 0, harness_event("carrier off"))
#define netif_running(d) 1
#define netif_stop_queue(d)
#define netif_wake_queue(d)
#define netif_start_queue(d)
#define netif_queue_stopped(d) 0
#define netif_device_detach(d)
#define netif_device_attach(d)
#define napi_disable(n)
#define napi_enable(n)
#define napi_schedule(n)
#define tasklet_disable(t)
#define tasklet_enable(t)
#define tasklet_schedule(t)
#define schedule_delayed_work(w, d) harness_event("schedule link work")
#define queue_delayed_work(q, w, d) harness_event("queue phy work")
#define cancel_delayed_work_sync(w)
#define usb_enable_lpm(d) harness_event("enable lpm")
#define usb_queue_reset_device(i) harness_event("queue reset")
#define usb_autopm_get_interface(i) 0
#define usb_autopm_put_interface(i)
#define device_set_wakeup_enable(d, e)
#define pm_wakeup_event(d, m)
#define netdev_mc_count(d) 0
#define netdev_for_each_mc_addr(ha, d) for ((ha) = NULL; (ha); )
#define is_valid_ether_addr(a) (((a)[0] & 1) == 0 && ((a)[0] | (a)[1] | (a)[2] | (a)[3] | (a)[4] | (a)[5]))
#define eth_hw_addr_set(d, a) memcpy((d)->dev_addr, (a), 6)
#define eth_hw_addr_random(d) memset((d)->dev_addr, 0x02, 6)
#define ether_addr_copy(d, s) memcpy((d), (s), 6)
#define eth_platform_get_mac_address(d, a) (-ENODEV)
#define dev_set_mac_address(d, s, x) 0
struct r8152;
static struct r8152 *harness_tp;
#define netdev_priv(d) ((void *)harness_tp)
#define ether_crc(n, a) 0
#define hex2bin(d, s, n) (-EINVAL)
#define strscpy(d, s, n) (strncpy((d), (s), (n) - 1), (d)[(n) - 1] = 0, 0)
#define usb_kill_urb(u)
#define rtnl_lock()
#define rtnl_unlock()
#define interface_to_usbdev(i) ((struct usb_device *)0)
#define usb_get_intfdata(i) ((void *)0)
#define sha256(d, n, o) memset((o), 0, 32)
#define SHA256_DIGEST_SIZE 32
#define NET_ADDR_STOLEN 2
#define ARPHRD_ETHER 1
#endif
