# Broadcom and Cypress FullMAC Wi-Fi (brcmfmac over SDIO)

<!-- summary: the brcmfmac port for the Raspberry Pi 4's and 5's CYW43455 over SDIO: the chip, the bus, the firmware files, BCDC, fwil and fweh, the preinit commands and escan, the generated Linux values and the modelled chip test, what each log line on a Pi 5 means, what is left (connect, keys, power save, the data path, the FullMAC connect in the wireless layer, hci_bcm) -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer is
described in [wireless.md](wireless.md); the SDIO core the driver sits
on is in [aarch64.md](aarch64.md) ("What the Pi 5 drivers log") and the
driver framework's status in
[driver-framework-status.md](driver-framework-status.md).

## The port

`Drivers.BroadcomWireless` (module `brcmfmac`, class system, built in
on arm64) is Linux 7.3.7's `drivers/net/wireless/broadcom/brcm80211/
brcmfmac/` for the SDIO chips, in these units:

| Unit | Linux | What |
|---|---|---|
| `BroadcomWireless.Chip` | `chip.c` | the chip id, the AI backplane's EROM scan (`brcmf_chip_dmp_erom_scan`, `dmp_get_regaddr`), the cores and their wrappers, core disable and reset (both 802.11 cores together), CR4/CA7/CM3 passive and active, the TCM's size from the CR4 banks and its base (`brcmf_chip_tcm_rambase`), save/restore capability; the CM3 socram and CA7 sysmem sizes are not ported (no Pi has those SDIO chips but the Pi 3's 43430: it fails with a message), nor the SB backplane |
| `BroadcomWireless.SdioBus` | `bcmsdh.c`, `sdio.c` | block sizes (F1 64, F2 512, 256 or 128 by device), `MMC_QUIRK_LENIENT_FN0`, the backplane window (SBADDR low, mid, high), 32-bit access, RAM reads and writes split at the 32 KiB window, the clocks (ALP for the download, then HT; `PMU_MAX_TRANSITION_DLY` 15 ms), KSO, CARDCTRL's WLAN reset, the PMU resource reload, the download (image at the RAM base, NVRAM at the end, the reset vector at 0), the firmware callback's bring-up (tosbmailboxdata, F2 enable with its 3 s ready wait, HOSTINTMASK, the per-chip watermarks, save/restore init), the in-band interrupt, SDPCM frames (the header, the next-length, the credit window, flow control, glom descriptors and superframes, the read failure's abort, terminate and NAK), the host mailbox, control frames and the data queue |
| `BroadcomWireless.Firmware` | `sdio.c`'s `brcmf_sdio_fwnames`, `firmware.c`, `of.c` | the 26 firmware names by chip and revision mask, the board's names first (`<base>.<board>.bin`, `.txt`, `.clm_blob`), the board type (`brcm,board-type` or the first root compatible, `/` to `-`), the NVRAM parser (comments, `RAW1`, `boardrev=0xff` added, `macaddr` replaced by the platform's, the length token) |
| `BroadcomWireless.Protocol` | `bcdc.c`, `fwil.c`, `fweh.c` | the BCDC command header and its ids and retries, the 4-byte data header, plain commands, iovars and bsscfg iovars (bsscfg 0), the event frame's checks and big-endian message |
| `Drivers.BroadcomWireless` | `bcmsdh.c`'s id table and probe, `core.c`, `common.c`, `cfg80211.c` | the SDIO driver (function 1 taken, function 2 starts a thread), the firmware files through `RequestDeviceFirmware`, the DT's `local-mac-address`, `brcmf_sdio_bus_preinit`'s `bus:txglomalign`, `brcmf_c_preinit_dcmds` (MAC, revision info, the CLM blob in 1400-byte chunks with `clmload_status` on failure, `ver`, `clmver`, `mpc`, the join preference, the event mask, the scan times, `txbf`), `BRCMF_C_SET_INFRA` and `BRCMF_C_UP`, the adapter registered with the wireless layer, escan with results handed up as probe responses |

The chip's thread runs the bus's DPC: woken by the in-band interrupt
(the SDIO core's per-card worker calls it with the host claimed), and
every 10 ms when the host has no card interrupt. Firmware commands are
serialized by a mutex; a command's wait runs the DPC in place when no
one else is running it, so the preinit commands (on the chip's thread
before its loop) and commands from the wireless layer both work.

The SDIO bus (`Drivers.Mmc.SdioBus`) offers a driver registered after
the cards (a module loaded later) the functions already there, and
`UnregisterSdioDriver` takes them back, as the driver core's
`driver_register` and `driver_unregister` do.

## Firmware

The files come from linux-firmware (`scripts/wifi-firmware.list`,
fetched by `make wifi-firmware` / `scripts/fetch-gpu-firmware.sh` into
`~/Downloads/sources/linux-firmware`, copied to the system disk's
`/lib/firmware`; never committed): `cypress/cyfmac43455-sdio.bin` and
`.clm_blob` (WHENCE links them as `brcm/brcmfmac43455-sdio.*`), and
`brcm/brcmfmac43455-sdio.raspberrypi,4-model-b.txt`, which WHENCE links
as `...raspberrypi,5-model-b.txt`. The Pi 5's names asked for, in
order: `brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.bin`, then
`brcm/brcmfmac43455-sdio.bin`; the same for `.txt` and `.clm_blob` (the
CLM is optional).

## Tests

- `make brcmfmac-test` (tools/BroadcomWirelessTest, 265 checks): the
  audit compares the port's constants with Linux's, every expected
  number from `tools/WirelessTest/WirelessTest.BroadcomLinux.inc`,
  which `tools/WirelessTest/make-brcmfmac-layouts.py LINUX_DIRECTORY`
  writes by having gcc compile Linux's `chipcommon.h` and
  `fwil_types.h` and the macros, enumerations and structures copied
  out of `brcm_hw_ids.h`, `brcmu_wifi.h`, `fwil.h`, `fweh.h`, `sdio.h`,
  `sdio.c`, `bcdc.c`, `chip.c`, `bcmsdh.c`, `fweh.c`, `core.h`,
  `feature.h`, `common.c` and `mmc/sdio_ids.h` (1758 values; no value
  written by hand). Then the firmware names and the NVRAM strip; then
  a modelled CYW43455 behind the SDIO test's card model: the card
  attaches, the bus probes (EROM, four cores, the TCM from the CR4's
  bank, KSO, CARDCTRL, the PMU reload, the CR4 halted, the 802.11 core
  left in reset), the image and NVRAM are downloaded across the 32 KiB
  windows, the reset vector written, the CR4 released, F2 enabled with
  the 43455's watermarks; BCDC iovars (`cur_etheraddr`, `ver`, `mpc`)
  and a plain command go over F2 as SDPCM frames and are answered;
  `escan` brings a partial result and the scan's end as events; the
  stop clears hostintmask and F2.
- `make sdio-test` (the SDIO core, 64 checks).
- `make dwc2-qemu-test`: QEMU's raspi4b, whose device tree has no SDIO
  Wi-Fi the driver could find: the driver stays quiet.

## What a Pi 5 logs

In this order, after the SD card's lines (aarch64.md, "What the Pi 5
drivers log", item 5):

```
[gpio] /soc@107c000000/gpio@7d517c00: brcmstb-gpio, N banks
[sdhci] /axi/mmc@1100000: an SDIO device (Wi-Fi) below it: an SDIO slot
[sdhci] ...: SDIO card 02d0:a9bf, 2 functions, CCCR 3 SDIO 4, 50 MHz high speed, 4-bit, card interrupt
[mmc] SDIO function 1: 02d0:a9bf class 0 ...
[mmc] SDIO function 2: 02d0:a9bf class 0 ...
[brcmfmac] chip 4345/6, RAM C8000 bytes at 198000, N cores
[brcmfmac] using brcm/brcmfmac43455-sdio
[brcmfmac] loaded brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.bin
[brcmfmac] loaded brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.txt
[brcmfmac] loaded brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.clm_blob
[brcmfmac] firmware running, function 2 ready
[brcmfmac] firmware: wl0: ... version 7.45.... (... CY) FWID ...
[brcmfmac] CLM: API: ... Data: ...
[brcmfmac] address xx:xx:xx:xx:xx:xx
[wireless] wlan0 ...
```

(The board's `.bin` and `.clm_blob` are not in linux-firmware under the
board's name: the plain names are loaded instead, which is right.)

What a failure line means:

- `... has no driver: the SDIO card is not powered`: the vmmc-supply
  regulator's GPIO controller (brcmstb-gpio, WL_ON) or the
  mmc-pwrseq-simple's has no driver; the card stays off.
- `the card did not come up (no answer to CMD5)`: the card is not
  powered or held in reset (WL_ON low), or the slot's clock or pins are
  wrong. `no voltage the host and card share`, `no RCA (CMD3)`, `not
  selected (CMD7)`, `the CCCR/CIS could not be read`: the bus works
  partly (signal quality, timing).
- `no driver took the SDIO card's functions`: brcmfmac is not loaded
  or the ids are not in its table.
- `probe failed: ChipClkCSR access failed ...`: function 1's writes do
  not reach the chip; `the bus could not reach the backplane (no ALP
  clock)`: the chip's ALP clock did not come (the LPO/32 kHz clock or
  the chip's power); `CPU core not detected`, `RAM base not provided
  ...`, `RAM size is undetermined`: the EROM or CR4 read back wrong
  (the backplane window or 32-bit access).
- `Unknown chip ...`: no firmware name for this chip and revision.
- `no firmware file: ...` / `no NVRAM file: ...`: the files are not in
  `/lib/firmware` (run `make wifi-firmware` before the system disk).
  `no clm_blob available, ...`: only the CLM is missing; the firmware
  runs with fewer channels.
- `firmware bring-up failed: dongle image file download failed` or
  `... nvram ...`: a CMD53 write failed; `HT Avail timeout` / `no HT
  clock after the download (the firmware did not start)`: the image
  did not start (wrong image for the chip, or the NVRAM); `function 2
  did not become ready (the firmware did not come up)`: the firmware
  started but did not enable F2 within 3 s.
- `the firmware did not answer bus:txglomalign (no control path)` or
  `... cur_etheraddr ...`: control frames on F2 get no answer (the
  interrupt or the frame path); `clmload failed, clmload_status N`:
  the CLM blob does not suit the firmware.

## What is left

- The station's connect (cfg80211.c's `brcmf_cfg80211_connect`: `wpaie`,
  `wpa_auth`, `auth`, `wsec`, `mfp`, `sup_wpa`, the bsscfg `join` with
  `BRCMF_C_SET_SSID` as fallback), the link, deauth and disassoc events,
  keys (`wsec_key`), power save (`BRCMF_C_SET_PM`), disconnect, and the
  data path (802.3 frames on SDPCM's data channel, which the wireless
  layer's 802.11 data frames must be converted to and from).
- The wireless layer is SoftMAC: it builds authentication and
  association frames and runs the 4-way handshake in the service. For
  FullMAC the plan is to emulate in the driver: the authentication
  answered at once, the association request's SSID and RSN element
  turned into the firmware join, `BRCMF_E_SET_SSID`/`LINK` success
  answered with an association response made of `assoc_info` and the
  response IEs, LLC/SNAP conversion for data and EAPOL, so the host's
  supplicant runs the handshake and installs keys through `wsec_key`.
  WPA3-SAE needs the firmware's external SAE (`BRCMF_FEAT_SAE_EXT`:
  `EXT_AUTH_REQ`, `mgmt_frame`, `EXT_AUTH_FRAME_RX`, `auth_status`) or
  the firmware supplicant, which needs the password in the kernel (an
  ABI change); until then `CapabilitySae` is not advertised.
- The OOB interrupt (`brcm,pmu-oob` / the DT's `interrupts` on the
  wifi node); the Pi 5 has none, in-band is used.
- The firmware's features (`feature.c`), `fwsignal.c`, the CM3 and CA7
  chips' RAM sizing, transmit glomming, the console and crash dump.
- Bluetooth: hci_bcm over the Pi 5's UART (`brcm,bcm7271-uart`, the
  `brcm,bcm43438-bt` child with `max-speed` 3000000 and `shutdown-gpios`
  on gio 29), btbcm's patchram download of `BCM4345C0.hcd` (from the
  RPi-Distro bluez-firmware repository; not in linux-firmware), the baud
  rate change and host wake.
