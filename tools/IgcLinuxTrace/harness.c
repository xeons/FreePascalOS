/* Runs Linux's own igc hardware layer (igc_mac.c, igc_phy.c, igc_nvm.c,
   igc_i225.c and igc_base.c, compiled unchanged against fake_kernel.h)
   on a model of an I225 or I226 and writes every register read and
   write and every wait, phase by phase:
     P phase
     R offset value      (a register read and what the model answered)
     W offset value      (a register write)
     D kind minimum maximum   (udelay, mdelay, usleep_range, msleep)
   tools/IgcTest replays these against the Pascal driver's units: reads
   are answered from the trace, writes and waits are compared.

   The model: a register file; CTRL.RST and CTRL.PHY_RST clear
   themselves; EECD has the NVM auto read done, a flash and its size;
   EERD and SRRD answer from the NVM image; SWSM sets SMBI when read;
   MDIC carries out the PHY access at once (clause 22 registers and the
   MMD space behind MMDAC and MMDAAD); STATUS gives the link the phase
   asks for; PHPM says the PHY reset completed; the counters read 0.
   Usage: harness DEVICE_ID (hex) */
#include <stdio.h>
#include <stdlib.h>
#include "fake_kernel.h"
#include "igc_hw.h"

#include "igc_mac.c"
#include "igc_phy.c"
#include "igc_nvm.c"
#include "igc_i225.c"
#include "igc_base.c"

static u32 registers[0x20000 / 4];
static u16 nvm[0x800];
static u16 phy[32];
static u16 mmd[32][0x40];
static u16 mmd_control;
static u16 mmd_address[32];
static int link_speed;   /* 0: no link, 1000, 2500 */
u8 model_space[0x20000];

static const u8 station[6] = { 0x00, 0xA0, 0xC9, 0x12, 0x34, 0x56 };

struct net_device *igc_get_hw_dev(struct igc_hw *hw) { (void)hw; return NULL; }

/* igc_main.c's igc_rd32, without the netdev. */
u32 igc_rd32(struct igc_hw *hw, u32 reg)
{
	u8 __iomem *hw_addr = READ_ONCE(hw->hw_addr);
	u32 value = 0;

	if (IGC_REMOVED(hw_addr))
		return ~value;
	value = readl(&hw_addr[reg]);
	if (!(~value) && (!reg || !(~readl(hw_addr))))
		hw->hw_addr = NULL;
	return value;
}

static u16 phy_read(int reg)
{
	if (reg == 14 && (mmd_control & IGC_MMDAC_FUNC_DATA))
		return mmd[mmd_control & 0x1F][mmd_address[mmd_control & 0x1F] & 0x3F];
	if (reg == PHY_STATUS) {
		u16 value = phy[reg] & ~(MII_SR_LINK_STATUS | MII_SR_AUTONEG_COMPLETE);
		if (link_speed)
			value |= MII_SR_LINK_STATUS | MII_SR_AUTONEG_COMPLETE;
		return value;
	}
	if (reg == PHY_1000T_STATUS)
		return link_speed == 1000 ? SR_1000T_REMOTE_RX_STATUS : 0;
	return phy[reg];
}

static void phy_write(int reg, u16 value)
{
	if (reg == 13) {
		mmd_control = value;
		return;
	}
	if (reg == 14) {
		if (mmd_control & IGC_MMDAC_FUNC_DATA)
			mmd[mmd_control & 0x1F][mmd_address[mmd_control & 0x1F] & 0x3F] = value;
		else
			mmd_address[mmd_control & 0x1F] = value;
		return;
	}
	if (reg == PHY_CONTROL)
		value &= ~0x8000; /* PHY_CONTROL's reset clears itself */
	phy[reg] = value;
}

u32 model_readl(u32 offset)
{
	u32 value = registers[offset / 4];

	switch (offset) {
	case IGC_CTRL:
		value &= ~(IGC_CTRL_RST | IGC_CTRL_PHY_RST);
		break;
	case IGC_STATUS:
		value = 0;
		if (link_speed) {
			value |= IGC_STATUS_LU | IGC_STATUS_FD;
			if (link_speed == 1000)
				value |= IGC_STATUS_SPEED_1000;
			/* 2.5 Gbit/s shows as 1000 with the 2500 bit. */
			if (link_speed == 2500)
				value |= IGC_STATUS_SPEED_1000 | IGC_STATUS_SPEED_2500;
		}
		break;
	case IGC_EECD:
		value = IGC_EECD_AUTO_RD | IGC_EECD_FLASH_DETECTED_I225 | IGC_EECD_FLUDONE_I225 |
			(2 << IGC_EECD_SIZE_EX_SHIFT);
		break;
	case IGC_I225_PHPM:
		/* The PHY reset is complete once looked at. */
		value |= IGC_PHY_RST_COMP;
		break;
	case IGC_SWSM:
		registers[offset / 4] |= IGC_SWSM_SMBI;
		break;
	case IGC_ICR:
		registers[offset / 4] = 0;
		break;
	case IGC_RAL(0):
		value = station[0] | station[1] << 8 | station[2] << 16 | (u32)station[3] << 24;
		break;
	case IGC_RAH(0):
		value = station[4] | station[5] << 8 | IGC_RAH_AV;
		break;
	}
	printf("R %x %08x\n", offset, value);
	return value;
}

void model_writel(u32 value, u32 offset)
{
	printf("W %x %08x\n", offset, value);
	if (offset == IGC_EERD) {
		u32 word = (value >> IGC_NVM_RW_ADDR_SHIFT) & 0x7FF;
		value = (u32)nvm[word] << IGC_NVM_RW_REG_DATA | IGC_NVM_RW_REG_DONE | (word << IGC_NVM_RW_ADDR_SHIFT);
	} else if (offset == IGC_MDIC) {
		int reg = (value & IGC_MDIC_REG_MASK) >> IGC_MDIC_REG_SHIFT;
		if (value & IGC_MDIC_OP_READ)
			value = (value & ~IGC_MDIC_DATA_MASK) | phy_read(reg);
		else
			phy_write(reg, value & IGC_MDIC_DATA_MASK);
		value |= IGC_MDIC_READY;
	}
	registers[offset / 4] = value;
}

void model_wait(const char *kind, unsigned long minimum, unsigned long maximum)
{
	printf("D %s %lu %lu\n", kind, minimum, maximum);
}

static void phase(const char *name)
{
	printf("P %s\n", name);
}

int main(int argc, char **argv)
{
	static struct igc_hw hw;
	u16 sum = 0, version = 0, speed = 0, duplex = 0, data = 0;
	u8 groups[2][6] = { { 0x01, 0x00, 0x5E, 0x00, 0x00, 0x01 }, { 0x33, 0x33, 0x00, 0x00, 0x00, 0x01 } };
	int i;

	if (argc < 2)
		return 2;
	/* The NVM: the station address, the starter version, the checksum. */
	nvm[0] = station[0] | station[1] << 8;
	nvm[1] = station[2] | station[3] << 8;
	nvm[2] = station[4] | station[5] << 8;
	nvm[IGC_NVM_DEV_STARTER] = 0x2017;
	for (i = 0; i < NVM_CHECKSUM_REG; i++)
		sum += nvm[i];
	nvm[NVM_CHECKSUM_REG] = (u16)(NVM_SUM - sum);
	/* The GPY PHY: its identifier and its firmware word. */
	/* Intel's GPY211 identifier (as a real I225 answers). */
	phy[PHY_ID1] = 0x67C9;
	phy[PHY_ID2] = 0xDC00;
	phy[IGC_GPHY_VERSION] = 0x8325;
	phy[PHY_STATUS] = 0x7949;

	hw.hw_addr = model_space;
	hw.device_id = (u16)strtoul(argv[1], NULL, 16);
	hw.vendor_id = 0x8086;
	memcpy(&hw.mac.ops, igc_base_info.mac_ops, sizeof(hw.mac.ops));
	memcpy(&hw.phy.ops, igc_base_info.phy_ops, sizeof(hw.phy.ops));

	phase("invariants");
	printf("= %d\n", igc_base_info.get_invariants(&hw));
	phase("reset");
	hw.mac.ops.reset_hw(&hw);
	phase("nvm");
	if (igc_get_flash_presence_i225(&hw))
		printf("= %d\n", hw.nvm.ops.validate(&hw));
	printf("= %d\n", hw.mac.ops.read_mac_addr(&hw));
	phase("versions");
	hw.nvm.ops.read(&hw, IGC_NVM_DEV_STARTER, 1, &version);
	printf("= %x\n", version);
	printf("= %x\n", igc_read_phy_fw_version(&hw));

	/* igc_probe's link settings, then igc_reset's flow control. */
	hw.phy.autoneg_advertised = 0xaf;
	hw.mac.autoneg_enabled = true;
	hw.fc.requested_mode = igc_fc_default;
	hw.fc.current_mode = igc_fc_default;
	hw.fc.high_water = ((IGC_PBA_34K << 10) - (1522 + MAX_JUMBO_FRAME_SIZE)) & 0xFFFFFFF0;
	hw.fc.low_water = hw.fc.high_water - 16;
	hw.fc.pause_time = 0xFFFF;
	hw.fc.send_xon = 1;
	hw.fc.current_mode = hw.fc.requested_mode;
	phase("init");
	hw.mac.ops.reset_hw(&hw);
	printf("= %d\n", hw.mac.ops.init_hw(&hw));
	phase("eee-on");
	igc_set_eee_i225(&hw, true, true, true);
	phase("power-down");
	igc_power_down_phy_copper_base(&hw);
	phase("eee-off");
	igc_set_eee_i225(&hw, false, false, false);

	/* igc_power_up_link (__igc_open). */
	phase("power-up");
	hw.phy.ops.reset(&hw);
	igc_power_up_phy_copper(&hw);
	printf("= %d\n", igc_setup_link(&hw));
	phase("fifo-flush");
	igc_rx_fifo_flush_base(&hw);
	phase("multicast");
	igc_update_mc_addr_list(&hw, &groups[0][0], 2);

	/* The link at 1 Gbit/s, then at 2.5 Gbit/s (igc_watchdog_task). */
	link_speed = 1000;
	phase("link-1000");
	hw.mac.get_link_status = true;
	printf("= %d\n", igc_check_for_copper_link(&hw));
	hw.mac.ops.get_speed_and_duplex(&hw, &speed, &duplex);
	printf("= %u %u\n", speed, duplex);
	hw.phy.ops.read_reg(&hw, PHY_1000T_STATUS, &data);
	printf("= %x\n", data);
	link_speed = 0;
	phase("link-down");
	hw.mac.get_link_status = true;
	printf("= %d\n", igc_check_for_copper_link(&hw));
	link_speed = 2500;
	phase("link-2500");
	hw.mac.get_link_status = true;
	printf("= %d\n", igc_check_for_copper_link(&hw));
	hw.mac.ops.get_speed_and_duplex(&hw, &speed, &duplex);
	printf("= %u %u\n", speed, duplex);
	phase("end");
	return 0;
}
