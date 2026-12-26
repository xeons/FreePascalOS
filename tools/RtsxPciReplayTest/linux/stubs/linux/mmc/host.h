/*
 * The replay harness: include/linux/mmc/host.h and core.h as far as
 * rtsx_pci_sdmmc.c uses them (the values are Linux 7.3.7's).
 */
#include "kstub.h"
#ifndef KSTUB_MMC_HOST_H
#define KSTUB_MMC_HOST_H

#define MMC_RSP_PRESENT (1 << 0)
#define MMC_RSP_136 (1 << 1)
#define MMC_RSP_CRC (1 << 2)
#define MMC_RSP_BUSY (1 << 3)
#define MMC_RSP_OPCODE (1 << 4)
#define MMC_RSP_NONE (0)
#define MMC_RSP_R1 (MMC_RSP_PRESENT | MMC_RSP_CRC | MMC_RSP_OPCODE)
#define MMC_RSP_R1B (MMC_RSP_PRESENT | MMC_RSP_CRC | MMC_RSP_OPCODE | MMC_RSP_BUSY)
#define MMC_RSP_R2 (MMC_RSP_PRESENT | MMC_RSP_136 | MMC_RSP_CRC)
#define MMC_RSP_R3 (MMC_RSP_PRESENT)
#define MMC_RSP_R6 (MMC_RSP_PRESENT | MMC_RSP_CRC | MMC_RSP_OPCODE)
#define MMC_RSP_R7 (MMC_RSP_PRESENT | MMC_RSP_CRC | MMC_RSP_OPCODE)
#define MMC_RSP_SPI_R1 0
#define MMC_RSP_SPI_R1B 0
#define MMC_CMD_AC 0
#define mmc_resp_type(cmd) ((cmd)->flags & (MMC_RSP_PRESENT | MMC_RSP_136 | MMC_RSP_CRC | MMC_RSP_BUSY | MMC_RSP_OPCODE))
#define MMC_DATA_WRITE BIT(8)
#define MMC_DATA_READ BIT(9)

#define MMC_POWER_OFF 0
#define MMC_POWER_UP 1
#define MMC_POWER_ON 2
#define MMC_BUS_WIDTH_1 0
#define MMC_BUS_WIDTH_4 2
#define MMC_BUS_WIDTH_8 3
#define MMC_TIMING_LEGACY 0
#define MMC_TIMING_MMC_HS 1
#define MMC_TIMING_SD_HS 2
#define MMC_TIMING_UHS_SDR12 3
#define MMC_TIMING_UHS_SDR25 4
#define MMC_TIMING_UHS_SDR50 5
#define MMC_TIMING_UHS_SDR104 6
#define MMC_TIMING_UHS_DDR50 7
#define MMC_TIMING_MMC_DDR52 8
#define MMC_SIGNAL_VOLTAGE_330 0
#define MMC_SIGNAL_VOLTAGE_180 1
#define MMC_VDD_165_195 0x00000080
#define MMC_VDD_32_33 0x00100000
#define MMC_VDD_33_34 0x00200000

#define MMC_CAP_4_BIT_DATA (1 << 0)
#define MMC_CAP_MMC_HIGHSPEED (1 << 1)
#define MMC_CAP_SD_HIGHSPEED (1 << 2)
#define MMC_CAP_8_BIT_DATA (1 << 6)
#define MMC_CAP_AGGRESSIVE_PM (1 << 7)
#define MMC_CAP_BUS_WIDTH_TEST (1 << 15)
#define MMC_CAP_UHS_SDR12 (1 << 16)
#define MMC_CAP_UHS_SDR25 (1 << 17)
#define MMC_CAP_UHS_SDR50 (1 << 18)
#define MMC_CAP_UHS_SDR104 (1 << 19)
#define MMC_CAP_UHS_DDR50 (1 << 20)
#define MMC_CAP_1_8V_DDR (1 << 12)
#define MMC_CAP2_NO_PRESCAN_POWERUP (1 << 14)
#define MMC_CAP2_FULL_PWR_CYCLE (1 << 2)
#define MMC_CAP2_NO_WRITE_PROTECT (1 << 18)
#define MMC_CAP2_NO_SDIO (1 << 19)
#define MMC_CAP2_NO_MMC (1 << 22)
#define MMC_CAP2_SD_EXP (1 << 7)
#define MMC_CAP2_SD_EXP_1_2V (1 << 8)

struct mmc_ios {
	unsigned int clock;
	unsigned short vdd;
	unsigned int power_delay_ms;
	unsigned char bus_mode;
	unsigned char chip_select;
	unsigned char power_mode;
	unsigned char bus_width;
	unsigned char timing;
	unsigned char signal_voltage;
	unsigned char drv_type;
	bool enhanced_strobe;
};

struct mmc_data;
struct mmc_request;

struct mmc_command {
	u32 opcode;
	u32 arg;
	u32 resp[4];
	unsigned int flags;
	unsigned int busy_timeout;
	struct mmc_data *data;
	struct mmc_request *mrq;
	int error;
};

struct mmc_data {
	unsigned int blksz;
	unsigned int blocks;
	unsigned int blk_addr;
	int error;
	unsigned int flags;
	unsigned int bytes_xfered;
	struct mmc_command *stop;
	struct mmc_request *mrq;
	unsigned int sg_len;
	int sg_count;
	struct scatterlist *sg;
	s32 host_cookie;
};

struct mmc_request {
	struct mmc_command *sbc;
	struct mmc_command *cmd;
	struct mmc_data *data;
	struct mmc_command *stop;
};

struct mmc_host;
struct mmc_card {
	struct mmc_host *host;
};

struct mmc_host_ops {
	void (*post_req)(struct mmc_host *, struct mmc_request *, int);
	void (*pre_req)(struct mmc_host *, struct mmc_request *);
	void (*request)(struct mmc_host *, struct mmc_request *);
	void (*set_ios)(struct mmc_host *, struct mmc_ios *);
	int (*get_ro)(struct mmc_host *);
	int (*get_cd)(struct mmc_host *);
	int (*start_signal_voltage_switch)(struct mmc_host *, struct mmc_ios *);
	int (*card_busy)(struct mmc_host *);
	int (*execute_tuning)(struct mmc_host *, u32);
	int (*init_sd_express)(struct mmc_host *, struct mmc_ios *);
};

struct mmc_host {
	struct device *parent;
	const struct mmc_host_ops *ops;
	unsigned int f_min;
	unsigned int f_max;
	u32 ocr_avail;
	u32 caps;
	u32 caps2;
	unsigned int max_current_330;
	unsigned int max_current_300;
	unsigned int max_current_180;
	unsigned int max_segs;
	unsigned int max_seg_size;
	unsigned int max_blk_size;
	unsigned int max_blk_count;
	unsigned int max_req_size;
	struct mmc_ios ios;
	struct mmc_card *card;
	unsigned long private[64] __attribute__((aligned(16)));
};

static inline void *mmc_priv(struct mmc_host *host) { return (void *)host->private; }
static inline const char *mmc_hostname(struct mmc_host *host) { (void)host; return "mmc0"; }
static inline int mmc_card_uhs(struct mmc_card *card)
{
	return card->host->ios.timing >= MMC_TIMING_UHS_SDR12 && card->host->ios.timing <= MMC_TIMING_UHS_DDR50;
}
void model_request_done(struct mmc_host *host, struct mmc_request *mrq);
#define mmc_request_done(h, m) model_request_done(h, m)
#define mmc_detect_change(h, d) do { } while (0)
#define devm_mmc_alloc_host(d, s) NULL
#define mmc_add_host(m) 0
#define mmc_remove_host(m) do { } while (0)
#define platform_get_drvdata(p) ((p)->dev.driver_data)
#define platform_set_drvdata(p, d) ((p)->dev.driver_data = (d))
#define module_platform_driver(x)
struct platform_device_id {
	const char *name;
};
struct platform_driver {
	int (*probe)(struct platform_device *);
	void (*remove)(struct platform_device *);
	const struct platform_device_id *id_table;
	struct { const char *name; int probe_type; } driver;
};
#define PROBE_PREFER_ASYNCHRONOUS 1
#define INIT_WORK(w, f) ((w)->func = (f))
#define schedule_work(w) ((w)->func(w))
#define cancel_work_sync(w) do { } while (0)
#define flush_work(w) do { } while (0)
#define sg_copy_from_buffer(sg, n, buf, len) model_sg_copy(sg, buf, len, 1)
#define sg_copy_to_buffer(sg, n, buf, len) model_sg_copy(sg, buf, len, 0)
size_t model_sg_copy(struct scatterlist *sg, void *buf, size_t len, int to_sg);
#define pm_runtime_no_callbacks(d) do { } while (0)
#define pm_runtime_set_active(d) do { } while (0)
#define pm_runtime_enable(d) do { } while (0)
#define pm_runtime_disable(d) do { } while (0)
#define pm_runtime_set_autosuspend_delay(d, t) do { } while (0)
#define pm_runtime_mark_last_busy(d) do { } while (0)
#define pm_runtime_use_autosuspend(d) do { } while (0)
#define pm_runtime_dont_use_autosuspend(d) do { } while (0)
#endif
