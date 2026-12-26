# Driver framework: the class survey's remaining USB drivers, as built

<!-- summary: the class survey's last USB rows as built, each read from Linux 7.3.7 first and compared after: SteelSeries (the MSI RGB keyboard and light bar, the Arctis headsets' battery, the SRW-S1 wheel); USB Ethernet (usbnet with cdc_ether, cdc_ncm, rndis_host, r8152 and ax88179_178a); USB audio class 2 and 3; the rest of EHCI (isochronous transfers, runtime power and sleep, Clear-TT-Buffer, the missing ehci-pci quirks); DWC2; the tests and what is left -->

Status: the rows of the class survey's second table
([driver-framework-status.md](driver-framework-status.md), "From the
survey's per-machine gaps and class entries") that are USB drivers,
built on the branch `driver-framework` behind the USB core
([driver-framework-status.md](driver-framework-status.md), "The USB
core and EHCI"). Each was read from Linux 7.3.7 before it was written
and compared with it after; the comparison's findings are under each.

## SteelSeries

Linux 7.3.7's `drivers/hid/hid-steelseries.c` (the MSI RGB controllers
and the SRW-S1 wheel), `hid-steelseries-arctis.c` (the Arctis headsets'
battery, split out of hid-steelseries.c in 7.x), `hid-ids.h` and
`usbhid/hid-core.c`'s `usbhid_set_raw_report`.

**The bytes** (`Drivers.SteelSeriesReports`, `Drivers.SteelSeriesWheel`;
pure, in `make usb-descriptor-test`):

- MSI RGB (`STEELSERIES_MSI_RGB`): the 524-byte report, opcode 0Ch,
  mode 66h (the keyboard, 1038:1122) or 06h (the light bar, 1038:1161),
  every 4-byte chunk's index FFh, then the 102 key usages or the 4
  zones with the colour; `led_mc_calc_color_components`' rounding; the
  DMI table (Micro-Star International Co., Ltd., Raider A18 HX A9WJG,
  board MS-182L; substring matches).
- Arctis: each model's `steelseries_device_info` (status and event
  interfaces, requests, parser) for the 17 products, the five parsers,
  `steelseries_map_capacity`, the capacity level and the supply status;
  `usbhid_set_raw_report`'s request (wValue 0200h or the report number;
  report number 0 not sent).
- SRW-S1: `steelseries_srws1_report_fixup`'s test and Linux's fixed
  descriptor (139 bytes, the dials as Generic Desktop RX and RZ), the
  lights' state and their 16-byte output report.

**The drivers:**

- `hid-steelseries` (module; driver `steelseries`, `Drivers.UsbSteelSeries`):
  the HID interfaces of both Linux tables' products by vendor and
  product, so tried before the HID driver's fallback. The MSI RGB
  controllers, on Linux's DMI machine and interface 0, get a multicolor
  light (`steelseries::kbd_backlight` or `steelseries::lightbar`, red,
  green and blue, 0 to 255) whose change sends the report as a class
  SET_REPORT to wValue 0300h, wIndex 0. An Arctis headset's status
  interface is taken: its interrupt IN reports parsed (`raw_event`), a
  battery `steelseries_headset_battery_SERIAL` registered (scope
  device, model name without "SteelSeries ", maker SteelSeries), the
  status asked for 100 ms after the start and then every 3 s, or, for a
  model with an event interface (the Novas' interface 5), once and again
  when that interface says the headset connected; the event interface
  is taken by the same driver and shares the headset (a reference
  count, as Linux's kref). Every other interface of these products is
  declined, and the HID driver takes it, as Linux hands those to
  hid-generic. A thread per headset makes the requests and updates the
  battery.
- The SRW-S1 is a game controller, so its part is the game pad driver's
  (`Drivers.UsbGamepads`, `gamepad`): the descriptor fixed before the
  game pad report parser reads it, and 16 lights
  (`SRWS1::SERIAL::RPMALL`, `...::RPM1` to `RPM15`, brightness 0 or 1)
  whose state goes out as the output report.
- The USB core gained `UsbString` (`usb_string` with `usb_get_langid`:
  the first language, English if none is given, UTF-16 to UTF-8), which
  the names and serial numbers come from.

**Compared after with Linux:**

- Linux binds hid-steelseries and still runs hid-generic's input on the
  MSI controller's interface (`hid_hw_start(HID_CONNECT_DEFAULT)`).
  Here an interface has one driver: the light's driver reads the report
  descriptor and leaves an interface with keyboard or pointer reports
  to the HID driver (no light then; on MSI's laptops the keyboard itself is the
  EC's PS/2 one, and the controller carries the vendor collection).
- `hid_hw_power(PM_HINT_FULLON)` around the MSI report: the interface
  is never autosuspended here (the driver does not support autosuspend),
  so nothing to wake.
- `usb_set_wireless_status` has no counterpart (no wireless status on
  USB interfaces here).
- Linux defers the event interface's probe until the status interface
  published its record (`-EPROBE_DEFER`); here interfaces are offered
  in order, so the status interface (3) is always first; if it was not
  taken, the event interface is left to the HID driver.
- `hid_validate_values` for the SRW-S1's output report: the fixed
  descriptor always has it; the lights are registered for a wheel whose
  descriptor was not the one fixed too.

**For the user:** the MSI Raider GE76 12UE (the development host) is not
in Linux's DMI table, so its SteelSeries controller is left to the HID
driver, as on Linux 7.3.7; `devices` names the driver of 1038:1122's
interface 0 (`hid`), and the log says "MSI RGB quirk not applicable".

## USB Ethernet

Linux 7.3.7's `drivers/net/usb/usbnet.c`, `cdc_ether.c`,
`rndis_host.c`, `cdc_ncm.c`, `include/linux/usb/usbnet.h`,
`cdc_ncm.h`, `rndis_host.h`, `include/linux/rndis.h`,
`include/uapi/linux/usb/cdc.h`, and from the USB core
`drivers/usb/core/generic.c` (`usb_choose_configuration`) and
`message.c` (`cdc_parse_cdc_header`).

**usbnet** (`Drivers.UsbNet`, the library module `usbnet`, its
`[library usbnet]` set with `Drivers.UsbNetFraming`): a minidriver
gives a `TUsbNetInfo`, `struct driver_info`'s description, flags
(`FLAG_*` with Linux's values), data and its bind, unbind, reset,
check_connect, status, link_reset, rx_fixup, tx_fixup and set_rx_mode.
`UsbNetProbe` is `usbnet_probe`: the address starts as usbnet's
`node_id` (random, made once at the library's registration), the
minidriver's bind or `usbnet_get_endpoints` (the first setting with a
bulk pair, SET_INTERFACE unless it is setting 0 with
`FLAG_NO_SETINT`), the MTU from `hard_mtu`, `rx_urb_size` defaulting to
`hard_mtu`, a random address if the one found is not usable, the card
registered with the network class (eth0 ...), the carrier off for
`FLAG_LINK_INTR`; then `usbnet_open`: reset, check_connect, the status
endpoint read with `init_status`' period (at least 7 at high speed, 3
otherwise), the bulk IN endpoint read over and over.

- Receiving (`rx_complete`, `rx_process`): a transfer shorter than the
  hard header length is a length error; else the minidriver's rx_fixup
  takes its frames, or it is one frame.
- Sending (`usbnet_start_xmit`): the network class's Transmit copies a
  frame into a 32-slot queue (it must not wait); the device's thread
  runs the tx_fixup over what waits and sends the transfer, with a
  zero length packet after one ending on a packet boundary for
  `FLAG_SEND_ZLP`, else a pad byte unless `FLAG_MULTI_PACKET`.
- The thread is `usbnet_deferred_kevent` too: a stalled OUT endpoint's
  halt cleared, `EVENT_LINK_RESET` (link_reset, then the link change),
  `EVENT_LINK_CHANGE` (`__handle_link_change`: the carrier on once asked
  for by `usbnet_link_change`), `EVENT_SET_RX_MODE` (the network class's
  multicast filter, passed on by the thread since its call holds the
  network lock).
- Stopping: the USB core closed the interfaces' endpoints; the thread
  ends, the minidriver's unbind runs (an RNDIS HALT), the card is
  removed; an unplug runs the same from the removal handler.

**cdc_ether** (`Drivers.UsbCdcEther`, module `cdc-ether`): its 52 table
entries extracted from `products[]` in order, the 31 that are not CDC
Ethernet (Zaurus, Novatel, Dell, HP, Huawei, Realtek's RTL8153,
Lenovo, Aquantia, ASIX, ...) declined as `driver_info` 0 is, the
`cdc_info`, `ami_bmc_info`, `zte_cdc_info` and `wwan_info` entries with
their flags and routines. `usbnet_generic_cdc_bind` as Linux: the CDC
descriptors from the interface's extra, else the configuration's,
else the first endpoint's; the union (master and slave swapped when
the slave is probed, a data interface of class 0Ah required), the
RNDIS checks (ACM capabilities, interfaces 0 and 1 hard-wired without
a union), `wMaxSegmentSize` as `hard_mtu`, the MDLM GUID and detail
checks, the data interface claimed, the status endpoint the control
interface's single interrupt IN one with 8 bytes or more and an
interval. Then the packet filter (`usbnet_cdc_update_filter`: directed
and broadcast, promiscuous and all multicast as asked) and the address
from the iMACAddress string (12 hex digits). `usbnet_cdc_status`:
NETWORK_CONNECTION is the link, SPEED_CHANGE the speeds (also split
over two reports). ZTE's address and destination fixups.

**rndis_host** (`Drivers.UsbRndisHost`, module `rndis-host`): its 9
entries. `rndis_command`: SEND_ENCAPSULATED_COMMAND, then up to 10
GET_ENCAPSULATED_RESPONSE polls 40 ms apart, an INDICATE logged and a
KEEPALIVE answered on the way, request ids never 0, HALT and RESET
unanswered. `generic_rndis_bind`: the CDC bind (the status endpoint
required), the 44-byte header added to the hard header, INIT with the
receive size (`hard_mtu + maxpacket + 1` rounded to the packet; 2048 at
high speed), the MTU lowered to what the device takes,
OID_GEN_PHYSICAL_MEDIUM (a wireless medium refused for
`FLAG_RNDIS_PHYM_NOT_WIRELESS`), OID_802_3_PERMANENT_ADDRESS, the
packet filter (`RNDIS_DEFAULT_FILTER`, 2Dh); a failure after INIT sends
HALT. Data: `rndis_tx_fixup`'s header, `rndis_rx_fixup`'s batches.

**cdc_ncm** (`Drivers.UsbCdcNcm`, module `cdc-ncm`): its 20 entries
and six infos (NO ZLP, SEND ZLP, Apple tethering and private, WWAN, WWAN
without ARP). `cdc_ncm_bind_common`: the descriptors on the control
interface, the data interface claimed and reset (its NCM setting, then
0), GET_NTB_PARAMETERS, SET_CRC_MODE off for a function with CRC mode,
SET_NTB_FORMAT (16 unless 32 is preferred), 10 ms, setting 1 again,
`cdc_ncm_find_endpoints` on both interfaces, the address; `cdc_ncm_setup`:
`cdc_ncm_check_rx_max`/`tx_max` (16 KiB defaults, the pad byte when the
transmit size is a packet multiple and not the device's own), the
`min_tx_pkt` three packets short (`clamp_t(u16, ...)`), the alignment,
divisor and remainder fixed as `cdc_ncm_fix_modulus`, SET_NTB_INPUT_SIZE
(the device's size kept if it fails), GET and SET_MAX_DATAGRAM_SIZE.
`cdc_ncm_fill_tx_frame`: one NDP after the header, each datagram at the
divisor's remainder, up to the datagram limit or the block's end,
padded to the full block past `min_tx_pkt` without `FLAG_SEND_ZLP`, a
short packet forced otherwise; `cdc_ncm_rx_fixup` with
`cdc_ncm_rx_verify_nth16/32` and `ndp16/32` (every NDP of the chain, 50
at most). `cdc_ncm_status` as Linux (its own word order for the speeds).

**The USB core** for them: `UsbChooseConfiguration` is
`usb_choose_configuration` (it replaces taking the first
configuration): audio's UAC3 or first one, a first RNDIS or ActiveSync
configuration kept unless a class one follows, else the first one
whose first interface is not vendor specific, else the first; the
kernel option `usbconfig=VVVV:PPPP:N` sets configuration N of that
vendor and product, as writing `bConfigurationValue` in sysfs does.
`UsbStartBulkIn` reads up to `UsbMaximumTransfer` (64 KiB, for NCM's
16 KiB blocks: xHCI's buffer aligned to its size so its one TRB never
crosses a 64 KiB boundary, EHCI's pages one qTD chain); `UsbBulkTransfer`
of 0 bytes OUT is a zero length packet (xHCI's one empty TRB).

**Tests:** `make usb-descriptor-test` (the framings: a CDC ECM
configuration's settings, endpoints and descriptors, a duplicate
Ethernet descriptor, the MAC string, the filter bits, the transmit
length rule, the RNDIS receive size, INIT, QUERY, SET and HALT bytes,
replies, query answers, batched and single packets; NCM's sizes from an
RTL8156's parameters and a block built and taken apart in NTB16 and
NTB32, a full block padded; the configuration choice).
`make usb-net-qemu-test`: QEMU's usb-net on xHCI as CDC Ethernet
(chosen over its first, RNDIS, configuration) and as RNDIS
(`usbconfig=0525:A4A2:2`), each registered as eth0 with QEMU's address,
configured by DHCP and pinging the gateway with small and full size
frames. QEMU's usb-net is full speed, so EHCI (high speed only) cannot
have it; QEMU has no NCM device.

**Compared after with Linux:**

- No coalescing timer for NCM (Linux holds a block up to 400 us for
  more frames): the queue is the batch, a block goes when the thread
  gets to it with what waits.
- `RNDIS_DRIVER_DATA_POLL_STATUS` (2Wire, ActiveSync): Linux reads the
  status endpoint once before polling the control channel; here the
  status endpoint is read only once the device is open, so those
  devices rely on the control polls.
- A transfer that ends right after an RNDIS message (no frame left)
  counts no length error here (Linux counts one in `rx_process`).
- One receive transfer in flight (`rx_qlen`'s queue of URBs is one
  repeating read) and no runtime power (`manage_power`): the interfaces
  are not autosuspended.
- WWAN and WLAN devices are named eth like every Ethernet adapter (the
  network class has no wwan kind); `FLAG_NOARP` is not passed on.
- cdc_ncm's IAD fallback (no union, an association of two interfaces)
  is not read: the configuration's associations are not kept; MBIM is
  not driven (no cdc_mbim), so an NCM/MBIM function is taken in its NCM
  setting, as Linux with `prefer_mbim` off; `CDC_NCM_FLAG_NDP_TO_END`
  (huawei_cdc_ncm's) is not built.
- The configuration choice skips the bus power rule (the ports' power
  budgets are not kept).

**ax88179_178a** (`Drivers.UsbAx88179`, module `ax88179-178a`, its
sequences and framing in `Drivers.Ax88179Rules`, pure): the 13 entries
of `products[]` (vendor FFh/FFh/0 interfaces) with their descriptions,
all of them `FLAG_ETHER | FLAG_FRAMING_AX` with the same routines.
`ax88179_bind`: `usbnet_get_endpoints`, then `ax88179_reset`: the PHY
powered (`AX_PHYPWR_RSTCTL` 0, then IPRL, 500 ms), the clocks (ACS and
BCS, 200 ms), `ax88179_auto_detach` (EEPROM 43h's bit 8), the address
from `AX_NODE_ID` (usbnet's random one when the chip's is not usable)
written back, `AX88179_BULKIN_SIZE[0]`, the pause water levels 34h and
52h, the checksum offloads on (67h each way, as Linux), the receive
control (DROPCRCERR, IPE, START, AP, AMALL, AB), the monitor mode, the
gigabit full duplex medium, WoL looked for, `ax88179_led_setting`
(UA1's GPIOs, the LED value from the EEPROM's word 42h, else the
eFuse's bytes 51 and 52 with their checksums, else the old mode in
EEPROM 3Ch; the PHY's LED activity and link registers on its extended
page 2Ch, `AX_LEDCTRL`'s full duplex bits), EEE off
(`ax88179_disable_eee`, the advertisement cleared through the MMD
registers) and autonegotiation restarted (`mii_nway_restart`).
`ax88179_status`: the interrupt's link bit (16) asks for a link reset;
`ax88179_link_reset`: the receive control rewritten until the TX FIFO
bit (request 81h, 8Ch) clears (HZ / 10), then the medium for
`GMII_PHY_PHYSR`'s speed and duplex with the bulk IN size for the USB
speed (`PHYSICAL_LINK_STATUS`), `ax88179_chk_eee`'s reads, the carrier
on. `ax88179_net_reset` at open, `ax88179_stop` (receiving off) before
the unbind (`usbnet_stop`'s `info->stop`, new in usbnet), the unbind
(receive control stopped, clocks and PHY off). `ax88179_rx_fixup`: the
header at the end of the transfer, the per-packet metadata (the dummy
entries skipped, CRC and drop errors and runts counted, the 2-byte
alignment dropped), 1 only when the last packet ends at the metadata;
`ax88179_tx_fixup`: the 8-byte header with the padding flag
(80008000h) for a frame ending on a packet boundary, usbnet's pad byte
after. `ax88179_set_multicast`: promiscuous, all multicast (more than
64 addresses too), else the 64-bit `ether_crc` hash (usbnet now keeps
the first 64 multicast addresses for its minidrivers).

**Tests** (`make usb-descriptor-test`, `Ax88179Tests`): the sequences
replayed against a model of the chip, each request recorded and
compared with Linux's in order: `ax88179_reset` for a chip without
EEPROM or eFuse LED settings (52 requests and the two sleeps),
`ax88179_link_reset` at SuperSpeed gigabit full duplex, high speed
gigabit half duplex and 100 Mb/s (their bulk IN sizes and media), no
PHY link, a TX FIFO that never empties, `ax88179_unbind` and
`ax88179_stop`; the receive framing (packets and dummies, a gap before
the metadata, CRC errors and runts, metadata out of bounds), the
transmit header and its padding flag, the status link bit, the
multicast hash (`ether_crc` of 01:00:5E:00:00:01 is bit 31, checked
against zlib's CRC-32), the old LED modes. QEMU has no AX88179 model.

**Compared after with Linux (ax88179_178a):**

- The repeating bulk IN read is 26 KiB (1024 * (18h + 2), the largest
  `rx_urb_size` `ax88179_link_reset` sets), not resized at each link
  change: the device ends each transfer at its own aggregation size,
  which is never larger.
- No TSO or scatter-gather (the network class gives whole frames), so
  `tx_hdr2`'s MSS is 0; the checksum offloads are enabled as Linux
  does, the stack's own checksums are correct either way, and the
  receive checksum flags are not passed on (the stack verifies).
- No suspend or resume (`ax88179_suspend`'s WoL and bulk-in-zero
  settings, `ax88179_resume`'s reset): USB network interfaces are not
  suspended here; no ethtool (EEPROM access, WoL, EEE, link settings)
  and no MTU change (the network class's 1500).
- `ax88179_set_multicast` runs in usbnet's thread with synchronous
  requests (Linux's are asynchronous from atomic context).
- The device tree MAC (`eth_platform_get_mac_address`) is not looked
  for (no USB device tree nodes on x86).

**r8152** (`Drivers.UsbR8152`, module `r8152`, its 34 devices from
`rtl8152_table` as `rule usb` lines; `drivers/net/usb/r8152.c`) is
usbnet's minidriver over a chip layer written as pure units that talk
to the device only through a record of callbacks (`TR8152Host`), so
the same code runs on the device and in the host test:

- `Drivers.R8152Registers`: the registers, bits and values, the
  version numbers (`RTL_VER_01` to `RTL_VER_17`, `RTL_TEST_01`
  included) and the descriptor layouts.
- `Drivers.R8152Access`: vendor request 5 (C0h read, 40h write, the
  address in wValue, `MCU_TYPE_PLA` or `MCU_TYPE_USB` with the byte
  enables in wIndex) as `generic_ocp_read`/`write` and the byte, word
  and dword routines, the OCP window (`PLA_OCP_GPHY_BASE`), MDIO,
  SRAM (and SRAM2), the BMU and IP indirect registers through
  `USB_ADV_CMD`, `poll_timeout_us` with its exact timing, the flags.
- `Drivers.R8152Firmware`: `rtl8152_check_firmware` (each block's
  type, length, the PHY union's, NC, NC1, NC2 and speed-up blocks,
  the MAC patches' break points, the SHA-256 of the file's body,
  `Cryptography.Sha256` now in the KPI) and `rtl8152_apply_firmware`
  (the patch key and request, `rtl_post_ram_code`,
  `rtl_ram_code_speed_up`).
- `Drivers.R8152Hardware`: the common routines (`rxdy_gated_en`,
  `rtl_set_eee_plus`, `rtl_rx_vlan_en`, `rtl8152_nic_reset`,
  `r8153_u1u2en`, `r8153_u2p3en`, `r8153b_ups_flags`,
  `r8156_ups_flags`, the UPS, power cut, queue wake and ALDPS
  switches, EEE for each family, `r8153_phy_status`, the PHY patch
  request, `rtl_phy_patch_request`).
- `Drivers.R8152Chips` and `Drivers.R8152Chips8156`: every family's
  `rtl_ops` (init, enable, disable, up, down, unload, in_nway,
  hw_phy_cfg, autosuspend_en, change_mtu), `rtl8152_set_speed`,
  `set_carrier`, `r8156_hw_phy_cfg`, `r8156b_hw_phy_cfg` and the
  RTL8157/8159 PHY settings with `r8159_wait_backup_restore`.
- `Drivers.R8152Setup`: `rtl_ops_init`'s settings per version,
  `rtl_fw_init`'s file names, the probe settings (GMII, the default
  speed and advertisement by USB speed, the Dell TB16 check, the
  Lenovo pass-through rule), `set_ethernet_addr` with
  `vendor_mac_passthru_addr_read` (the RTL8153-AD eFuse bit, the
  RTL8153-BND/BD bits, `\_SB.AMAC` or Lenovo's `\MACA` through the
  host), open, close, the link work, system suspend and resume, the
  reset-resume and pre/post reset paths, `rx_bottom`'s walk and
  `r8152_tx_agg_fill`'s packing (both descriptor kinds).

`Drivers.UsbR8152` binds the vendor-class interface
(`rtl_check_vendor_ok`: bulk IN 1, bulk OUT 2, interrupt IN 3), reads
the version (`__rtl_get_hw_ver`, three tries), runs the probe up to
three times (`PROBE_SHOULD_RETRY`), asks for the firmware file
(`RequestDeviceFirmware`, optional, kept for resume) and queues the
PHY work; the file's arrival checks and keeps it and queues the PHY
work again. The interrupt endpoint's report (`intr_callback`, at
dispatch level) only sets an atomic flag and defers a link reset; the
PHY work and the link work run in usbnet's thread under the chip's
mutex, as `rtl_hw_phy_work_func_t` and `rtl_work_func_t` do (open runs
a pending PHY work first, as `rtl8152_open`). The receive URB is the
family's `rx_buf_sz`; usbnet's reset and stop are `rtl8152_open` and
`rtl8152_close`; a system power handler (`PowerStageDevices`) is
`rtl8152_system_suspend` and resume, and a USB resume handler (the
device was reset across S3) is `rtl8152_reset_resume`. usbnet's
unbind now runs for an unplugged device as well (Linux's
`usbnet_disconnect`), so the chip's state and the firmware are freed.

`rtl8152_cfgselector_choose_configuration` is in the USB core
(`Drivers.UsbVendorConfigurations`, called by `UsbChooseConfiguration`
when a device has more than one configuration): the configuration is
chosen at enumeration, before any module is loaded, so the rule is
the core's: a Realtek-family device in the table whose version reads
known (`PLA_TCR0`, three tries) gets its vendor-class configuration;
`usbconfig=` still overrides. cdc_ether declines 0BDA:8153 and the
two Lenovo ECM functions as Linux 7.3.7 does.

The rtl_nic firmware files (`rtl8153a-2` to `-4`, `rtl8153b-2`,
`rtl8153c-1`, `rtl8156a-2`, `rtl8156b-2`, `rtl8157-1`, `rtl8159-1`)
are named in `scripts/ethernet-firmware.list` (copied from the host's
linux-firmware, never committed, licence `LICENCE.rtlwifi-firmware.txt`
as linux-firmware's WHENCE says).

**The test against Linux:** `tools/R8152LinuxTrace` extracts Linux
7.3.7's `r8152.c` (203 of its 297 functions, the network stack and
URBs as stubs in `fake_kernel.h`) and runs it in `harness.c` against a
model of the chip (register memory with the byte enables, the PHY
behind the OCP window, the ready bits polled for, the PHY in LAN_ON);
`make-traces.sh` writes, for RTL8152, RTL8153, RTL8153B, RTL8153C,
RTL8156, RTL8156B, RTL8157 and RTL8159, every request (with the bytes
written and read), sleep and event of probe, the PHY work, open, the
link up at 100M, 1G and 2.5G and down after each, and close
(`tools/UsbDescriptorTest/r8152/*.trace`, no firmware data).
`make usb-descriptor-test` replays the Pascal routines against them:
each request compared in order, each read answered with the recorded
bytes, each phase on its own; all eight match. Then `rx_bottom`'s walk
(both descriptors, the checksum verdicts, a cut packet), the transmit
aggregation (alignment, `tx_v2_set_len` and `TX_SIG`, the aggregate's
room, the Dell TB16 rule), the pass-through string, the version
numbers and the configuration choice.

**Compared after with Linux (r8152):**

- No receive VLAN offload (`RTL8152_RX_VLAN` off: the network class
  has no VLAN tags), no transmit checksum offload or TSO (whole frames
  come with their checksums; `opts2` stays 0), and the receive
  checksum verdict is not passed on (the stack verifies).
- No runtime suspend (`rtl8152_runtime_suspend`, `autosuspend_en`,
  the U1/U2 and LPM hooks at runtime): USB network devices are not
  runtime suspended here. `usb_enable_lpm` at the end of the RTL8153
  and RTL8153B init is a host callback the module leaves empty: the USB
  core has no link power management control yet.
- `usb_reset_device` at the start of `rtl8152_probe` is not done (the
  port watcher's reset would deadlock with the probe that holds the
  device); the chip's init runs as after a power on.
- No ethtool (WoL, EEE, link settings, ring sizes, tunables) and no
  MTU change (the network class's 1500, so `change_mtu` runs only
  from up with that).
- The receive mode is applied in usbnet's thread with synchronous
  requests; `rtl_notifier` (holding off autosuspend around system
  sleep) has nothing to do without runtime suspend.
- The device tree MAC (`eth_platform_get_mac_address`) is not looked
  for.

**Left for r8152:** a firmware load against a real file in the
replayed scenario (the check and apply routines are tested only on a
real adapter), the suspend and resume phases in the trace, and a
check on real adapters: each family's firmware load and link at each
speed, the configuration choice on an RTL8153 that offers ECM, the
pass-through on Lenovo and Dell docks, and suspend and resume.

## USB audio class 2 and 3

Read first: Linux 7.3.7's `sound/usb/` (card.c, stream.c, format.c,
clock.c, endpoint.c, implicit.c, pcm.c's sync endpoint, mixer.c,
quirks.c, validate.c, power.c) and `include/linux/usb/audio.h`,
`audio-v2.h`, `audio-v3.h`. The design is in [sound.md](sound.md). The
units:

- `Drivers.UsbAudioFunction`: the configuration indexed by setting
  (each one's class-specific bytes, as `usb_host_interface.extra`),
  validate.c's length rules, card.c's stream discovery (UAC1 header,
  UAC2/3 association, the NuForce fallback, the BADD profile check),
  stream.c's per-setting parse (UAC1/2 and UAC3, the cluster
  descriptor through `UAC3_CS_REQ_HIGH_CAPABILITY_DESCRIPTOR`, the BADD
  formats from `wMaxPacketSize`, the Blue microphone and DS4201
  quirks, the channel maps, the endpoint attributes), format.c's type I
  sample formats and rates, clock.c (the source behind selectors and
  multipliers, validity with the Denon and MOTU quirks, autoclock,
  `SKIP_CLOCK_SELECTOR`, `IGNORE_CLOCK_SOURCE`, `ALWAYS_SET_RATE`, the
  TEAC family switch, UAC1's per-endpoint rate and its read-back),
  pcm.c's sync endpoint and implicit.c's tables and rules (generic
  UAC2, Roland, Pioneer, `GENERIC_IMPLICIT_FB`, `SKIP_IMPLICIT_FB`),
  power.c's domains, and snd_usb_endpoint_prepare's order with
  endpoint_set_interface's EPROTO retries and `IFACE_DELAY`.
- `Drivers.UsbAudioEndpoints`: endpoint.c's nominal rates, packet sizes,
  freqmax and maxpacksize cap, fill-max, the sample accumulator, the
  synced phase, the feedback parse (3 and 4 bytes, the shift search,
  the Tenor quirk, the acceptance window), syncinterval and
  data_ep_set_params' URB sizing.
- `Drivers.UsbAudioMixer`: the feature unit of the playback path and of
  the capture path, parse_audio_feature_unit's control bitmaps (UAC1
  bytes, UAC2/3 pairs; PCM2702 and Tenx master quirks),
  get_min_max_with_quirks (the UAC1 resolution halving, the sticky
  GET_CUR check, check_volume_control_res, volume_control_quirks, the dB
  rules, `MIXER_GET_CUR_OK`), and the BADD units.
- `Drivers.UsbAudioQuirks`: quirks.c's `quirk_flags_table` (202
  entries, generated by `scripts/make-usb-audio-quirk-table.py`), the
  control message delays, the Studio 1810c setting skip and
  snd_usb_audioformat_attributes_quirk's devices.
- `Drivers.UsbAudio`: the driver (the setting chosen, the packets, the
  conversions, the feedback, the output and input).

The USB core gained `UsbOpenIsochronousOut`'s `Limit` and
`InterruptEvery` (high speed playback no longer interrupts every
microframe) and one stream's start and stop
(`UsbStartIsochronousEndpoint`, `UsbStopIsochronousEndpoint`); the
camera now stops and closes only its own stream.

Compared after, and where it differs from Linux:

- The setting and rate are the driver's choice (48 kHz, two channels,
  16 bits first), as the sound class has one format; Linux leaves both
  to the program. A device without 48 kHz plays through
  `Io.AudioResampler`. More than two channels are fed front left and
  right (by the channel map), mono gets the mix.
- Up to 128 rates a setting (Linux: 1024), 64 settings, 32 formats and
  a 4 KiB answer buffer (GET_RANGE triplets, the cluster descriptor).
- Implicit feedback follows the capture packets of the chosen capture
  setting when it is the sender; a sender that is not a parsed setting
  (a vendor interface) is not run and playback uses the nominal rate.
  An empty capture packet gives the nominal size rather than Linux's 0.
- Only the paths' volume and mute reach the sound class (there is no
  ABI for other controls): selector, processing and extension units,
  clock source controls and connectors are not exposed. The volume
  quirks keyed by ALSA control names are applied by path (PCM, speaker,
  microphone).
- DSD, type II (compressed) formats, the vendor quirk tables of
  quirks-table.h (device-specific interface layouts), the Scarlett and
  other vendor mixers, `TX_LENGTH`, `ALIGN_TRANSFER`, eUSB2 double
  isochronous bandwidth and SuperSpeedPlus companion payloads are not
  done.

Tests: `make usb-audio-test` (165 checks over model UAC1, UAC2 and
UAC3 devices built from the specifications' layouts: formats, rates
from GET_RANGE, the selector and autoclock, rate setting and read-back,
the set interface order, pitch, BADD and power domains, the cluster,
implicit feedback, packet sizes, feedback arithmetic, URB sizing, the
mixer's ranges, the quirk table). In QEMU (UAC1 only):
`usb-camera-test` (its isochronous OUT and the camera's own stream
stop), `module-unload-qemu-test` (usb-audio reloaded while playing and
cycled 100 times), `audio-registration-qemu-test`. No real UAC2 or
UAC3 device has been tried.
