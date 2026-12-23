# Driver framework: user-mode drivers, U3 as built

<!-- summary: user-mode drivers stage U3 as built: protocol 1.3 (the serial class through the relay, class service drivers, raw access ABI), usb-serial (CDC ACM, FTDI, CP210x, CH34x), usb-printer with the print service (IPP Everywhere, PWG raster, URF, network printers by URI) and eSCL scanning, goodix-fingerprint with the fingerprint service and login, usb-ccid with the smart card service, the virtual printer, scanner and reader, tests, what to try on real hardware, what is not built (libusb and raw access), corrections to the design -->

Status: **built but for raw access** (stage U3 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U2](driver-framework-user-mode-u2.md).
This note says what exists, how it was tested, and where building it
changed the design.

| Stage | State | Where |
|---|---|---|
| U0 to U2 | built | [U0](driver-framework-user-mode-u0.md), [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md) |
| **U3** | built: USB serial, printing and scanning, the fingerprint reader, smart card readers, each a package in `/lib/drivers` with its manifest, matched through the driver index, run under `crash-every` and its service or command; host tests on modelled devices and QEMU tests pass; real devices untested. **Not built:** raw access for programs (`/dev/usb`'s kernel side) and the libusb port | `userland/lib/drivers/{usb-serial,usb-printer,goodix-fingerprint,usb-ccid}`, `userland/system/{printservice,fingerprintservice,smartcardservice}`, `userland/commands/{serial,print,scan,fingerprint,smartcard}`, `userland/system/login.pas`, `kernel/relay` (`Relay.SerialClass`, `Relay.SerialPortFiles`, `Relay.VirtualPrinter`, `Relay.VirtualScanner`, `Relay.VirtualFingerprint`, changes in `Relay.UsbDevices`, `Relay.UsbPolicy`) |
| U4 to U6 | not started | |

## What exists

- **Protocol 1.3** (`DriverProtocolMinor = 3`, `shared/Abi.Drivers.inc`):
  the serial port class through the relay (`DriverClassSerial`,
  `DriverControlSerial*`), **class service drivers**
  (`DriverClassService`: the relay publishes nothing; the driver serves
  a user-mode service), vendor requests to the device for a grant whose
  interfaces are all the grant's or vendor-specific
  (`GrantUsbVendorDeviceRequests`), bulk IN streamed through the bus
  ring with the endpoint held while the ring is full, and the ABI of
  raw access (`ControlUsbRaw*`, `GrantUsbRawAccess`; not implemented,
  see "Not built").
- **Class services.** A manifest's `[service] port = "NAME"` makes the
  driver service connect to that port (as root) when it starts the
  host and pass the channel; `TDriver.ServiceChannel` is it, and the
  host calls `ServeService` when it is readable. The service tells the
  driver's registration from a program's by the peer's user (`driver`
  or root). When the driver crashes and restarts, it registers again
  on a new channel, and each service gives the device back its name
  (the printer by its IEEE 1284 device ID, the reader by its place).
- **usb-serial** (CDC ACM, FTDI with `ftdi_sio`'s divisors, CP210x,
  CH34x) as `/dev/serialN` through `Relay.SerialClass` and
  `Relay.SerialPortFiles`; `serial list` shows USB ports. PL2303 was
  left out (its many chip variants each need their own probing).
- **usb-printer** (class 07/01/\*): finds the printer settings of its
  interfaces (it claims the printer's other interfaces), picks IPP over
  USB (7/1/4, selecting that alternate setting) over a bidirectional or
  unidirectional one, reads the IEEE 1284 device ID (`GET_DEVICE_ID`,
  the interface in `wIndex`'s high byte, the setting in its low one)
  and registers with the print service; then it is a pipe: the
  service's bytes on bulk OUT in 4 KiB pieces, two in flight, bulk IN
  (two reads of 1 KiB posted) back to the service.
- **The print service** (`printservice`, port `print`): printers on
  USB (from usb-printer) and on the network by URI (`ipp://host[:port]/path`;
  no mDNS, no `ipps`), kept in `/var/lib/print/printers`; a spooled
  queue in `/var/spool/print`, one worker thread a printer; **IPP
  Everywhere** (RFC 8010 encoding in `Ipp.Messages`, HTTP/1.1 with
  chunked bodies in `Ipp.Http`): `Get-Printer-Attributes` for the
  formats, then the document as the printer takes it, else made: text
  to PDF, PDF by libpdf and images by libimage rendered to **PWG
  raster** (`Pwg.Raster`: the 1796-byte page header, PackBits-like
  lines) or **URF**, at the printer's resolution and media; `Print-Job`,
  `Get-Job-Attributes` until it ends (two minutes), `Cancel-Job`, three
  tries. A legacy USB printer gets the bytes raw or a format its
  device ID's `CMD` lists. Users cancel their own jobs; root and the
  `wheel` group anyone's and manage printers.
- **print** (`print [-P printer] [-t title] [-n copies] [-T type]
  [--raw] [-w] [file...]`, `printers`, `queue`, `cancel`, `add`,
  `remove`, `info`, `wait`), and the **print dialog**: Notepad and Paint
  list the service's printers with the configured ones and send to
  them (`Configuration.Printers.SendToPrintService`).
- **Scanning** (`scan`): eSCL (Mopria 2.x) over IPP over USB (the same
  pipe, through the service's `PrintHttp` exchange) or the network
  (`-u http://host[:port]/eSCL`): `ScannerCapabilities`, the settings
  chosen (resolution, color mode, the platen), `ScanJobs`,
  `NextDocument` until 404, written as PNG, JPEG or PDF (JPEG pages put
  in a PDF as they are, `DCTDecode`).
- **goodix-fingerprint** (vendor 27c6, its vendor interfaces; products
  not in libfprint's goodixmoc list are refused at the start): the
  match-on-chip protocol (`Goodix.Protocol`: the 8-byte header with its
  CRC-8, the CRC-32 over the package, finger ids), one command at a
  time with its acknowledgement (2 s) and answer (5 s, unbounded for a
  touch), packages assembled from bulk IN; the start (version, an
  `APP` firmware, the sensor configuration written to flash, the
  template list, cleared if it cannot be read), enrolment (12 touches
  for the 609c family, quality and coverage against the configuration,
  overlap with the last touch, the finger lifted between, the
  duplicate check, the commit), identification, list, delete, cancel.
  The power button shield is set around each enrolment and
  identification.
- **The fingerprint service** (`fingerprintservice`, port
  `fingerprint`): who enrolled which template, in
  `/etc/fingerprints/USER` (the folder `rwx------`, the files
  `rw-------`, root's: only the service reads them); the prints never
  leave the reader. A verification is the reader identifying the finger
  among all its templates; it matches only if the template is one of the
  user's. Anyone enrols, verifies, lists and deletes their own fingers;
  another user's only root. Verifications and enrolments go to the
  Security log.
- **fingerprint** (`readers`, `enroll [-u USER] [FINGER]`, `verify`,
  `list`, `delete`), `Fingerprint.Client` for programs, and **login**:
  a user with fingers enrolled is asked to touch the reader before the
  password prompt (15 s; a wrong finger or no touch falls back to the
  password).
- **usb-ccid** (class 0Bh): the CCID class descriptor, slots and
  `NotifySlotChange`, power on with the ATR parsed (ISO/IEC 7816-3:
  TA1, the specific mode, T=1's IFSC, BWI, CWI and EDC, the TCK) and
  the protocol chosen; `SetParameters` unless the reader sets them
  from the ATR (at the default rate unless it negotiates PPS itself);
  APDU-level readers given the APDU (chained both ways), TPDU-level
  ones driven in T=0 (6Cxx, 61xx with GET RESPONSE) and T=1 (the IFSD
  told, I-blocks chained in IFSC pieces, the card's chaining, WTX with
  its BWI on the next XfrBlock, IFS requests, three retries); time
  extensions; character-level readers refused.
- **The smart card service** (`smartcardservice`, port `smartcard`):
  each slot a reader; a PC/SC-like API (`Smartcard.Client`): readers,
  connect (shared or exclusive), transmit, disconnect (leave, reset,
  unpower), status, waiting for a change; the first connection powers
  the card, the last to go powers it off. **smartcard** (`readers`,
  `atr`, `apdu`, `wait`).
- **Virtual devices for QEMU** (`driver.test=`): `usb-virtual-printer`
  (`Relay.VirtualPrinter`: an IPP over USB printer of PWG raster and
  URF at 75 dpi that reads each job's first page header, with an eSCL
  scanner in `Relay.VirtualScanner` that gives a JPEG page) and
  `usb-virtual-fingerprint` (`Relay.VirtualFingerprint`: a Goodix
  reader that keeps ten templates, makes the first touch of an
  enrolment off center and identifies the finger enrolled last). Both
  answer from a thread of their own, a packet at a time, held when the
  relay holds the endpoint.

## Not built: raw access and libusb

Item 6 of the stage was not started: the ABI is defined (protocol 1.3,
`ControlUsbRawList`, `ControlUsbRawOpen`, `ControlUsbRawAuthorize`,
`TAbiUsbRawList`, `TAbiUsbRawOpen`), nothing implements it. What it
needs:

1. **/dev/usb in the kernel** (`kernel/relay`, a unit of its own):
   `ControlUsbRawList` walking the USB topology (each device, its
   interfaces, and whether a kernel driver, a relay or a program has
   each); `ControlUsbRawOpen` making a relay with no driver host for an
   unbound interface (`BindUsbInterfaceToRelay` without the host's
   start) and a grant (`CreateDeviceGrant`) for the calling process
   with `GrantUsbRawAccess`, released when the handle closes or the
   process ends (the relay unbound, the ledger checked);
   `ControlUsbRawAuthorize` for the driver service.
2. **The permission model**: root opens any unbound interface; others
   only what the driver service authorized for their process, and never
   a class the system drives (hubs, storage, HID keyboards and
   pointers, audio, video, networking, wireless). The driver service
   would authorize by rules in its settings (vendor and product, or
   class, to a group), as udev rules do.
3. **The libusb port** (`ports/libusb`, LGPL-2.1, a port): a
   `freepascalos` backend (`os/freepascalos_usb.c`) over the grant: the
   bus ring in C (submission and completion entries as
   `Driver.GrantUsbBus` uses them), `ControlGrantUsbReadConfiguration`
   for descriptors, events through the ring's wait handle; hot plug
   from `/dev/devices` events.
4. **lsusb** over `ControlUsbRawList`, and a libusb test program for
   QEMU (an unbound device such as `usb-mtp`).

## Tests and measurements

- **usb-driver-replay-test** (host; 341 checks): usb-serial on modelled
  FTDI, CP210x, CH34x and CDC ACM adapters and its rates against
  Linux's; usb-printer on a modelled IPP over USB printer (the setting
  chosen and selected, `GET_DEVICE_ID`'s `wIndex`, the registration,
  bytes out in order in 4 KiB pieces, the answer back, a failed write,
  the reset, the service's channel closing, the unplug) and a legacy
  one, and the grant policy; goodix-fingerprint on a modelled reader
  (the CRCs against check values, a package byte for byte, the sensor
  configuration's CRC, a finger id's layout, packages cut across reads;
  the start, an enrolment of 12 touches with one retry, identification,
  list, delete, busy, cancel with the late answer ignored, a 2 s
  timeout, a wrong CRC, a boot loader firmware refused, an unreadable
  list clearing the reader); usb-ccid (a message's bytes, QEMU's class
  descriptor, ATRs with a wrong TCK, SetParameters, T=0 on a modelled
  card, T=1 with chaining both ways, WTX and a bad LRC; the driver on
  TPDU and APDU readers with cards put in and taken out, a time
  extension, a timeout, the unplug); the manifests of all four.
- **print-test** (host; 47 checks): IPP encoding byte for byte and
  decoding, PWG raster and URF headers and line compression both ways,
  HTTP with every split of the bytes (lengths, chunked, to the end),
  printer URIs, eSCL capabilities and settings XML, the scan PDF.
- **usb-u3-driver-test** (QEMU, `U3_TESTS=serial,printing,fingerprint,smartcard`):
  - *serial*: QEMU's FTDI adapter plugged in (`/dev/serialN`), sending,
    echo, `crash-every`, unplugged while open, the ledger clean;
  - *printing*: the virtual printer registered with its formats, text
    printed as PWG raster (the printer read 619x877, A4 at 75 dpi), the
    queue, `crash-every` with a job sent meanwhile completed and the
    printer back under its name; `scan caps` and scans to PNG, JPEG and
    PDF through the pipe; `scripts/ipp-test-server.py` on the host: a
    network printer added by URI took text as PDF, one of URF only got
    URF, the network scanner gave a PDF of its JPEG page;
  - *fingerprint*: the virtual reader registered, a finger enrolled in
    12 touches (one asked again), its file root's alone, enrolled twice
    refused, verified, another user refused, **root logged in by a
    touch**, `crash-every` with the finger still verifying afterwards,
    a second finger deleted;
  - *smartcard*: QEMU's usb-ccid plugged in, registered with an empty
    slot, no card on power on, no change while waiting, `crash-every`,
    unplugged with the ledger clean and the reader gone from the
    service. QEMU here has no card emulation (`ccid-card-emulated`
    needs NSS); APDUs are the host test's.

## What to try on real hardware

- **The Framework 16's fingerprint reader** (27c6:609c):
  `fingerprint readers` (the firmware version), `fingerprint enroll`
  (12 touches; how often it asks to center the finger), `verify` with
  the enrolled finger and another, login. If it says the firmware is
  not `APP`, the reader needs fwupd's update first. A reader with
  templates from Linux is cleared only if its list cannot be read.
- **A USB serial adapter** (FTDI, CP210x, CH34x, a CDC ACM board):
  `serial list`, a loopback at 115200 and at an odd rate.
- **A USB printer**: an IPP over USB one should appear in
  `print printers` with its formats; print text, a PDF and an image.
  A legacy printer gets raw data or what its `CMD` lists (PCL from the
  print dialog is not made). A network printer: `print add NAME
  ipp://ADDRESS/ipp/print`.
- **A scanner**: an IPP over USB multifunction printer's (`scan -d
  PRINTER`) or a network one's (`scan -u http://ADDRESS/eSCL`).
- **A smart card reader and card** (a CCID reader, a bank or identity
  card, a YubiKey's CCID interface): `smartcard readers`, `smartcard
  atr`, `smartcard apdu 00A404000E315041592E5359532E4444463031`
  (select the payment directory).

## Design corrections from U3

- **Class services are a driver class, not a relay class.** The design
  had each new driver publish a kernel class. Printers, fingerprint
  readers and smart card readers have no kernel class worth having:
  their users are a service's (spooling, templates, sharing among
  programs). `DriverClassService` publishes nothing, and the manifest's
  `[service] port` gives the driver a channel to the service; a
  restart is the service seeing the driver register again.
- **The fingerprint reader is a native driver, not libfprint over
  libusb.** Open question 8 is settled: the reader matches on its chip,
  so the driver is a few hundred lines of command sequencing, and
  libfprint's GLib dependency would have been the larger port. libusb
  stays for programs.
- **The printing system is the native print service, not CUPS.** IPP
  Everywhere printers (and every IPP over USB one) need no driver, only
  the formats they list; the service renders with the system's own
  PDF and image libraries. CUPS remains a possible port for legacy
  printers' filters.
- **A printer class grant needs the alternate setting's endpoints.**
  IPP over USB lives in an alternate setting of the printer's
  interface: the relay grants the bulk endpoints of every setting of
  a granted interface and the printer class's `GET_DEVICE_ID` (whose
  `wIndex` high byte names the interface).
- **Vendor-interface matches need a product check in the driver.** A
  manifest holds 16 matches; goodixmoc's list is 32 products, so the
  manifest matches the vendor's vendor-specific interfaces and the
  driver refuses products it does not know, as usb-serial does for
  FTDI.
- **Raw access is a stage of its own.** It needs relays without a host,
  grants held by programs, a permission service and a C port of the
  bus ring; it is the remaining item of U3.
