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

**Left:** r8152 (RTL8152/8153/8156, its firmware from the rtl_nic
files `scripts/ethernet-firmware.list` would name).
Until then an RTL8153 or RTL8156 in its CDC configuration is driven by
cdc_ether or cdc_ncm when the device offers one (Linux's cdc_ether
declines 0BDA:8153's ECM function for r8152).
