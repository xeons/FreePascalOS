/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The golden side of the SD host's replay (make rtsx-pci-replay-test):
 * Linux 7.3.7's drivers/mmc/host/rtsx_pci_sdmmc.c, included with
 * rtsx_pcr.c, over the reader model (model.inc) with its card on: the
 * host set up as rtsx_pci_sdmmc_drv_probe does, then the ios changes
 * and requests the MMC core makes bringing an SD card up to SDR104
 * and moving blocks, the voltage switch, tuning at SDR104, SDR50 and
 * DDR50, the write-protect, card detect and busy checks, power off.
 * The Pascal side (TestSdmmcAgainstLinux) does the same through
 * RtsxPci.Sdmmc's TMmcHost operations.
 */
#define CONFIG_PM 1
#include "rtsx_pcr.c"
#include "model.inc"
#include "rtsx_pci_sdmmc.c"

static struct mmc_host *model_mmc;
static struct mmc_card model_mmc_card;
static struct platform_device model_pdev;
static u8 model_data[524288];
/* Where RtsxPci.Sdmmc's bounce buffer is for the device: the second DMA
   buffer of the model (after the reserved buffer and a page). */
#define MODEL_BOUNCE_ADDRESS (MODEL_DMA_BASE + 0x2000)

void model_request_done(struct mmc_host *host, struct mmc_request *mrq)
{
	(void)host;
	(void)mrq;
}

size_t model_sg_copy(struct scatterlist *sg, void *buf, size_t len, int to_sg)
{
	(void)sg;
	if (to_sg)
		memcpy(model_data, buf, len);
	else
		memcpy(buf, model_data, len);
	return len;
}

static void sd_event(struct platform_device *p)
{
	(void)p;
	fprintf(model_out, "EVENT sd\n");
}

static void step(const char *name)
{
	fprintf(model_out, "STEP %s\n", name);
}

static void set_ios(unsigned char power, unsigned int clock, unsigned char width, unsigned char timing)
{
	model_mmc->ios.power_mode = power;
	model_mmc->ios.clock = clock;
	model_mmc->ios.bus_width = width;
	model_mmc->ios.timing = timing;
	sdmmc_set_ios(model_mmc, &model_mmc->ios);
}

/* mmc_power_up and mmc_power_off as the core makes them. */
static void power_up(unsigned int clock)
{
	set_ios(MMC_POWER_UP, model_mmc->ios.clock, MMC_BUS_WIDTH_1, MMC_TIMING_LEGACY);
	model_mmc->ios.signal_voltage = MMC_SIGNAL_VOLTAGE_330;
	fprintf(model_out, "RESULT switch_voltage = %d\n",
		sdmmc_switch_voltage(model_mmc, &model_mmc->ios));
	set_ios(MMC_POWER_ON, clock, MMC_BUS_WIDTH_1, MMC_TIMING_LEGACY);
}

static void request(u32 opcode, u32 arg, unsigned int flags, unsigned int blocks, unsigned int blksz, int read,
	int stop)
{
	struct mmc_command cmd = { 0 }, stop_cmd = { 0 };
	struct mmc_data data = { 0 };
	struct mmc_request mrq = { 0 };
	struct scatterlist sg = { 0 };
	unsigned int i;

	cmd.opcode = opcode;
	cmd.arg = arg;
	cmd.flags = flags;
	mrq.cmd = &cmd;
	if (blocks) {
		for (i = 0; i < blocks * blksz; i++)
			model_data[i] = (u8)(i * 3 + opcode);
		data.blocks = blocks;
		data.blksz = blksz;
		data.flags = read ? MMC_DATA_READ : MMC_DATA_WRITE;
		data.sg = &sg;
		data.sg_len = 1;
		sg.dma_address = MODEL_BOUNCE_ADDRESS;
		sg.length = blocks * blksz;
		cmd.data = &data;
		mrq.data = &data;
		if (stop) {
			stop_cmd.opcode = MMC_STOP_TRANSMISSION;
			stop_cmd.flags = read ? MMC_RSP_R1 : MMC_RSP_R1B;
			mrq.stop = &stop_cmd;
			data.stop = &stop_cmd;
		}
	}
	sdmmc_request(model_mmc, &mrq);
	fprintf(model_out, "REQ %u err=%d resp=%08x %08x %08x %08x stop_err=%d\n", opcode, cmd.error,
		cmd.resp[0], cmd.resp[1], cmd.resp[2], cmd.resp[3], stop_cmd.error);
}

static void run(unsigned int device)
{
	struct rtsx_pcr *pcr;
	struct realtek_pci_sdmmc *host;
	FILE *log = model_out;
	unsigned int i;

	model_set_up(device, 0);
	pcr = model_pcr;
	/* The PCR's own start is the other replay's. */
	model_out = fopen("/dev/null", "w");
	rtsx_pci_init_chip(pcr);
	fclose(model_out);
	model_out = log;
	model_card = 1;
	model_regs[PPBUF_BASE2 & 0x3FFF] = 0x3F;
	for (i = 1; i < 16; i++)
		model_regs[(PPBUF_BASE2 & 0x3FFF) + i] = (u8)(i * 0x11 + 0x05);

	/* rtsx_pci_sdmmc_drv_probe. */
	model_mmc = calloc(1, sizeof(*model_mmc));
	host = mmc_priv(model_mmc);
	host->pcr = pcr;
	model_mmc->ios.power_delay_ms = 5;
	host->mmc = model_mmc;
	host->pdev = &model_pdev;
	host->cookie = -1;
	host->prev_power_state = MMC_POWER_OFF;
	INIT_WORK(&host->work, sd_request);
	pcr->slots[RTSX_SD_CARD].p_dev = &model_pdev;
	pcr->slots[RTSX_SD_CARD].card_event = sd_event;
	realtek_init_host(host);
	model_mmc_card.host = model_mmc;
	model_mmc->card = &model_mmc_card;
	fprintf(model_out, "HOST caps=%x caps2=%x f_min=%u f_max=%u ocr=%x current_330=%u current_180=%u max_req=%u\n",
		model_mmc->caps & (MMC_CAP_4_BIT_DATA | MMC_CAP_SD_HIGHSPEED | MMC_CAP_MMC_HIGHSPEED |
			MMC_CAP_8_BIT_DATA | MMC_CAP_UHS_SDR12 | MMC_CAP_UHS_SDR25 | MMC_CAP_UHS_SDR50 |
			MMC_CAP_UHS_SDR104 | MMC_CAP_UHS_DDR50),
		model_mmc->caps2 & (MMC_CAP2_FULL_PWR_CYCLE | MMC_CAP2_NO_WRITE_PROTECT | MMC_CAP2_NO_MMC),
		model_mmc->f_min, model_mmc->f_max, model_mmc->ocr_avail, model_mmc->max_current_330,
		model_mmc->max_current_180, model_mmc->max_req_size);

	step("power_up");
	power_up(400000);
	step("identify");
	request(0, 0, MMC_RSP_NONE, 0, 0, 0, 0);
	request(8, 0x1AA, MMC_RSP_R7, 0, 0, 0, 0);
	request(55, 0, MMC_RSP_R1, 0, 0, 0, 0);
	request(41, 0x51FF8000, MMC_RSP_R3, 0, 0, 0, 0);
	request(11, 0, MMC_RSP_R1, 0, 0, 0, 0);
	request(2, 0, MMC_RSP_R2, 0, 0, 0, 0);
	request(3, 0, MMC_RSP_R6, 0, 0, 0, 0);
	request(9, 0x12340000, MMC_RSP_R2, 0, 0, 0, 0);
	request(7, 0x12340000, MMC_RSP_R1B, 0, 0, 0, 0);
	step("card_checks");
	fprintf(model_out, "RESULT get_ro = %d\n", sdmmc_get_ro(model_mmc));
	fprintf(model_out, "RESULT get_cd = %d\n", sdmmc_get_cd(model_mmc));
	fprintf(model_out, "RESULT card_busy = %d\n", sdmmc_card_busy(model_mmc) != 0);
	step("short_data");
	request(55, 0x12340000, MMC_RSP_R1, 0, 0, 0, 0);
	request(51, 0, MMC_RSP_R1, 1, 8, 1, 0);
	request(6, 0x00FFFFF1, MMC_RSP_R1, 1, 64, 1, 0);
	step("bus");
	request(55, 0x12340000, MMC_RSP_R1, 0, 0, 0, 0);
	request(6, 2, MMC_RSP_R1, 0, 0, 0, 0);
	set_ios(MMC_POWER_ON, 400000, MMC_BUS_WIDTH_4, MMC_TIMING_LEGACY);
	step("voltage");
	model_mmc->ios.signal_voltage = MMC_SIGNAL_VOLTAGE_180;
	fprintf(model_out, "RESULT switch_voltage = %d\n", sdmmc_switch_voltage(model_mmc, &model_mmc->ios));
	fprintf(model_out, "RESULT card_busy = %d\n", sdmmc_card_busy(model_mmc) != 0);
	step("sdr104");
	set_ios(MMC_POWER_ON, 208000000, MMC_BUS_WIDTH_4, MMC_TIMING_UHS_SDR104);
	fprintf(model_out, "RESULT execute_tuning = %d\n", sdmmc_execute_tuning(model_mmc, MMC_SEND_TUNING_BLOCK));
	step("blocks");
	request(17, 0, MMC_RSP_R1, 1, 512, 1, 0);
	request(18, 8, MMC_RSP_R1, 4, 512, 1, 1);
	request(24, 16, MMC_RSP_R1, 1, 512, 0, 0);
	request(25, 24, MMC_RSP_R1, 4, 512, 0, 1);
	request(13, 0x12340000, MMC_RSP_R1, 0, 0, 0, 0);
	step("sdr50");
	set_ios(MMC_POWER_ON, 100000000, MMC_BUS_WIDTH_4, MMC_TIMING_UHS_SDR50);
	fprintf(model_out, "RESULT execute_tuning = %d\n", sdmmc_execute_tuning(model_mmc, MMC_SEND_TUNING_BLOCK));
	step("ddr50");
	set_ios(MMC_POWER_ON, 50000000, MMC_BUS_WIDTH_4, MMC_TIMING_UHS_DDR50);
	fprintf(model_out, "RESULT execute_tuning = %d\n", sdmmc_execute_tuning(model_mmc, MMC_SEND_TUNING_BLOCK));
	request(17, 4, MMC_RSP_R1, 1, 512, 1, 0);
	step("high_speed");
	set_ios(MMC_POWER_ON, 50000000, MMC_BUS_WIDTH_4, MMC_TIMING_SD_HS);
	request(18, 32, MMC_RSP_R1, 2, 512, 1, 1);
	step("power_off");
	set_ios(MMC_POWER_OFF, 0, MMC_BUS_WIDTH_1, MMC_TIMING_LEGACY);
	step("power_up_again");
	power_up(400000);
	request(0, 0, MMC_RSP_NONE, 0, 0, 0, 0);
	step("card_gone");
	model_bipr &= ~SD_EXIST;
	request(13, 0x12340000, MMC_RSP_R1, 0, 0, 0, 0);
	fprintf(model_out, "RESULT get_cd = %d\n", sdmmc_get_cd(model_mmc));
	step("end");
}

int main(int argc, char **argv)
{
	unsigned int device;

	if (argc != 3) {
		fprintf(stderr, "usage: %s DEVICE-ID (hex) OUTPUT\n", argv[0]);
		return 2;
	}
	device = (unsigned int)strtoul(argv[1], NULL, 16);
	model_out = fopen(argv[2], "w");
	if (!model_out) {
		perror(argv[2]);
		return 1;
	}
	run(device);
	fclose(model_out);
	return 0;
}
