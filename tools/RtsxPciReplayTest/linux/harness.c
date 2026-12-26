/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The golden side of make rtsx-pci-replay-test: Linux 7.3.7's own
 * rtsx_pcr.c (included here, so its static functions can be called)
 * and chip files, built on the build machine over kstub.h, driven
 * through the scenario of tools/RtsxPciReplayTest against the reader
 * model below; every register, configuration and delay access is
 * logged. The Pascal test (RtsxPciReplayTest.pas) runs the same
 * scenario on RtsxPci.Pcr over a TPciModelBus with the same model and
 * compares its log with the one written here (expected/).
 *
 * The model, the same on both sides:
 *   internal registers: 16384 bytes (the 14-bit address of HAIMR and
 *     the command buffer), initially zero or a pattern ((i * 131 + 7)
 *     & 0xFF); a HAIMR write answers with its data byte, a read with
 *     the register, at once (TRANS_END clear)
 *   the PHY: 256 words behind PHYRWCTL (0x81 writes PHYDATA0/1 to
 *     PHYADDR, 0x80 reads it into them; bit 7 clears at once); the
 *     eFuse control registers (0xFC30, 0xFC32) clear bit 7 at once
 *   the command buffer: run when HCBCTLR is written with bit 31, from
 *     HCBAR in the reserved buffer; READ and CHECK give the register
 *     back at the buffer's start, a CHECK that does not match fails
 *     the run; then TRANS_OK_INT (or TRANS_FAIL_INT) in BIPR
 *   BIPR: bits 16-19 (the slots' presence and write protect) are the
 *     scenario's, bits 22-31 write-1-to-clear; the interrupt is raised
 *     (here: rtsx_pci_isr called) when BIPR & BIER has one of them
 *   configuration space: 4096 bytes: the ids, the class (0xFF0000),
 *     the subsystem ids, PCI Express at 0x40 (link control, device
 *     control 2), L1 PM substates at 0x100, the vendor area 0x700-0x8FF
 *     zero or a pattern ((i * 29 + 3) & 0xFF)
 *   delays: logged in microseconds
 */
#define CONFIG_PM 1
#include "rtsx_pcr.c"

#define MODEL_MMIO_BASE ((uintptr_t)0x100000)
#define MODEL_DMA_BASE 0x10000000ULL
#define MODEL_INTERRUPT_BITS 0xFFC00000u
#define MODEL_STATUS_BITS 0x000F0000u

static FILE *model_out;
static struct rtsx_pcr *model_pcr;
static struct pci_dev model_dev;
static u8 model_regs[16384];
static u16 model_phy[256];
static u8 model_mmio[64];
static u32 model_haimr;
static u32 model_bipr;
static u8 model_config[4096];
static u8 model_resv[RTSX_RESV_BUF_LEN];

static u32 mmio32(unsigned int off)
{
	u32 v;
	memcpy(&v, &model_mmio[off], 4);
	return v;
}

static void set_mmio32(unsigned int off, u32 v)
{
	memcpy(&model_mmio[off], &v, 4);
}

static void model_reg_write(unsigned int addr, u8 mask, u8 data)
{
	u8 v;

	addr &= 0x3FFF;
	model_regs[addr] = (model_regs[addr] & ~mask) | (data & mask);
	if (addr == (PHYRWCTL & 0x3FFF)) {
		v = model_regs[addr];
		if (v & 0x80) {
			u8 a = model_regs[PHYADDR & 0x3FFF];
			if (v & 0x01)
				model_phy[a] = model_regs[PHYDATA0 & 0x3FFF] | (model_regs[PHYDATA1 & 0x3FFF] << 8);
			else {
				model_regs[PHYDATA0 & 0x3FFF] = (u8)model_phy[a];
				model_regs[PHYDATA1 & 0x3FFF] = (u8)(model_phy[a] >> 8);
			}
			model_regs[addr] &= 0x7F;
		}
	}
	if (addr == (0xFC30 & 0x3FFF) || addr == (0xFC32 & 0x3FFF))
		model_regs[addr] &= 0x7F;
}

static void model_raise(void)
{
	if (model_bipr & mmio32(RTSX_BIER) & MODEL_INTERRUPT_BITS)
		rtsx_pci_isr(0, model_pcr);
}

static void model_run_commands(u32 control)
{
	unsigned int count = (control & 0x00FFFFFF) / 4;
	u64 address = mmio32(RTSX_HCBAR);
	u8 *buffer;
	unsigned int i, results = 0;
	int failed = 0;

	if (address < MODEL_DMA_BASE || address + count * 4 > MODEL_DMA_BASE + sizeof(model_resv)) {
		fprintf(model_out, "CMD fault %08llx\n", (unsigned long long)address);
		return;
	}
	buffer = model_resv + (address - MODEL_DMA_BASE);
	for (i = 0; i < count && !failed; i++) {
		u32 entry;
		unsigned int type, addr;
		u8 mask, data, now;

		memcpy(&entry, buffer + i * 4, 4);
		type = entry >> 30;
		addr = (entry >> 16) & 0x3FFF;
		mask = (entry >> 8) & 0xFF;
		data = entry & 0xFF;
		switch (type) {
		case WRITE_REG_CMD:
			fprintf(model_out, "CMD W %04x %02x %02x\n", addr, mask, data);
			model_reg_write(addr, mask, data);
			break;
		case READ_REG_CMD:
			now = model_regs[addr];
			fprintf(model_out, "CMD R %04x = %02x\n", addr, now);
			buffer[results++] = now;
			break;
		case CHECK_REG_CMD:
			now = model_regs[addr];
			fprintf(model_out, "CMD C %04x %02x %02x = %02x\n", addr, mask, data, now);
			buffer[results++] = now;
			if ((now & mask) != (data & mask))
				failed = 1;
			break;
		default:
			fprintf(model_out, "CMD ? %08x\n", entry);
			break;
		}
	}
	model_bipr |= failed ? TRANS_FAIL_INT : TRANS_OK_INT;
	model_raise();
}

u32 model_ioread32(const volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);
	u32 v;

	if (off == RTSX_HAIMR)
		v = model_haimr;
	else if (off == RTSX_BIPR)
		v = model_bipr;
	else
		v = mmio32(off);
	fprintf(model_out, "R32 %02x = %08x\n", off, v);
	return v;
}

u16 model_ioread16(const volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);
	u16 v;

	memcpy(&v, &model_mmio[off], 2);
	fprintf(model_out, "R16 %02x = %04x\n", off, v);
	return v;
}

u8 model_ioread8(const volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);
	u8 v = model_mmio[off];

	fprintf(model_out, "R8 %02x = %02x\n", off, v);
	return v;
}

void model_iowrite32(u32 v, volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);

	fprintf(model_out, "W32 %02x %08x\n", off, v);
	switch (off) {
	case RTSX_HAIMR:
		if (v & HAIMR_WRITE) {
			model_reg_write((v >> 16) & 0x3FFF, (v >> 8) & 0xFF, v & 0xFF);
			model_haimr = v & 0xFF;
		} else
			model_haimr = model_regs[(v >> 16) & 0x3FFF];
		break;
	case RTSX_BIPR:
		model_bipr &= ~(v & MODEL_INTERRUPT_BITS);
		break;
	case RTSX_HCBCTLR:
		set_mmio32(off, v);
		if (v & (1u << 31))
			model_run_commands(v);
		break;
	default:
		set_mmio32(off, v);
		break;
	}
}

void model_iowrite16(u16 v, volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);

	fprintf(model_out, "W16 %02x %04x\n", off, v);
	memcpy(&model_mmio[off], &v, 2);
}

void model_iowrite8(u8 v, volatile void __iomem *a)
{
	unsigned int off = (unsigned int)((uintptr_t)a - MODEL_MMIO_BASE);

	fprintf(model_out, "W8 %02x %02x\n", off, v);
	model_mmio[off] = v;
}

int model_config_read(struct pci_dev *dev, int where, int width, u32 *value)
{
	u32 v = 0;

	(void)dev;
	if (where < 0 || where + width > (int)sizeof(model_config)) {
		*value = ~0u;
		return -EINVAL;
	}
	memcpy(&v, &model_config[where], width);
	fprintf(model_out, "CR%d %03x = %0*x\n", width, where, width * 2, v);
	*value = v;
	return 0;
}

int model_config_write(struct pci_dev *dev, int where, int width, u32 value)
{
	(void)dev;
	fprintf(model_out, "CW%d %03x %0*x\n", width, where, width * 2, value);
	if (where < 0 || where + width > (int)sizeof(model_config))
		return -EINVAL;
	memcpy(&model_config[where], &value, width);
	return 0;
}

/* As libdriver's TPciFunctionBus.FindExtendedCapability walks. */
int model_find_ext_capability(struct pci_dev *dev, int cap)
{
	int offset = 0x100, steps = 0;
	u32 header;

	while (offset >= 0x100 && offset < 0x1000 && steps < 480) {
		model_config_read(dev, offset, 4, &header);
		if (header == 0 || header == 0xFFFFFFFF)
			return 0;
		if ((header & 0xFFFF) == (u32)cap)
			return offset;
		offset = (header >> 20) & 0xFFC;
		steps++;
	}
	return 0;
}

void model_delay(unsigned long microseconds)
{
	fprintf(model_out, "D %lu\n", microseconds);
}

void model_schedule_delayed_work(struct delayed_work *work, unsigned long delay)
{
	(void)work;
	(void)delay;
}

static void model_sd_event(struct platform_device *p_dev)
{
	(void)p_dev;
	fprintf(model_out, "EVENT sd\n");
}

static void model_ms_event(struct platform_device *p_dev)
{
	(void)p_dev;
	fprintf(model_out, "EVENT ms\n");
}

static void step(const char *name)
{
	fprintf(model_out, "STEP %s\n", name);
}

static void result(const char *name, long value)
{
	fprintf(model_out, "RESULT %s = %ld\n", name, value);
}

static void model_set_up(unsigned int device, int pattern)
{
	unsigned int i;

	memset(model_regs, 0, sizeof(model_regs));
	memset(model_phy, 0, sizeof(model_phy));
	memset(model_mmio, 0, sizeof(model_mmio));
	memset(model_config, 0, sizeof(model_config));
	memset(model_resv, 0, sizeof(model_resv));
	if (pattern) {
		for (i = 0; i < sizeof(model_regs); i++)
			model_regs[i] = (u8)(i * 131 + 7);
		for (i = 0; i < 256; i++)
			model_phy[i] = (u16)(i * 0x0101 + 0x1234);
		for (i = 0x700; i < 0x900; i++)
			model_config[i] = (u8)(i * 29 + 3);
		model_mmio[RTSX_DUM_REG] = 0x5A;
	}
	model_haimr = 0;
	model_bipr = SD_EXIST;
	model_config[0x00] = 0xEC;
	model_config[0x01] = 0x10;
	model_config[0x02] = (u8)device;
	model_config[0x03] = (u8)(device >> 8);
	model_config[0x06] = 0x10;
	model_config[0x09] = 0x00;
	model_config[0x0A] = 0x00;
	model_config[0x0B] = 0xFF;
	model_config[0x2C] = 0xAA;
	model_config[0x2D] = 0x17;
	model_config[0x2E] = 0x4A;
	model_config[0x2F] = 0x50;
	model_config[0x34] = 0x40;
	/* PCI Express, version 2, an endpoint. */
	model_config[0x40] = 0x10;
	model_config[0x41] = 0x00;
	model_config[0x42] = 0x02;
	/* Link control: ASPM L0s and L1, clock request (pattern) or L1. */
	model_config[0x50] = pattern ? 0x03 : 0x02;
	model_config[0x51] = pattern ? 0x01 : 0x00;
	/* Device control 2: LTR (pattern). */
	model_config[0x69] = pattern ? 0x04 : 0x00;
	/* L1 PM substates at 0x100, the last: control 1 all four (pattern). */
	model_config[0x100] = 0x1E;
	model_config[0x101] = 0x00;
	model_config[0x102] = 0x01;
	model_config[0x103] = 0x00;
	model_config[0x108] = pattern ? 0x0F : 0x00;

	memset(&model_dev, 0, sizeof(model_dev));
	model_dev.vendor = 0x10EC;
	model_dev.device = (unsigned short)device;
	model_dev.subsystem_vendor = 0x17AA;
	model_dev.subsystem_device = 0x504A;

	model_pcr = calloc(1, sizeof(*model_pcr));
	model_pcr->pci = &model_dev;
	model_pcr->remap_addr = (void __iomem *)MODEL_MMIO_BASE;
	model_pcr->rtsx_resv_buf = model_resv;
	model_pcr->rtsx_resv_buf_addr = MODEL_DMA_BASE;
	model_pcr->host_cmds_ptr = model_resv;
	model_pcr->host_cmds_addr = MODEL_DMA_BASE;
	model_pcr->host_sg_tbl_ptr = model_resv + HOST_CMDS_BUF_LEN;
	model_pcr->host_sg_tbl_addr = MODEL_DMA_BASE + HOST_CMDS_BUF_LEN;
	model_pcr->card_inserted = 0;
	model_pcr->card_removed = 0;
	model_pcr->msi_en = true;
	INIT_DELAYED_WORK(&model_pcr->carddet_work, rtsx_pci_card_detect);
}

static void state(void)
{
	struct rtsx_pcr *pcr = model_pcr;
	struct rtsx_cr_option *o = &pcr->option;

	fprintf(model_out,
		"STATE ic_version=%u flags=%x extra_caps=%x num_slots=%u card_drive_sel=%02x "
		"sd30_drive_sel_1v8=%02x sd30_drive_sel_3v3=%02x aspm_en=%02x aspm_mode=%u aspm_enabled=%d "
		"tx_initial_phase=%06x rx_initial_phase=%06x rtd3_en=%u card_exist=%x bier=%08x\n",
		pcr->ic_version, pcr->flags, pcr->extra_caps, pcr->num_slots, pcr->card_drive_sel,
		pcr->sd30_drive_sel_1v8, pcr->sd30_drive_sel_3v3, pcr->aspm_en, pcr->aspm_mode,
		pcr->aspm_enabled, pcr->tx_initial_phase, pcr->rx_initial_phase, pcr->rtd3_en,
		pcr->card_exist, pcr->bier);
	fprintf(model_out,
		"OPTION dev_flags=%x force_clkreq_0=%d ltr_en=%d ltr_enabled=%d ltr_active=%d "
		"ltr_active_latency=%x ltr_idle_latency=%x ltr_l1off_latency=%x l1_snooze_delay=%u "
		"ltr_l1off_sspwrgate=%02x ltr_l1off_snooze_sspwrgate=%02x ocp_en=%d sd_400mA_ocp_thd=%02x "
		"sd_800mA_ocp_thd=%02x sd_cd_reverse_en=%u sd_wp_reverse_en=%u interrupt_en=%08x ocp_glitch=%02x "
		"reg_pm_ctrl3=%04x ocp_stat=%02x ocp_stat2=%02x ovp_stat=%02x dma_error_count=%u\n",
		o->dev_flags, o->force_clkreq_0, o->ltr_en, o->ltr_enabled, o->ltr_active,
		o->ltr_active_latency, o->ltr_idle_latency, o->ltr_l1off_latency, o->l1_snooze_delay,
		o->ltr_l1off_sspwrgate, o->ltr_l1off_snooze_sspwrgate, o->ocp_en, o->sd_400mA_ocp_thd,
		o->sd_800mA_ocp_thd, o->sd_cd_reverse_en, o->sd_wp_reverse_en, pcr->hw_param.interrupt_en,
		pcr->hw_param.ocp_glitch, pcr->reg_pm_ctrl3, pcr->ocp_stat, pcr->ocp_stat2, pcr->ovp_stat,
		pcr->dma_error_count);
}

static void card_change(u32 exist, u32 interrupt)
{
	model_bipr = (model_bipr & ~MODEL_STATUS_BITS) | exist;
	model_bipr |= interrupt;
	model_raise();
	rtsx_pci_card_detect(&model_pcr->carddet_work.work);
}

static void run(unsigned int device, int pattern)
{
	struct rtsx_pcr *pcr;
	u8 value = 0;
	u8 buffer[16];
	int i;
	static const unsigned int clocks[][5] = {
		{ 400000, RTSX_SSC_DEPTH_500K, 1, 1, 0 },
		{ 25000000, RTSX_SSC_DEPTH_500K, 0, 1, 0 },
		{ 50000000, RTSX_SSC_DEPTH_1M, 0, 1, 0 },
		{ 100000000, RTSX_SSC_DEPTH_2M, 0, 0, 1 },
		{ 208000000, RTSX_SSC_DEPTH_2M, 0, 0, 1 },
	};

	model_set_up(device, pattern);
	pcr = model_pcr;

	step("init_chip");
	result("init_chip", rtsx_pci_init_chip(pcr));
	state();
	if (pcr->num_slots > 0)
		pcr->slots[RTSX_SD_CARD].card_event = model_sd_event;
	if (pcr->num_slots > 1)
		pcr->slots[RTSX_MS_CARD].card_event = model_ms_event;

	step("start_run");
	rtsx_pci_start_run(pcr);

	step("exclusive_check");
	result("sd", rtsx_pci_card_exclusive_check(pcr, RTSX_SD_CARD));
	result("ms", rtsx_pci_card_exclusive_check(pcr, RTSX_MS_CARD));

	step("sd_power_on");
	result("pull_enable", rtsx_pci_card_pull_ctl_enable(pcr, RTSX_SD_CARD));
	result("power_on", rtsx_pci_card_power_on(pcr, RTSX_SD_CARD));

	step("switch_clock");
	for (i = 0; i < (int)ARRAY_SIZE(clocks); i++)
		result("switch_clock", rtsx_pci_switch_clock(pcr, clocks[i][0], clocks[i][1],
			clocks[i][2], clocks[i][3], clocks[i][4]));

	step("switch_voltage");
	result("1v8", rtsx_pci_switch_output_voltage(pcr, OUTPUT_1V8));
	result("3v3", rtsx_pci_switch_output_voltage(pcr, OUTPUT_3V3));

	step("ppbuf");
	for (i = 0; i < 16; i++)
		buffer[i] = (u8)(i * 17 + 1);
	result("write_ppbuf", rtsx_pci_write_ppbuf(pcr, buffer, 16));
	result("read_ppbuf", rtsx_pci_read_ppbuf(pcr, buffer, 16));
	for (i = 0; i < 16; i++)
		fprintf(model_out, "%02x%s", buffer[i], i == 15 ? "\n" : " ");

	step("phy");
	result("write_phy", rtsx_pci_write_phy_register(pcr, 0x1E, 0xBEEF));
	result("read_phy", rtsx_pci_read_phy_register(pcr, 0x1E, (u16 *)buffer));
	fprintf(model_out, "PHY %04x\n", buffer[0] | (buffer[1] << 8));

	step("sd_power_off");
	result("power_off", rtsx_pci_card_power_off(pcr, RTSX_SD_CARD));
	result("pull_disable", rtsx_pci_card_pull_ctl_disable(pcr, RTSX_SD_CARD));

	/* The chips without a memory stick slot have no tables for it. */
	step("ms_pull");
	if (pcr->ms_pull_ctl_enable_tbl && pcr->ms_pull_ctl_disable_tbl) {
		result("pull_enable", rtsx_pci_card_pull_ctl_enable(pcr, RTSX_MS_CARD));
		result("pull_disable", rtsx_pci_card_pull_ctl_disable(pcr, RTSX_MS_CARD));
	}

	step("leds");
	if (pcr->ops->turn_on_led)
		result("turn_on_led", pcr->ops->turn_on_led(pcr));
	if (pcr->ops->turn_off_led)
		result("turn_off_led", pcr->ops->turn_off_led(pcr));
	if (pcr->ops->enable_auto_blink)
		result("enable_auto_blink", pcr->ops->enable_auto_blink(pcr));
	if (pcr->ops->disable_auto_blink)
		result("disable_auto_blink", pcr->ops->disable_auto_blink(pcr));

	step("card_removed");
	card_change(0, SD_INT);
	fprintf(model_out, "CARD_EXIST %x\n", pcr->card_exist);
	step("card_inserted");
	card_change(SD_EXIST, SD_INT);
	fprintf(model_out, "CARD_EXIST %x\n", pcr->card_exist);
	result("card_exist", rtsx_pci_card_exist(pcr));

	step("ocp");
	rtsx_pci_enable_ocp(pcr);
	result("get_ocpstat", rtsx_pci_get_ocpstat(pcr, &value));
	fprintf(model_out, "OCPSTAT %02x\n", value);
	model_bipr |= SD_OC_INT;
	model_raise();
	rtsx_pci_clear_ocpstat(pcr);
	rtsx_pci_disable_ocp(pcr);

	step("complete_unfinished");
	rtsx_pci_complete_unfinished_transfer(pcr);

	step("idle");
	pcr->state = PDEV_STAT_IDLE;
	if (pcr->ops->disable_auto_blink)
		pcr->ops->disable_auto_blink(pcr);
	if (pcr->ops->turn_off_led)
		pcr->ops->turn_off_led(pcr);
	rtsx_pm_power_saving(pcr);
	step("run_again");
	rtsx_pci_start_run(pcr);

	step("suspend");
	rtsx_pci_power_off(pcr, HOST_ENTER_S3, false);
	step("resume");
	rtsx_pci_write_register(pcr, HOST_SLEEP_STATE, 0x03, 0x00);
	result("init_hw", rtsx_pci_init_hw(pcr));

	step("runtime_suspend");
	rtsx_pci_power_off(pcr, HOST_ENTER_S3, true);
	step("end");
	state();
}

int main(int argc, char **argv)
{
	unsigned int device;
	int pattern;

	if (argc != 4) {
		fprintf(stderr, "usage: %s DEVICE-ID (hex) zero|pattern OUTPUT\n", argv[0]);
		return 2;
	}
	device = (unsigned int)strtoul(argv[1], NULL, 16);
	pattern = strcmp(argv[2], "pattern") == 0;
	model_out = fopen(argv[3], "w");
	if (!model_out) {
		perror(argv[3]);
		return 1;
	}
	run(device, pattern);
	fclose(model_out);
	return 0;
}
