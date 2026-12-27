# Broadcom and Cypress FullMAC Wi-Fi (brcmfmac over SDIO)

<!-- summary: the brcmfmac port for the Raspberry Pi 4's and 5's CYW43455 over SDIO: the chip, the bus, the firmware files, BCDC, fwil and fweh, the preinit commands, the station (escan, connect, keys, power save, the CYW external SAE, the data path) and the wireless layer's FullMAC connect, the generated Linux values and the modelled chip test, what each log line on a Pi 5 means, what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer is
described in [wireless.md](wireless.md); the SDIO core the driver sits
on is in [aarch64.md](aarch64.md) ("What the Pi 5 drivers log") and the
driver framework's status in
[driver-framework-status.md](driver-framework-status.md).

## The port

`Drivers.BroadcomWireless` (module `brcmfmac`, a demand module with
the 24 `sdio:vVVVVdDDDD` rules of `brcmf_sdmmc_ids`, built in on arm64)
is Linux 7.3.7's `drivers/net/wireless/broadcom/brcm80211/
brcmfmac/` for the SDIO chips, in these units:

| Unit | Linux | What |
|---|---|---|
| `BroadcomWireless.Chip` | `chip.c` | the chip id, the AI backplane's EROM scan (`brcmf_chip_dmp_erom_scan`, `dmp_get_regaddr`), the cores and their wrappers, core disable and reset (both 802.11 cores together), CR4/CA7/CM3 passive and active, the TCM's size from the CR4 banks and its base (`brcmf_chip_tcm_rambase`), save/restore capability; the CM3 socram and CA7 sysmem sizes are not ported (no Pi has those SDIO chips but the Pi 3's 43430: it fails with a message), nor the SB backplane |
| `BroadcomWireless.SdioBus` | `bcmsdh.c`, `sdio.c` | block sizes (F1 64, F2 512, 256 or 128 by device), `MMC_QUIRK_LENIENT_FN0`, the backplane window (SBADDR low, mid, high), 32-bit access, RAM reads and writes split at the 32 KiB window, the clocks (ALP for the download, then HT; `PMU_MAX_TRANSITION_DLY` 15 ms), KSO, CARDCTRL's WLAN reset, the PMU resource reload, the download (image at the RAM base, NVRAM at the end, the reset vector at 0), the firmware callback's bring-up (tosbmailboxdata, F2 enable with its 3 s ready wait, HOSTINTMASK, the per-chip watermarks, save/restore init), the in-band interrupt, SDPCM frames (the header, the next-length, the credit window, flow control, glom descriptors and superframes, the read failure's abort, terminate and NAK), the host mailbox, control frames and the data queue |
| `BroadcomWireless.Firmware` | `sdio.c`'s `brcmf_sdio_fwnames`, `firmware.c`, `of.c` | the 26 firmware names by chip and revision mask, the board's names first (`<base>.<board>.bin`, `.txt`, `.clm_blob`), the board type (`brcm,board-type` or the first root compatible, `/` to `-`), the NVRAM parser (comments, `RAW1`, `boardrev=0xff` added, `macaddr` replaced by the platform's, the length token) |
| `BroadcomWireless.Protocol` | `bcdc.c`, `fwil.c`, `fweh.c` | the BCDC command header and its ids and retries, the 4-byte data header, plain commands, iovars and bsscfg iovars (bsscfg 0), the event frame's checks and big-endian message |
| `BroadcomWireless.Station` | `cfg80211.c`, `feature.c`, `cyw/core.c`, `d11.c` | the features (`cap` and the probed iovars, the chip lists, `wlc_ver`'s major for SAE_EXT), the io type (`BRCMF_C_GET_VERSION`) and its chanspecs (d11n and d11ac), `brcmf_config_dongle` (power save, `bcn_timeout`, `roam_off`, the roam trigger and delta, `arp_ol`/`arpoe`, `ndoe`, `BRCMF_C_SET_FAKEFRAG`), the default join preference, escan (version 2, or 1 without `scan_ver`; the channels and SSIDs as Linux lays them out; the abort), `brcmf_cfg80211_connect` (`wpaie`, `BRCMF_C_SET_ASSOC_PREFER`, `wpa_auth`, `auth`, `wsec`, the key management with `mfp`, `sup_wpa` 0 with FWSUP, the bsscfg `join` with `BRCMF_C_SET_SSID` as fallback), disconnect (`BRCMF_C_DISASSOC` with an `scb_val`), `brcmf_link_down`, `add_key`/`del_key` (`wsec_key`, the TKIP MIC swap, `rxiv`, `BRCMF_PRIMARY_KEY`), power save (`BRCMF_C_SET_PM`), the connect events (`brcmf_is_linkup`, `is_linkdown`, `is_nonetwork`, the association's elements from `assoc_info`, `assoc_req_ies`, `assoc_resp_ies`), roaming and MIC failures, the CYW firmware's external SAE (`EXT_AUTH_REQ`, `mgmt_frame` and its `MGMT_FRAME_TXS`, `EXT_AUTH_FRAME_RX` rebuilt as an 802.11 frame, `auth_status`), and the data path's 802.3 frames to and from 802.11 |
| `Drivers.BroadcomWireless` | `bcmsdh.c`'s id table and probe, `core.c`, `common.c`, `fweh.c`'s worker, `cfg80211.c`'s registration | the SDIO driver (function 1 taken, function 2 starts a thread), the firmware files through `RequestDeviceFirmware`, the DT's `local-mac-address`, `brcmf_sdio_bus_preinit`'s `bus:txglomalign`, `brcmf_c_preinit_dcmds` (MAC, revision info, the CLM blob in 1400-byte chunks with `clmload_status` on failure, `ver`, `clmver`, `mpc`, the join preference, the event mask with the station's events, the scan times, `txbf`), `BRCMF_C_SET_INFRA` and `BRCMF_C_UP`, the features, the io type and the dongle's configuration, the adapter registered with the wireless layer (FullMAC: the Connect, Disconnect and ExternalAuthenticationDone extensions), escan results handed up as probe responses, the event worker, the keys after the pending EAPOL frames (`brcmf_netdev_wait_pend8021x`), the data path |

How it binds: each function of an SDIO card on a host with a device
node is a function sub-node (`mmc.sdio`, Io.SubFunctions) below the
host's node, its identifiers Linux's modalias (`sdio:c07v02D0dA9BF`)
and `sdio:v02D0dA9BF`; the module index's rules load brcmfmac only
when such a card is there (before, as a `system` module, it loaded on
every machine with no device for it), and the device manager binds
the nodes to its sub-function driver, which probes each function as
`brcmf_ops_sdio_probe` does. A host without a node (the host tests)
offers its functions to the registered SDIO drivers directly.

The chip's thread runs the bus's DPC: woken by the in-band interrupt
(the SDIO core's per-card worker calls it with the host claimed), and
every 10 ms when the host has no card interrupt. Firmware commands are
serialized by a mutex; a command's wait runs the DPC in place when no
one else is running it, so the preinit commands (on the chip's thread
before its loop) and commands from the wireless layer both work.

Events are queued by the DPC (as `brcmf_fweh_process_event` queues
them) and handled on the chip's thread after it, as fweh's worker does:
their handlers send commands (`assoc_info`, `BRCMF_C_DISASSOC`), whose
waits would otherwise wait for the DPC they run in.

### The FullMAC connect

The wireless layer is SoftMAC: it builds the authentication and
association frames itself. A FullMAC adapter registers the `Connect`,
`Disconnect` and `ExternalAuthenticationDone` extensions
(`Wireless.Adapters`), as cfg80211's `connect`, `disconnect` and
`external_auth` operations, and reports with `WirelessConnectDone`
(`cfg80211_connect_done`, with the association response's elements),
`WirelessRoamed`, `WirelessDisconnected` (with the reason and whether
it was locally generated) and `WirelessExternalAuthenticationRequested`
(`cfg80211_external_auth_request`). With `Connect` set, the layer's
join (`Wireless.Connection`) gives the firmware the BSS, the AKM, the
ciphers and the association elements (the RSN element) instead of
sending frames, waits up to 15 s for the connect to be reported, and
then goes on as after an association response: the service's
supplicant runs the 4-way handshake over the data path and installs
the keys. The layer's deauthentication of a FullMAC adapter is its
`Disconnect`; roaming scans are left to the firmware.

The alternative, emulating the SoftMAC frames in the driver (answering
the authentication at once and making an association response out of
`assoc_info`), was not taken: the firmware's events would be read as
frames the access point never sent, and roaming, the firmware's
deauthentication reasons and external SAE would each need more pretence.

WPA3-SAE: the CYW firmware's external SAE (`BRCMF_FEAT_SAE_EXT`, as
Linux brcmfmac does with wpa_supplicant). The firmware asks
(`EXT_AUTH_REQ`), the layer posts its authentication-needed event to
the service, the service's SAE commit and confirm go out as
authentication frames through `mgmt_frame` (each waiting for
`MGMT_FRAME_TXS`, up to 4.1 s), the access point's come back as
`EXT_AUTH_FRAME_RX`, and the result with the PMKID goes to the firmware
as `auth_status`; the firmware then associates. `CapabilitySae` is
advertised only with that feature. The firmware supplicant (`sup_wpa`,
`BRCMF_FEAT_FWSUP`) would need the passphrase in the kernel (an ABI
change) and is not used: `sup_wpa` is set to 0.

The data path: the layer's QoS data frames to the DS become 802.3
frames (RFC 1042 and 802.1H SNAP removed) with the 4-byte BCDC header
carrying the TID as the priority, queued on the bus without waiting
(the layer transmits at dispatch level). The firmware's 802.3 frames
become data frames from the DS (address 2 the access point), marked
protected, decrypted and replay-checked once the matching key is
installed. An EAPOL frame that arrives before the firmware's SET_SSID
event has been handled is held until `WirelessConnectDone` (the layer
expects the association before the handshake's first message). The
keys wait up to 950 ms for the EAPOL frames queued before them to be
sent, as `brcmf_netdev_wait_pend8021x` does.

fwsignal: Linux's default `fcmode` is `BRCMF_FWS_FCMODE_NONE` and SDIO
does not set `always_use_fws_queue`, so `brcmf_fws_attach` only sets
`avoid_queueing`; no `tlv` iovar is sent and the received frames'
signals are skipped by the BCDC data offset.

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

- `make brcmfmac-test` (tools/BroadcomWirelessTest, 447 checks): the
  audit compares the port's constants with Linux's, every expected
  number from `tools/WirelessTest/WirelessTest.BroadcomLinux.inc`,
  which `tools/WirelessTest/make-brcmfmac-layouts.py LINUX_DIRECTORY`
  writes by having gcc compile Linux's `chipcommon.h` and
  `fwil_types.h` and the macros, enumerations and structures copied
  out of `brcm_hw_ids.h`, `brcmu_wifi.h`, `fwil.h`, `fweh.h`, `sdio.h`,
  `sdio.c`, `bcdc.c`, `chip.c`, `bcmsdh.c`, `fweh.c`, `core.h`,
  `feature.h`, `common.c`, `mmc/sdio_ids.h`, `cfg80211.h`,
  `cfg80211.c`, `feature.c`, `defs.h`, `brcmu_d11.h`, `cyw/core.c` and
  `cyw/fwil_types.h` (1970 values; no value written by hand); the
  station's constants (features, quirks, WPA and crypto values, scan
  and join times, the CYW events, the structures' sizes) are among
  them. Then the firmware names and the NVRAM strip; then
  a modelled CYW43455 behind the SDIO test's card model: the card
  attaches, the bus probes (EROM, four cores, the TCM from the CR4's
  bank, KSO, CARDCTRL, the PMU reload, the CR4 halted, the 802.11 core
  left in reset), the image and NVRAM are downloaded across the 32 KiB
  windows, the reset vector written, the CR4 released, F2 enabled with
  the 43455's watermarks; BCDC iovars (`cur_etheraddr`, `ver`, `mpc`)
  and a plain command go over F2 as SDPCM frames and are answered;
  `escan` brings a partial result and the scan's end as events. Then
  the station against the model, which keeps what is set and answers
  gets with it: a WPA2-PSK connect (`wpaie` the RSN element, `wpa_auth`
  `WPA2_AUTH_PSK` after the key management's read back, `auth` 0,
  `wsec` `AES_ENABLED`, the `join` with the SSID, the join scan times,
  the BSSID and channel 6's chanspec, each at Linux's offsets); the
  firmware's SET_SSID and LINK events and the access point's EAPOL
  frame; the connect reported with the response elements from
  `assoc_resp_ies`; the EAPOL frame as an 802.11 frame from the DS;
  the supplicant's answer as an 802.3 frame with the BCDC priority on
  the data channel; the pairwise and group keys' `wsec_key` (index,
  length, `CRYPTO_ALGO_AES_CCM`, `BRCMF_PRIMARY_KEY`, `rxiv` from the
  sequence, the address); `BRCMF_C_SET_PM` `PM_FAST` and `PM_OFF`; the
  access point's DEAUTH_IND reported with its reason as not locally
  generated, with `BRCMF_C_DISASSOC` after; a second connect and the
  layer's disconnect (`BRCMF_C_DISASSOC` with the reason and the BSSID
  in an `scb_val`), after which the firmware's LINK down reports
  nothing more. The stop clears hostintmask and F2.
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
[brcmfmac] features: <the firmware's cap text>
[brcmfmac] address xx:xx:xx:xx:xx:xx
[wireless] wlan0 ...
```

After a connect: `[brcmfmac] connected`; at a disconnect, `the link
went down, reason N` (the access point's or the firmware's).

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
- `BRCMF_C_GET_VERSION error` or `the dongle's configuration failed`:
  the firmware refused a station setting; scans and connects may still
  work.
- `the connect failed: error N`: the firmware refused one of the
  connect's iovars (`-22`: a cipher or AKM the port does not map);
  `the firmware's join failed, status N` / the service's `the firmware
  could not join`: SET_SSID failed (wrong channel, the access point
  refused, or no such network); `the firmware did not join`: no
  SET_SSID event in 15 s.
- `wsec_key error N`: the key was refused; `Timed out waiting for no
  pending 802.1x packets`: the handshake's last frame was not sent in
  950 ms (the bus's data path is stuck).
- `the authentication frame was refused (mgmt_frame)` or `TX Auth frame
  operation timed out`: WPA3-SAE's frames do not go out (the firmware
  lacks external SAE).

## What is left

- Transmit glomming: Linux gloms transmit frames only when the host
  does scatter-gather (`sg_support`, the host's `max_segs` above 1);
  the MMC host layer has no scatter-gather, so each frame is one CMD53
  write, as Linux does on such a host. A contiguous bounce buffer with
  `bus:rxglom` would be the way.
- The OOB interrupt (`brcm,pmu-oob` / the DT's `interrupts` on the
  wifi node); the Pi 5's device tree has none, in-band is used.
- The CM3 and CA7 chips' RAM sizing (the Pi 3's 43430, the Zero 2's
  43436): they fail with a message.
- The console and crash dump, `cfg80211_classify8021d` (the priority is
  the layer's TID, which the layer took from the frame's DSCP already),
  P2P, AP mode, PNO, WOWL, TDLS and the firmware supplicant.
- Bluetooth is hci_bcm's, in [bluetooth.md](bluetooth.md), "Broadcom
  over the UART".
