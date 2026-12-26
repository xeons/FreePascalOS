/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The reader model of the golden harnesses (harness.c, harness-sdmmc.c;
 * the rules are harness.c's), included after rtsx_pcr.c.
 */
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

/*
 * The slot's card, when model_card is set (harness-sdmmc.c): a command
 * run that starts SD_TRANSFER ends the transfer at once (END and IDLE),
 * except a DMA one (SD_TM_AUTO_READ_2, or SD_TM_AUTO_WRITE_3 from the
 * ring buffer), which waits for HDBCTLR: the run's rest goes on then,
 * the ADMA table at HDBAR logged, DATA_DONE_INT with TRANS_OK_INT.
 * The response is the command's own index and argument (SD_CMD0's
 * start bits cleared); an R2's the ping-pong buffer as it is.
 */
static int model_card;
static int model_parked;
static unsigned int model_parked_index, model_parked_count, model_parked_results;
static u64 model_parked_address;

static void model_continue_run(void)
{
	u8 *buffer = model_resv + (model_parked_address - MODEL_DMA_BASE);
	int failed = 0;

	model_parked = 0;
	while (model_parked_index < model_parked_count && !failed) {
		u32 entry;
		unsigned int type, addr;
		u8 mask, data, now;

		memcpy(&entry, buffer + model_parked_index * 4, 4);
		model_parked_index++;
		type = entry >> 30;
		addr = (entry >> 16) & 0x3FFF;
		mask = (entry >> 8) & 0xFF;
		data = entry & 0xFF;
		switch (type) {
		case WRITE_REG_CMD:
			fprintf(model_out, "CMD W %04x %02x %02x\n", addr, mask, data);
			model_reg_write(addr, mask, data);
			if (model_card && addr == (SD_TRANSFER & 0x3FFF) && (data & SD_TRANSFER_START)) {
				u8 mode = data & 0x0F;

				model_regs[addr] &= ~(SD_TRANSFER_END | SD_STAT_IDLE | SD_TRANSFER_ERR);
				/* The response: the command's index and argument back. */
				model_regs[SD_CMD0 & 0x3FFF] &= 0x3F;
				if (mode == SD_TM_AUTO_READ_2 || (mode == SD_TM_AUTO_WRITE_3 &&
				    !(model_regs[CARD_DATA_SOURCE & 0x3FFF] & PINGPONG_BUFFER))) {
					model_parked = 1;
					return;
				}
				model_regs[addr] |= SD_TRANSFER_END | SD_STAT_IDLE;
			}
			break;
		case READ_REG_CMD:
			now = model_regs[addr];
			fprintf(model_out, "CMD R %04x = %02x\n", addr, now);
			buffer[model_parked_results++] = now;
			break;
		case CHECK_REG_CMD:
			now = model_regs[addr];
			fprintf(model_out, "CMD C %04x %02x %02x = %02x\n", addr, mask, data, now);
			buffer[model_parked_results++] = now;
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

static void model_run_commands(u32 control)
{
	unsigned int count = (control & 0x00FFFFFF) / 4;
	u64 address = mmio32(RTSX_HCBAR);

	if (address < MODEL_DMA_BASE || address + count * 4 > MODEL_DMA_BASE + sizeof(model_resv)) {
		fprintf(model_out, "CMD fault %08llx\n", (unsigned long long)address);
		return;
	}
	model_parked_address = address;
	model_parked_count = count;
	model_parked_index = 0;
	model_parked_results = 0;
	model_continue_run();
}

static void model_trigger_dma(u32 control)
{
	u64 table = mmio32(RTSX_HDBAR);
	int i;

	(void)control;
	for (i = 0; i < 64; i++) {
		u64 entry;

		if (table < MODEL_DMA_BASE || table + i * 8 + 8 > MODEL_DMA_BASE + sizeof(model_resv)) {
			fprintf(model_out, "DMA fault %08llx\n", (unsigned long long)table);
			break;
		}
		memcpy(&entry, model_resv + (table - MODEL_DMA_BASE) + i * 8, 8);
		fprintf(model_out, "DMA %016llx\n", (unsigned long long)entry);
		if (entry & RTSX_SG_END)
			break;
	}
	if (!model_parked) {
		model_bipr |= TRANS_FAIL_INT;
		model_raise();
		return;
	}
	model_regs[SD_TRANSFER & 0x3FFF] |= SD_TRANSFER_END | SD_STAT_IDLE;
	model_bipr |= DATA_DONE_INT;
	model_continue_run();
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
	case RTSX_HDBCTLR:
		set_mmio32(off, v);
		if (v & TRIG_DMA)
			model_trigger_dma(v);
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

