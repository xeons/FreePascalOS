/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The replay harness's kernel: what Linux 7.3.7's
 * drivers/misc/cardreader (rtsx_pcr.c and the chip files) use of the
 * kernel, on the build machine. Register and configuration accesses,
 * delays and the card detect work go to the model (model.c); locks,
 * runtime power management, module and probe plumbing do nothing.
 */
#ifndef KSTUB_H
#define KSTUB_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t s8;
typedef int16_t s16;
typedef int32_t s32;
typedef int64_t s64;
typedef u64 dma_addr_t;
typedef unsigned int gfp_t;
typedef int irqreturn_t;

#define __iomem
#define __maybe_unused __attribute__((unused))
#define __always_unused __attribute__((unused))
#define __force
#define likely(x) (x)
#define unlikely(x) (x)
#define fallthrough __attribute__((fallthrough))
#define BIT(n) (1UL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (8 * sizeof(unsigned long) - 1 - (h))))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define container_of(ptr, type, member) ((type *)((char *)(ptr) - offsetof(type, member)))
#define WARN_ON(x) (x)

#define EPERM 1
#define ENOENT 2
#define EIO 5
#define ENXIO 6
#define ENOMEM 12
#define EBUSY 16
#define ENODEV 19
#define EINVAL 22
#define ETIMEDOUT 110
#define EILSEQ 84
#define ENOMEDIUM 123

#define GFP_KERNEL 0
#define GFP_NOIO 0
#define IRQ_NONE 0
#define IRQ_HANDLED 1
#define IRQF_SHARED 0x80
#define KBUILD_MODNAME "rtsx_pci"

#define MODULE_LICENSE(x)
#define MODULE_AUTHOR(x)
#define MODULE_DESCRIPTION(x)
#define MODULE_DEVICE_TABLE(a, b)
#define MODULE_PARM_DESC(a, b)
#define EXPORT_SYMBOL_GPL(x)
#define EXPORT_SYMBOL(x)
#define module_param(a, b, c)
#define module_pci_driver(x)

#define dev_dbg(dev, ...) do { } while (0)
#define dev_err(dev, ...) do { } while (0)
#define dev_info(dev, ...) do { } while (0)
#define dev_warn(dev, ...) do { } while (0)
#define pr_debug(...) do { } while (0)
#define pr_err(...) do { } while (0)

struct device {
	void *driver_data;
	void *platform_data;
};

struct pci_bus {
	int number;
};

struct pci_dev {
	unsigned short vendor;
	unsigned short device;
	unsigned short subsystem_vendor;
	unsigned short subsystem_device;
	unsigned int devfn;
	unsigned int irq;
	struct pci_bus *bus;
	struct device dev;
};

struct pci_device_id {
	unsigned int vendor, device, subvendor, subdevice, class, class_mask;
	unsigned long driver_data;
};

#define PCI_ANY_ID (~0)
#define PCI_DEVICE(vend, dev) .vendor = (vend), .device = (dev), .subvendor = PCI_ANY_ID, .subdevice = PCI_ANY_ID
#define PCI_CLASS_OTHERS 0xff
#define PCI_VENDOR_ID_LENOVO 0x17aa

struct dev_pm_ops {
	int dummy;
};
#define SET_SYSTEM_SLEEP_PM_OPS(a, b)
#define SET_RUNTIME_PM_OPS(a, b, c)
#define SIMPLE_DEV_PM_OPS(name, a, b) static const struct dev_pm_ops name
#define pm_ptr(x) (x)
#define pm_sleep_ptr(x) (x)

struct pci_driver {
	const char *name;
	const struct pci_device_id *id_table;
	int (*probe)(struct pci_dev *, const struct pci_device_id *);
	void (*remove)(struct pci_dev *);
	struct { const struct dev_pm_ops *pm; } driver;
	void (*shutdown)(struct pci_dev *);
};

struct mfd_cell {
	const char *name;
	void *platform_data;
	size_t pdata_size;
};

struct platform_device {
	struct device dev;
};

struct scatterlist {
	dma_addr_t dma_address;
	unsigned int length;
};
#define for_each_sg(sglist, sg, nr, i) for ((i) = 0, (sg) = (sglist); (i) < (nr); (i)++, (sg)++)
#define sg_dma_address(sg) ((sg)->dma_address)
#define sg_dma_len(sg) ((sg)->length)

enum dma_data_direction { DMA_BIDIRECTIONAL = 0, DMA_TO_DEVICE = 1, DMA_FROM_DEVICE = 2, DMA_NONE = 3 };
#define DMA_BIT_MASK(n) (((n) == 64) ? ~0ULL : ((1ULL << (n)) - 1))

typedef int spinlock_t;
struct mutex {
	int dummy;
};
struct completion {
	int done;
};
struct work_struct {
	void (*func)(struct work_struct *);
};
struct delayed_work {
	struct work_struct work;
};
struct idr {
	int dummy;
};
#define DEFINE_IDR(name) struct idr name
#define DEFINE_SPINLOCK(name) spinlock_t name

#define spin_lock_init(l) do { } while (0)
#define spin_lock(l) do { } while (0)
#define spin_unlock(l) do { } while (0)
#define spin_lock_irq(l) do { } while (0)
#define spin_unlock_irq(l) do { } while (0)
#define spin_lock_irqsave(l, f) do { (void)(f); } while (0)
#define spin_unlock_irqrestore(l, f) do { (void)(f); } while (0)
#define mutex_init(m) do { } while (0)
#define mutex_lock(m) do { } while (0)
#define mutex_unlock(m) do { } while (0)

static inline void init_completion(struct completion *c) { c->done = 0; }
static inline void complete(struct completion *c) { c->done = 1; }
/* The model raises the interrupt (and the ISR runs) inside the register
   write that starts the command, so the completion is done or never. */
static inline long wait_for_completion_interruptible_timeout(struct completion *c, unsigned long timeout)
{
	(void)timeout;
	return c->done ? 1 : 0;
}

#define INIT_DELAYED_WORK(w, f) ((w)->work.func = (f))
#define to_delayed_work(w) container_of(w, struct delayed_work, work)
void model_schedule_delayed_work(struct delayed_work *work, unsigned long delay);
#define schedule_delayed_work(w, d) model_schedule_delayed_work(w, d)
#define cancel_delayed_work_sync(w) do { } while (0)
#define cancel_delayed_work(w) do { } while (0)
#define msecs_to_jiffies(m) (m)

/* The model: register, configuration and delay accesses, logged. */
u32 model_ioread32(const volatile void __iomem *addr);
u16 model_ioread16(const volatile void __iomem *addr);
u8 model_ioread8(const volatile void __iomem *addr);
void model_iowrite32(u32 value, volatile void __iomem *addr);
void model_iowrite16(u16 value, volatile void __iomem *addr);
void model_iowrite8(u8 value, volatile void __iomem *addr);
#define ioread32(a) model_ioread32(a)
#define ioread16(a) model_ioread16(a)
#define ioread8(a) model_ioread8(a)
#define iowrite32(v, a) model_iowrite32(v, a)
#define iowrite16(v, a) model_iowrite16(v, a)
#define iowrite8(v, a) model_iowrite8(v, a)

int model_config_read(struct pci_dev *dev, int where, int width, u32 *value);
int model_config_write(struct pci_dev *dev, int where, int width, u32 value);
void model_delay(unsigned long microseconds);

static inline int pci_read_config_byte(struct pci_dev *dev, int where, u8 *val)
{
	u32 v;
	int r = model_config_read(dev, where, 1, &v);
	*val = (u8)v;
	return r;
}
static inline int pci_read_config_word(struct pci_dev *dev, int where, u16 *val)
{
	u32 v;
	int r = model_config_read(dev, where, 2, &v);
	*val = (u16)v;
	return r;
}
static inline int pci_read_config_dword(struct pci_dev *dev, int where, u32 *val)
{
	return model_config_read(dev, where, 4, val);
}
static inline int pci_write_config_byte(struct pci_dev *dev, int where, u8 val)
{
	return model_config_write(dev, where, 1, val);
}
static inline int pci_write_config_word(struct pci_dev *dev, int where, u16 val)
{
	return model_config_write(dev, where, 2, val);
}
static inline int pci_write_config_dword(struct pci_dev *dev, int where, u32 val)
{
	return model_config_write(dev, where, 4, val);
}

/* The model's PCI Express capability is at 0x40 (pci_pcie_cap). */
#define MODEL_EXPRESS_CAPABILITY 0x40
#define PCI_EXP_DEVCTL 0x08
#define PCI_EXP_LNKCTL 0x10
#define PCI_EXP_LNKCTL_ASPMC 0x0003
#define PCI_EXP_LNKCTL_ASPM_L0S 0x0001
#define PCI_EXP_LNKCTL_ASPM_L1 0x0002
#define PCI_EXP_LNKCTL_CLKREQ_EN 0x0100
#define PCI_EXP_DEVCTL2 0x28
#define PCI_EXP_DEVCTL2_LTR_EN 0x0400
#define PCI_EXP_LNKCTL2 0x30
#define PCI_EXP_LNKCTL2_TLS 0x000f
#define PCI_EXP_LNKCTL2_TLS_2_5GT 0x0001
#define PCI_EXP_LNKCTL2_TLS_5_0GT 0x0002
#define PCI_EXT_CAP_ID_L1SS 0x1E
#define PCI_L1SS_CTL1 0x08
#define PCI_L1SS_CTL1_PCIPM_L1_2 0x00000001
#define PCI_L1SS_CTL1_PCIPM_L1_1 0x00000002
#define PCI_L1SS_CTL1_ASPM_L1_2 0x00000004
#define PCI_L1SS_CTL1_ASPM_L1_1 0x00000008

static inline int pcie_capability_read_word(struct pci_dev *dev, int pos, u16 *val)
{
	return pci_read_config_word(dev, MODEL_EXPRESS_CAPABILITY + pos, val);
}
static inline int pcie_capability_clear_and_set_word(struct pci_dev *dev, int pos, u16 clear, u16 set)
{
	u16 val;
	int r = pcie_capability_read_word(dev, pos, &val);
	if (r)
		return r;
	val &= ~clear;
	val |= set;
	return pci_write_config_word(dev, MODEL_EXPRESS_CAPABILITY + pos, val);
}
int model_find_ext_capability(struct pci_dev *dev, int cap);
#define pci_find_ext_capability(d, c) model_find_ext_capability(d, c)

#define udelay(n) model_delay(n)
#define mdelay(n) model_delay((unsigned long)(n) * 1000)
#define msleep(n) model_delay((unsigned long)(n) * 1000)

static inline void put_unaligned_le32(u32 val, void *p) { memcpy(p, &val, 4); }
static inline void put_unaligned_le64(u64 val, void *p) { memcpy(p, &val, 8); }
static inline u32 get_unaligned_be32(const void *p)
{
	const u8 *b = p;
	return ((u32)b[0] << 24) | ((u32)b[1] << 16) | ((u32)b[2] << 8) | b[3];
}
static inline unsigned int hweight32(unsigned int w) { return __builtin_popcount(w); }

#define kzalloc(size, gfp) calloc(1, size)
#define kcalloc(n, size, gfp) calloc(n, size)
#define kzalloc_obj(x, ...) calloc(1, sizeof(x))
#define kzalloc_objs(type, n, ...) calloc(n, sizeof(type))
#define kfree(p) free(p)

/* Probe, remove and power plumbing: never run by the harness. */
#define pci_get_drvdata(d) ((d)->dev.driver_data)
#define pci_set_drvdata(d, p) ((d)->dev.driver_data = (p))
#define dev_set_drvdata(d, p) ((d)->driver_data = (p))
#define to_pci_dev(d) container_of(d, struct pci_dev, dev)
#define pci_name(d) "model"
#define pci_enable_device(d) 0
#define pci_disable_device(d) do { } while (0)
#define pci_request_regions(d, n) 0
#define pci_release_regions(d) do { } while (0)
#define pci_resource_start(d, b) 0
#define pci_resource_len(d, b) 0
#define pci_set_master(d) do { } while (0)
#define pci_enable_msi(d) 0
#define pci_disable_msi(d) do { } while (0)
#define pci_intx(d, e) do { } while (0)
#define dma_set_mask(d, m) 0
#define dma_alloc_coherent(d, s, h, f) NULL
#define dma_free_coherent(d, s, c, h) do { } while (0)
#define dma_map_sg(d, s, n, dir) (n)
#define dma_unmap_sg(d, s, n, dir) do { } while (0)
#define ioremap(a, l) NULL
#define iounmap(a) do { } while (0)
#define request_irq(i, h, f, n, d) 0
#define free_irq(i, d) do { } while (0)
#define synchronize_irq(i) do { } while (0)
#define idr_preload(g) do { } while (0)
#define idr_preload_end() do { } while (0)
#define idr_alloc(i, p, s, e, g) 0
#define idr_remove(i, id) do { } while (0)
#define mfd_add_devices(...) 0
#define mfd_remove_devices(d) do { } while (0)
#define pm_runtime_allow(d) do { } while (0)
#define pm_runtime_forbid(d) do { } while (0)
#define pm_runtime_get_sync(d) 0
#define pm_runtime_put(d) do { } while (0)
#define pm_schedule_suspend(d, t) 0

#endif
