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
