/* Runs Linux's r8152 code (extracted by extract.py) against a model of
   the chip and writes what it asked of the device, in order: the test
   vectors tools/UsbDescriptorTest/R8152Tests.pas replays the Pascal
   driver against (each request compared, each read answered with the
   recorded bytes).

     harness CHIP > trace      CHIP: 8152 8153 8153b 8153c 8156 8156b 8157 8159

   Lines: "R value index size hex" (vendor read), "W value index size
   hex" (vendor write), "S minimum maximum" (a sleep in microseconds),
   "E text" (carrier on/off, enable lpm, start rx, stop rx, drop tx,
   schedule link work, queue reset, acpi: an ACPI
   evaluation, which fails), "P phase" (where the scenario is).

   The model: PLA and USB register memory written with the byte enables,
   the PHY's OCP registers behind PLA_OCP_GPHY_BASE's window; reads say
   ready where the code polls (AUTOLOAD_DONE, LINK_LIST_READY,
   FIFO_EMPTY, TCR0_TX_EMPTY, CR_RST cleared, ADV_CMD_BUSY cleared, BMCR_RESET
   cleared, PATCH_READY as the last PATCH_REQUEST asked), the PHY in
   LAN_ON, and the link (BMSR, PLA_PHYSTATUS) as the scenario sets it.
   No firmware file is given (rtl_fw.fw NULL). */
#include "r8152_extract.c"
#include <stdio.h>

static u8 pla[0x10000], usb[0x10000], phy[0x10000];
static u16 gphy_base;
static u64 clock_us;
int harness_carrier;
static u32 tcr0_version;
static u16 link_speed_bits;

static u8 *bank(u16 index) { return (index & 0xff00) == MCU_TYPE_PLA ? pla : usb; }

static u8 *location(u16 index, u32 address)
{
	if ((index & 0xff00) == MCU_TYPE_PLA && address >= 0xb000 && address < 0xc000)
		return &phy[(gphy_base & 0xf000) | (address & 0x0fff)];
	return &bank(index)[address & 0xffff];
}

static void model_read(u16 value, u16 index, u8 *data, u16 size)
{
	for (u16 i = 0; i < size; i++)
		data[i] = *location(index, value + i);
	if ((index & 0xff00) == MCU_TYPE_PLA) {
		for (u16 i = 0; i < size; i++) {
			u32 address = value + i;
			if (address == PLA_BOOT_CTRL)
				data[i] |= AUTOLOAD_DONE;
			if (address == PLA_OOB_CTRL)
				data[i] |= LINK_LIST_READY | FIFO_EMPTY;
			if (address == PLA_CR)
				data[i] &= ~CR_RST;
			if (address == PLA_TCR0)
				data[i] |= TCR0_TX_EMPTY & 0xff;
			if (address == PLA_TCR0 + 1)
				data[i] |= TCR0_TX_EMPTY >> 8;
			if (address == PLA_TCR0 + 2)
				data[i] = tcr0_version & 0xff;
			if (address == PLA_TCR0 + 3)
				data[i] = tcr0_version >> 8;
			if (address == PLA_PHYSTATUS)
				data[i] = link_speed_bits & 0xff;
			if (address == PLA_PHYSTATUS + 1)
				data[i] = link_speed_bits >> 8;
		}
	} else {
		for (u16 i = 0; i < size; i++)
			if (value + i == USB_ADV_CMD)
				data[i] &= ~ADV_CMD_BUSY;
	}
}

static void model_write(u16 value, u16 index, const u8 *data, u16 size)
{
	u8 enables = index & 0xff;
	for (u16 i = 0; i < size; i++) {
		int dword = i / 4, byte = i % 4, last = (size - 1) / 4;
		u8 mask = dword == 0 ? (enables & 0x0f) : dword == last ? (enables >> 4) : 0x0f;
		if (size <= 4)
			mask = (enables | (enables >> 4)) & 0x0f;
		if (!(mask & (1 << byte)))
			continue;
		u32 address = value + i;
		if ((index & 0xff00) == MCU_TYPE_PLA && address == PLA_OCP_GPHY_BASE)
			gphy_base = (gphy_base & 0xff00) | data[i];
		else if ((index & 0xff00) == MCU_TYPE_PLA && address == PLA_OCP_GPHY_BASE + 1)
			gphy_base = (gphy_base & 0x00ff) | (data[i] << 8);
		*location(index, address) = data[i];
	}
	/* What the PHY does with what it was told. */
	phy[OCP_BASE_MII + MII_BMCR * 2 + 1] &= ~(BMCR_RESET >> 8);
	if (phy[OCP_PHY_PATCH_CMD] & PATCH_REQUEST)
		phy[OCP_PHY_PATCH_STAT] |= PATCH_READY;
	else
		phy[OCP_PHY_PATCH_STAT] &= ~PATCH_READY;
}

int harness_control(u8 request_type, u16 value, u16 index, void *data, u16 size)
{
	u8 *bytes = data;
	if (request_type == RTL8152_REQT_READ)
		model_read(value, index, bytes, size);
	else
		model_write(value, index, bytes, size);
	printf("%c %04x %04x %u ", request_type == RTL8152_REQT_READ ? 'R' : 'W', value, index, size);
	for (u16 i = 0; i < size; i++)
		printf("%02x", bytes[i]);
	printf("\n");
	return size;
}

void harness_sleep(unsigned long minimum_us, unsigned long maximum_us)
{
	printf("S %lu %lu\n", minimum_us, maximum_us);
	clock_us += maximum_us;
}

u64 harness_clock_us(void) { return clock_us; }

void harness_event(const char *what)
{
	if (strcmp(what, "log") != 0)
		printf("E %s\n", what);
}

/* The routines extract.py left to the harness. */
static int rtl_start_rx(struct r8152 *tp) { harness_event("start rx"); return 0; }
static int rtl_stop_rx(struct r8152 *tp) { harness_event("stop rx"); return 0; }
static void rtl_drop_queued_tx(struct r8152 *tp) { harness_event("drop tx"); }
static int r8152_get_eee(struct r8152 *tp, struct ethtool_keee *eee) { return 0; }
static int r8152_set_eee(struct r8152 *tp, struct ethtool_keee *eee) { return 0; }
static int r8153_get_eee(struct r8152 *tp, struct ethtool_keee *eee) { return 0; }

static struct usb_host_config config = { .desc = { .bmAttributes = 0xa0 } };
static struct usb_device parent_device;
static struct usb_device device = { .parent = &parent_device, .actconfig = &config };
static struct net_device netdev = { .mtu = ETH_DATA_LEN, .flags = IFF_MULTICAST };
static struct r8152 chip;

/* rtl8152_probe_once's settings, in its order (the parts that are not
   the network stack's). */
static int probe(void)
{
	struct r8152 *tp = &chip;
	tp->udev = &device;
	harness_tp = tp;
	tp->netdev = &netdev;
	tp->version = __rtl_get_hw_ver(&device);
	if (tp->version == RTL_VER_UNKNOWN)
		return -ENODEV;
	switch (tp->version) {
	case RTL_VER_01:
	case RTL_VER_02:
	case RTL_VER_07:
		tp->mii.supports_gmii = 0;
		break;
	default:
		tp->mii.supports_gmii = 1;
		break;
	}
	if (rtl_ops_init(tp))
		return -ENODEV;
	rtl_fw_init(tp);
	/* Receive VLAN offload off, as the network class has none. */
	netdev.features = NETIF_F_RXCSUM;
	if (tp->version == RTL_VER_01)
		netdev.features &= ~NETIF_F_RXCSUM;
	tp->autoneg = AUTONEG_ENABLE;
	tp->speed = SPEED_100;
	tp->advertising = RTL_ADVERTISED_10_HALF | RTL_ADVERTISED_10_FULL |
			  RTL_ADVERTISED_100_HALF | RTL_ADVERTISED_100_FULL;
	if (tp->mii.supports_gmii) {
		if (tp->support_2500full && tp->udev->speed >= USB_SPEED_SUPER) {
			tp->speed = SPEED_2500;
			tp->advertising |= RTL_ADVERTISED_2500_FULL;
		} else {
			tp->speed = SPEED_1000;
		}
		if (tp->support_5000full && tp->udev->speed >= USB_SPEED_SUPER) {
			tp->speed = SPEED_5000;
			tp->advertising |= RTL_ADVERTISED_5000_FULL;
		}
		if (tp->support_10000full && tp->udev->speed >= USB_SPEED_SUPER) {
			tp->speed = SPEED_10000;
			tp->advertising |= RTL_ADVERTISED_10000_FULL;
		}
		tp->advertising |= RTL_ADVERTISED_1000_FULL;
	}
	tp->duplex = DUPLEX_FULL;
	tp->rx_copybreak = RTL8152_RXFG_HEADSZ;
	tp->rx_pending = 10 * RTL8152_MAX_RX;
	if (!(device.actconfig->desc.bmAttributes & USB_CONFIG_ATT_WAKEUP))
		__rtl_set_wol(tp, 0);
	else
		tp->saved_wolopts = __rtl_get_wol(tp);
	tp->rtl_ops.init(tp);
	queue_delayed_work(system_long_wq, &tp->hw_phy_work, 0);
	set_ethernet_addr(tp, false);
	return 0;
}

static void phy_work(void)
{
	chip.rtl_ops.hw_phy_cfg(&chip);
	rtl8152_set_speed(&chip, chip.autoneg, chip.speed, chip.duplex, chip.advertising);
}

static void link(u16 speed_bits)
{
	link_speed_bits = speed_bits;
	if (speed_bits & LINK_STATUS)
		phy[OCP_BASE_MII + MII_BMSR * 2] |= BMSR_LSTATUS;
	else
		phy[OCP_BASE_MII + MII_BMSR * 2] &= ~BMSR_LSTATUS;
	set_bit(RTL8152_LINK_CHG, &chip.flags);
	if (test_and_clear_bit(RTL8152_LINK_CHG, &chip.flags))
		set_carrier(&chip);
}

int main(int argc, char **argv)
{
	const char *name = argc > 1 ? argv[1] : "8153b";
	static const struct { const char *name; u32 version; int speed; } chips[] = {
		{ "8152", 0x4c10, USB_SPEED_HIGH }, { "8153", 0x5c30, USB_SPEED_SUPER },
		{ "8153b", 0x6010, USB_SPEED_SUPER }, { "8153c", 0x6400, USB_SPEED_SUPER },
		{ "8156", 0x7030, USB_SPEED_SUPER }, { "8156b", 0x7410, USB_SPEED_SUPER },
		{ "8157", 0x1030, USB_SPEED_SUPER }, { "8159", 0x2020, USB_SPEED_SUPER },
	};
	for (size_t i = 0; i < ARRAY_SIZE(chips); i++)
		if (!strcmp(chips[i].name, name)) {
			tcr0_version = chips[i].version;
			device.speed = chips[i].speed;
		}
	if (!tcr0_version)
		return 2;
	phy[OCP_PHY_STATUS] = PHY_STAT_LAN_ON;
	/* The chip's address (PLA_BACKUP, PLA_IDR). */
	static const u8 address[6] = { 0x00, 0xe0, 0x4c, 0x68, 0x01, 0x02 };
	memcpy(&pla[PLA_BACKUP], address, 6);
	memcpy(&pla[PLA_IDR], address, 6);
	printf("P probe\n");
	if (probe())
		return 1;
	printf("P phy\n");
	phy_work();
	printf("P open\n");
	chip.rtl_ops.up(&chip);
	netif_carrier_off(&netdev);
	set_bit(WORK_ENABLE, &chip.flags);
	static const u16 speeds[] = { _100bps | FULL_DUP, _1000bps | FULL_DUP, _2500bps | FULL_DUP };
	static const char *speed_names[] = { "100", "1000", "2500" };
	for (size_t i = 0; i < ARRAY_SIZE(speeds); i++) {
		printf("P link %s\n", speed_names[i]);
		link(speeds[i] | LINK_STATUS);
		printf("P link down\n");
		link(0);
	}
	printf("P close\n");
	clear_bit(WORK_ENABLE, &chip.flags);
	chip.rtl_ops.down(&chip);
	printf("P end\n");
	return 0;
}
