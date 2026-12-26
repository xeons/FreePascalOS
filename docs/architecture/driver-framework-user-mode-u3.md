# Driver framework: user-mode drivers, U3 as built

<!-- summary: user-mode drivers stage U3 as built: protocol 1.3 (the serial class through the relay, class service drivers, raw access ABI), usb-serial (CDC ACM, FTDI, CP210x, CH34x, PL2303), usb-printer with the print service (IPP Everywhere, PWG raster, URF, network printers by URI, ipps, DNS-SD discovery, kept across its restart) and eSCL scanning, goodix-fingerprint with the fingerprint service and login, usb-ccid (PPS) with the smart card service, the virtual printer, scanner and reader, tests, raw access for programs (/dev/usb, lsusb, the driver service's usbaccess port, the libusb port), what to try on real hardware, corrections to the design -->

Status: **built** (stage U3 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U2](driver-framework-user-mode-u2.md).
This note says what exists, how it was tested, and where building it
changed the design.

| Stage | State | Where |
|---|---|---|
| U0 to U2 | built | [U0](driver-framework-user-mode-u0.md), [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md) |
| **U3** | built: USB serial, printing and scanning, the fingerprint reader, smart card readers, each a package in `/lib/drivers` with its manifest, matched through the driver index, run under `crash-every` and its service or command; host tests on modelled devices and QEMU tests pass; raw access for programs: `/dev/usb`, `lsusb`, the driver service authorizing users by `/etc/drivers/usb-access`, the libusb port with its own back end; real devices untested | `userland/lib/drivers/{usb-serial,usb-printer,goodix-fingerprint,usb-ccid}`, `userland/system/{printservice,fingerprintservice,smartcardservice}`, `userland/commands/{serial,print,scan,fingerprint,smartcard}`, `userland/system/login.pas`, `userland/system/driverservice/DriverService.UsbAccess.pas`, `userland/commands/administration/lsusb.pas`, `ports/devel/libusb`, `kernel/relay` (`Relay.UsbRaw`, `Relay.SerialClass`, `Relay.SerialPortFiles`, `Relay.VirtualPrinter`, `Relay.VirtualScanner`, `Relay.VirtualFingerprint`, changes in `Relay.UsbDevices`, `Relay.UsbPolicy`) |
| U4 to U6 | built: [U4](driver-framework-user-mode-u4.md), [U5](driver-framework-user-mode-u5.md), [U6](driver-framework-user-mode-u6.md) | |

## What exists

- **Protocol 1.3** (`DriverProtocolMinor = 3`, `shared/Abi.Drivers.inc`):
  the serial port class through the relay (`DriverClassSerial`,
  `DriverControlSerial*`), **class service drivers**
  (`DriverClassService`: the relay publishes nothing; the driver serves
  a user-mode service), vendor requests to the device for a grant whose
  interfaces are all the grant's or vendor-specific
  (`GrantUsbVendorDeviceRequests`), bulk IN streamed through the bus
  ring with the endpoint held while the ring is full, and the ABI of
  raw access (`ControlUsbRaw*`, `GrantUsbRawAccess`; see "Raw access",
  which added `ControlUsbRawReadDescriptors`).
- **Class services.** A manifest's `[service] port = "NAME"` makes the
  driver service connect to that port (as root) when it starts the
  host and pass the channel; `TDriver.ServiceChannel` is it, and the
  host calls `ServeService` when it is readable. The service tells the
  driver's registration from a program's by the peer's user (`driver`
  or root). When the driver crashes and restarts, it registers again
  on a new channel, and each service gives the device back its name
  (the printer by its IEEE 1284 device ID, the reader by its place).
- **usb-serial** (CDC ACM, FTDI with `ftdi_sio`'s divisors, CP210x,
  CH34x, PL2303) as `/dev/serialN` through `Relay.SerialClass` and
  `Relay.SerialPortFiles`; `serial list` shows USB ports. **PL2303**
  (`UsbSerial.Pl2303`, Linux's `pl2303.c` read for behaviour): the type
  from the device descriptor (class 02h or an 8 byte control packet:
  the H; USB 1.1: HX, bcdDevice 400h HXD; USB 2.0: the G chips, except
  300h and 500h answering the HX status read, the TA and TB), Prolific's
  start sequence on the older chips, rates in Prolific's list direct
  and others as Linux's divisors (the TA's and TB's of their own; any
  rate direct on a G chip), each type's highest rate, flow control by
  reading and writing register 0 (0Ah on the G chips), the status byte
  of the interrupt endpoint. It matches Prolific's vendor interfaces
  (the driver index's 16 matches leave room for one): rebadged
  adapters with their own vendor id (ATEN's UC-232A and the like) need
  a match of their own.
- **usb-printer** (class 07/01/\*): finds the printer settings of its
  interfaces (it claims the printer's other interfaces), picks IPP over
  USB (7/1/4, selecting that alternate setting) over a bidirectional or
  unidirectional one, reads the IEEE 1284 device ID (`GET_DEVICE_ID`,
  the interface in `wIndex`'s high byte, the setting in its low one)
  and registers with the print service; then it is a pipe: the
  service's bytes on bulk OUT in 4 KiB pieces, two in flight, bulk IN
  (two reads of 1 KiB posted) back to the service.
- **The print service** (`printservice`, port `print`): printers on
  USB (from usb-printer) and on the network by URI (`ipp://host[:port]/path`
  or `ipps://`), kept in `/var/lib/print/printers`; a spooled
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
  - **ipps and https** (`Ipp.Transports`, libtls): a printer's
    certificate is taken if the system's roots vouch for it, else by
    its SHA-256 fingerprint, learnt on the first connection and kept
    with the printer (the list's third column), as CUPS does: a printer
    whose certificate changed is refused until it is added again. `scan
    -u https://...` takes the scanner's and prints its fingerprint.
  - **Its own restart**: a usb-printer host's channel to the service is
    made by the driver service when the host starts, so a print service
    started again has none to the printers already plugged in. Once its
    port is open it asks each running usb-printer relay to restart its
    host (`ControlRelayRestart`, not counted against the restart limit;
    `PrintService.UsbPrinters`), and the new hosts register again. This
    also covers a service that starts after the printers at boot.
- **DNS-SD discovery** (`Dnssd.Messages`, `Dnssd.Browser`; `print
  discover`, `scan discover [-s HOST:PORT] [-t SECONDS]`): one-shot
  multicast DNS queries (RFC 6762 5.1: from a port of its own, the
  questions' unicast-response bit, so answers come back by unicast) to
  224.0.0.251 and ff02::fb for `_ipp._tcp`, `_ipps._tcp` (printers) or
  `_uscan._tcp`, `_uscans._tcp` (eSCL scanners); PTR, SRV, TXT (`rp`,
  `rs`, `ty`), A and AAAA records, names compressed; the SRV, TXT or
  address records an answer left out are asked for once; the URIs made
  from them (an IPv4 address first, link-local IPv6 needing a zone).
  `-s` sends the queries to one server by unicast instead. The network
  stack's multicast (`IP_ADD_MEMBERSHIP`, `IPV6_JOIN_GROUP`, IGMP and
  MLD reports) is there; a resident responder (announcing this
  machine's services) and continuous browsing are not built.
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
  not in libfprint's goodixmoc list are refused at the start; the serial
  number read first from its string descriptor, which goodixmoc expects
  to end in `B0`: a warning otherwise, as there, and the serial shown in
  `fingerprint readers`): the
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
  identification. libfprint also resets the device on its port before
  claiming it; that needs a bus ring operation the relay does not have
  (`UsbResetDevice` exists in the kernel; a `DriverUsbResetDevice`
  operation or a manifest flag the relay acts on before starting the
  host would be an ABI addition), so it is not done.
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
  from the ATR, after a **PPS exchange** (ISO/IEC 7816-3, 9; pcsc-lite's
  ccid read for behaviour) when a TPDU-level reader does not negotiate
  itself: TA1's rate if the reader's default clock and highest rate
  allow it, else TA1's Fi with the largest lower Di that fits, or the
  protocol chosen not the card's first; the card's echo checked (PPS1
  left out: the default rate); a refused or unanswered PPS powers the
  card off and on again at the default rate with its first protocol. A
  card in a specific mode gets no PPS (TA1 unless TA2 says implicit);
  APDU-level readers that do not negotiate stay at the default rate;
  the reader's list of data rates (`GET_DATA_RATES`) is not read;
  APDU-level readers given the APDU (chained both ways), TPDU-level
  ones driven in T=0 (6Cxx, 61xx with GET RESPONSE) and T=1 (the IFSD
  told, I-blocks chained in IFSC pieces, the card's chaining, WTX with
  its BWI on the next XfrBlock, IFS requests, three retries); time
  extensions; character-level readers refused.
- **The smart card service** (`smartcardservice`, port `smartcard`):
  each slot a reader; a PC/SC-like API (`Smartcard.Client`): readers,
  connect (shared or exclusive), transmit, disconnect (leave, reset,
  unpower), status, waiting for a change; the first connection powers
  the card (programs connecting while it powers on wait for the same
  power on, and a card everyone left meanwhile is powered off again),
  the last to go powers it off. **smartcard** (`readers`,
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

## Raw access: /dev/usb, lsusb and libusb

A program talks to a USB interface no driver has through **/dev/usb**
(`kernel/drivers/usb/Relay.UsbRaw.pas`; anyone may open it, rw-rw-rw-):

- `ControlUsbRawList` (`TAbiUsbRawList`): every configured device under
  the device tree's lock: ids, speed, place ("1-2.4"), node, and each
  interface with its class and who has it (`UsbRawUnbound`,
  `UsbRawKernelDriver`, `UsbRawUserModeDriver`, `UsbRawProgram` with
  the process id).
- `ControlUsbRawReadDescriptors` (`TAbiUsbRawDescriptorPiece`, added
  in U3's raw stage): a device's descriptor and its configuration
  descriptor in pieces of `GrantUsbConfigurationPieceBytes`, by place,
  without opening anything (libusb's device list).
- `ControlUsbRawOpen` (`TAbiUsbRawOpen`): an interface whose node has
  no driver (state no driver or unbound; `ErrorBusy` otherwise) becomes
  a **program relay**: `BindUsbInterfaceForProgram` makes the binding
  and a relay of the service class with no host (`PhaseProgram`;
  `ProgramProcessId` instead of a host process), the node is bound to
  the driver `usb-raw` (registered late, with no match table, with the
  relay's stop), and a device grant with `GrantUsbRawAccess`, bound to
  the caller, goes into the caller's handle table: the result is the
  handle. Everything a host does with a grant works on it (describe,
  `OpenRing`, the bus ring, streams), checked by the same policy.
- The worker watches the grant's handle count: when the program closes
  it or ends, the relay is removed as a host's would be (fence, end,
  reclaim), then `ProgramLetGo` takes the interface back as an
  interface driver's stop does (its endpoints closed and pipes stopped
  by `UsbDisableInterface`, setting 0 put back, the node to no driver),
  so the next program or driver finds it fresh. Unplugged while open:
  the relay goes as any relay does, the ledger checks the node.
- **Permissions.** Root opens any interface no driver has. Anyone else
  only an interface the driver service authorized for their process
  (`ControlUsbRawAuthorize`, root's: 32 recent (interface, process)
  pairs), and never one of a class the system drives (hubs, storage,
  HID boot keyboards and mice, audio, video, wireless, CDC networking:
  `ErrorAccessDenied` whatever the rules say).
- **The driver service's port `usbaccess`**
  (`userland/system/driverservice/DriverService.UsbAccess.pas`): a
  program sends the place and interface (`TUsbAccessRequest`,
  `Sys.UsbAccess.AskUsbAccess`); the service reads
  `/etc/drivers/usb-access` each time (`WHAT GROUP` lines; WHAT is
  `VID:PID`, `VID:*`, `class=XX` or `*`; `Driver.UsbAccessRules`), the
  caller's groups, and authorizes the caller's process id (the channel
  peer's) or refuses; both answers go to the Security log. The shipped
  file gives everything to group `usb` (gid 30, new in `/etc/group`),
  as udev's `plugdev` rules do.
- **lsusb** (`userland/commands/administration/lsusb.pas`): the list
  (`-d VID:[PID]`, `-s PLACE`), `-v` for the descriptors, and `lsusb
  access PLACE N` to try an open (asking the driver service when
  refused).
- **libusb** (`ports/devel/libusb`, 1.0.29, LGPL-2.1-or-later): the
  library's core and POSIX event and thread code with a back end of
  its own, `files/freepascalos_usb.c`, built by
  `files/Makefile.freepascalos` (static and shared), with libusb's own
  examples `listdevs` and `testlibusb` built from the release unchanged
  and installed beside `libusbtest` (whose `bulk-read` times READ(10)
  commands on a USB stick for U6). Devices and
  descriptors come from the list; `libusb_open` opens the first
  interface it can (for control transfers), `libusb_claim_interface`
  each other one, each a grant with its bus ring mapped (the ring's
  indices, sleeping flags and barriers in C, as `DriverRings`); a
  thread per handle takes completions and hands them to libusb's event
  loop (`usbi_signal_transfer_completion`). A transfer longer than one
  4 KiB pool slot goes in slots one after another; cancelling is a
  `DriverRequestCancel` entry; `libusb_clear_halt` and
  `libusb_set_interface_alt_setting` are ring operations. A program
  not root that is refused asks the driver service and opens again.
  Hotplug: no `get_device_list`, the devices are the contexts' lists,
  kept in step with `/dev/usb`'s every half second by a thread.
  `libusb_kernel_driver_active` reads the list; detaching a driver is
  not offered. Not supported: isochronous transfers (the ring has
  them; the back end does not yet), bulk streams, another
  configuration, resetting a device.

## Tests and measurements

- **usb-driver-replay-test** (host; 390 checks): usb-serial on modelled
  FTDI, CP210x, CH34x, PL2303 and CDC ACM adapters and its rates against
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
  descriptor, ATRs with a wrong TCK and a specific mode, SetParameters,
  PPS (bit rates, TA1 or a lower Di, the request, echoes and refusals;
  the driver's PPS then SetParameters, a refused and a mute PPS
  powering the card on again), T=0 on a modelled card, T=1 with chaining both ways, WTX and a bad LRC; the driver on
  TPDU and APDU readers with cards put in and taken out, a time
  extension, a timeout, the unplug); the manifests of all four; the
  raw access rules (`UsbAccessRulesTests`).
- **print-test** (host; 64 checks): IPP encoding byte for byte and
  decoding, PWG raster and URF headers and line compression both ways,
  HTTP with every split of the bytes (lengths, chunked, to the end),
  printer URIs (ipps and https), eSCL capabilities and settings XML, the
  scan PDF, DNS-SD (a browse query byte for byte, an answer's PTR, SRV
  through compressed names, TXT, A and AAAA, the URIs made, cut answers
  refused, escapes).
- **usb-u3-driver-test** (QEMU, `U3_TESTS=serial,printing,fingerprint,smartcard,raw`):
  - *serial*: QEMU's FTDI adapter plugged in (`/dev/serialN`), sending,
    echo, `crash-every`, unplugged while open, the ledger clean;
  - *printing*: the virtual printer registered with its formats, text
    printed as PWG raster (the printer read 619x877, A4 at 75 dpi), the
    queue, `crash-every` with a job sent meanwhile completed and the
    printer back under its name; `scan caps` and scans to PNG, JPEG and
    PDF through the pipe; `scripts/ipp-test-server.py` on the host: a
    network printer added by URI took text as PDF, one of URF only got
    URF, the network scanner gave a PDF of its JPEG page; `print
    discover` and `scan discover` against the server's DNS-SD responder
    (by `-s`: QEMU's user network carries no multicast to the host),
    the scanners' host address asked for after; an `ipps` printer
    (Python's TLS, a self-signed certificate) printing with its
    fingerprint kept, a scan over https; the print service restarted and
    the USB printer back with the network ones, printing;
  - *fingerprint*: the virtual reader registered (its serial read), a finger enrolled in
    12 touches (one asked again), its file root's alone, enrolled twice
    refused, verified, another user refused, **root logged in by a
    touch**, `crash-every` with the finger still verifying afterwards,
    a second finger deleted;
  - *smartcard*: QEMU's usb-ccid plugged in, registered with an empty
    slot, no card on power on, no change while waiting, `crash-every`,
    unplugged with the ledger clean and the reader gone from the
    service. QEMU here has no card emulation (`ccid-card-emulated`
    needs NSS); APDUs are the host test's;
  - *raw*: QEMU's usb-mtp (no driver takes MTP) and usb-kbd: `lsusb`
    lists both (the keyboard's interface the kernel's), `lsusb -v` reads
    the descriptors; `libusbtest list`, `control` (GET_STATUS, the
    device descriptor, the product string) and `mtp` (GetDeviceInfo:
    the command, a 201 byte data container and the OK response by bulk
    transfers) as root, the interface free again afterwards and a
    second program's bulk transfers working; the keyboard's interface
    busy; the user refused by the driver service, then authorized by a
    rule for its group, both in the Security log; `libusbtest hotplug`
    seeing the device leave and come back; libusb's `listdevs` (both
    devices with their bus, address and port) and `testlibusb -v` (the
    MTP device's strings read by control transfers, both devices'
    descriptors, the keyboard's without opening it); the ledger clean.

## What to try on real hardware

- **The Framework 16's fingerprint reader** (27c6:609c):
  `fingerprint readers` (the firmware version), `fingerprint enroll`
  (12 touches; how often it asks to center the finger), `verify` with
  the enrolled finger and another, login. If it says the firmware is
  not `APP`, the reader needs fwupd's update first. A reader with
  templates from Linux is cleared only if its list cannot be read.
- **A USB serial adapter** (FTDI, CP210x, CH34x, PL2303, a CDC ACM board):
  `serial list`, a loopback at 115200 and at an odd rate.
- **A USB printer**: an IPP over USB one should appear in
  `print printers` with its formats; print text, a PDF and an image.
  A legacy printer gets raw data or what its `CMD` lists (PCL from the
  print dialog is not made). A network printer: `print add NAME
  ipp://ADDRESS/ipp/print`, or `print discover` first (multicast DNS on
  a real network; an `ipps://` printer's certificate fingerprint is in
  `/var/lib/print/printers` after the first job).
- **A scanner**: an IPP over USB multifunction printer's (`scan -d
  PRINTER`) or a network one's (`scan -u http://ADDRESS/eSCL`).
- **libusb**: `lsusb`, then `libusbtest list`; a device no driver
  takes (a microcontroller board in its boot loader, an SDR stick, a
  phone's MTP interface) with a libusb program (`libusbtest control
  VID:PID`; ported tools as they come).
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
- **Raw access is a relay without a host.** The grant goes to the
  program and the relay's worker watches its handle count instead of a
  host process; ending it is a host's end followed by an interface
  driver's stop, because the xHCI side keeps endpoints and pipes open
  across a host's restart (which wants them) but the next program must
  find them closed. Descriptors are read through `/dev/usb` before
  anything is opened (`ControlUsbRawReadDescriptors`), since libusb
  lists every device's configuration without opening it. Hot plug
  reads the list rather than `/dev/devices` events: the list is what
  the back end needs, and half a second is soon enough for libusb's
  callbacks.
