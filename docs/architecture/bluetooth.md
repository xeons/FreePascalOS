# Bluetooth

<!-- summary: USB transport, Intel firmware setup, HCI, L2CAP (LE credit channels), pairing (SSP, LE SC), the profiles in the Bluetooth service as BlueZ has them (SDP, AVDTP, AVRCP, the HFP AT layer, GATT, HOGP over /dev/uhid) on /dev/l2cap and /dev/rfcomm, the kernel's A2DP media stream, voice links and classic HID, restart recovery, tests, limits -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Bluetooth

Bluetooth from the USB adapter to the desktop: a USB transport and
Intel's firmware setup (`kernel/drivers/bluetooth`), the host stack
in the kernel (`kernel/bluetooth`, units `Bluetooth.*`: HCI, L2CAP,
pairing, RFCOMM, voice links, classic HID, the A2DP media stream),
`/dev/bluetooth` for the Bluetooth service in user mode
(`/bin/bluetoothservice`), which keeps the bonds, runs the profiles
(SDP, AVDTP, AVRCP, the hands-free AT layer, GATT and HOGP) on the
kernel's channel devices as BlueZ's bluetoothd runs them on Linux's
sockets ("Profiles in the service"), and serves the programs people
use (`bluetooth`, the Control Panel's Bluetooth page, the taskbar's
Bluetooth icon).

```
  bluetooth   Control Panel (Bluetooth)   taskbar (Desktop.BluetoothIndicator/Popup)
        \___________ port "bluetooth" (Sys.BluetoothService) ___________/
  Bluetooth service: bonds and HID descriptors in /etc/bluetooth/devices, power, questions,
  sound routing; profiles: SDP, AVDTP (A2DP setup), AVRCP, HFP/HSP AT, GATT, battery, HOGP
==== /dev/bluetooth: controls 700-716, events | /dev/l2cap | /dev/rfcomm | /dev/uhid ====
  Bluetooth.Thread       one thread per controller: setup, events, timers, audio, sending
  Bluetooth.Events       HCI events          Bluetooth.Discovery  inquiry + LE scan
  Bluetooth.Profiles     connecting devices, bringing up their profiles when secured
  Bluetooth.Pairing      BR/EDR: SSP, PIN, link keys      Bluetooth.Smp  LE security manager
  Bluetooth.Connections  ACL links, reassembly            Bluetooth.L2cap  channels, signalling
  Bluetooth.L2capDevice  /dev/l2cap        Bluetooth.RfcommDevice  /dev/rfcomm
  Drivers.UserHid        /dev/uhid (HID devices a process carries)
  Bluetooth.HidHost      HID (BR/EDR)      Bluetooth.Audio  A2DP media stream (SBC)
  Bluetooth.HandsFree    the voice link bound to the service's AT state
  Bluetooth.HidInput     reports into the HID stack (keyboards, pointers, keys, gamepads)
  Bluetooth.Controller   command queue and credits, ACL queue, receive ring
=========== transport routines (Bluetooth.Controller.TBluetoothTransport) ===========
  Drivers.BluetoothUsb (class E0/01/01, Intel ids)      IntelBluetooth.Setup (firmware download),
                                                         QualcommBluetooth.Setup (ROME rampatch, NVM)
```

The pure parts are separate units with no kernel dependencies, tested on
the host (`make bluetooth-test`): `Bluetooth.Packets` (HCI and ACL
headers, little-endian readers and writers), `Bluetooth.AclReassembly`,
`Bluetooth.L2capSignals`, `Bluetooth.SdpElements`,
`Bluetooth.AdvertisingData`, `Bluetooth.A2dpCodec`,
`Bluetooth.SmpCrypto` (c1, s1, f4, f5, f6, g2, ah over AES-CMAC),
`Bluetooth.Sbc*` (the SBC encoder), `IntelBluetooth.Version` (Read
Version answers, firmware names) and `IntelBluetooth.SecureSend` (the
firmware file cut into Secure Send fragments).

Licensing: Linux's `net/bluetooth` and `drivers/bluetooth` are
GPL-2.0-only and BlueZ is GPL-2.0-or-later, so no code is translated
from them; their behaviour (the split, the order of requests, the
values in their headers) is followed. What Intel's
controllers expect (the vendor commands, their order, the firmware's
naming) was taken as behaviour, the rest from the Bluetooth Core
Specification 5.4, the HID, HOGP, A2DP, AVDTP and GAVDP profiles and
the SBC part of the A2DP specification.

## Bluetooth transport over USB

`Drivers.BluetoothUsb` drives what btusb's tables would
(`MatchUsbBluetooth` in `IntelBluetooth.Rules`): a device or interface
of class E0/01/01 (wireless controller, RF, Bluetooth). Intel's ids
take the Intel setup with btusb's flags: 8087:0025, 0026, 0029, 0032,
0033, 0035-0040, 0A2B, 0AAA (combined setup), 07DC (no wideband speech,
broken initial command credits, broken shutdown LED), 0A2A (no WBS,
shutdown LED), 0AA7 (shutdown LED); 07DA is a CSR part; any other
Intel device with a Bluetooth interface is left alone, and the 0A5A
RAM bootloader (a raw device in Linux) too. The next interface (SCO,
isochronous) is claimed with it and driven for voice links (see
"Voice links and the hands-free audio gateway").

- HCI commands go as class requests on the control endpoint (bmRequestType
  20h, request 0, value 0, index 0).
- Events come on the interrupt IN endpoint (usually 81h), a repeating
  transfer; an event longer than the endpoint's packet arrives in
  pieces and is put together by `Drivers.BluetoothUsbFrames` (pure)
  from its length byte.
- ACL data goes out on the bulk OUT endpoint (02h) and comes in on the
  bulk IN endpoint (82h), a repeating transfer of 1028 bytes
  (HCI_MAX_FRAME_SIZE, as btusb).
- In Intel's bootloader the controller answers Secure Send (FC09) and
  sends its vendor events on the bulk IN endpoint: the transport sends
  FC09 on bulk OUT and reads bulk IN as events until the operational
  firmware runs. Intel Reset (FC01) sent in the bootloader is answered
  by the transport itself (a Command Complete with status 0 queued as
  it goes), as btusb does: the bootloader resets without answering.
- `Reset` (Linux's hdev->reset, `btusb_intel_reset`): after a command
  timed out, the platform's ACPI reset method (`_PRR`'s power resource
  `_RST`, once until the next setup) if the Intel setup registered it
  through `_DSM`, otherwise a reset of the USB device on its port
  (`UsbResetDevice`), after which the endpoints restart and the whole
  setup runs again (Linux re-probes).

What arrives goes to the controller's receive ring (48 packets of up to
2056 bytes, under a spin lock, filled at interrupt time); the
controller's thread takes them. A suspend and resume marks the
controller for setup again (the firmware is gone; Linux's btusb has no
reset_resume, so a lost power means a new probe: the same full setup);
unplugging marks it gone, and the thread ends and frees it. The log
line:

```
[bluetooth] Port 1-5: Intel AX210 (8087:0032), events 81, ACL 82/02
```

## Intel firmware setup

`IntelBluetooth.Setup` follows btintel's `btintel_setup_combined` step
for step (the pure decisions in `IntelBluetooth.Rules`,
`IntelBluetooth.Version`, `IntelBluetooth.SecureSend`; the download
and boot with their recovery in `IntelBluetooth.Download`; ACPI in
`IntelBluetooth.Platform`):

1. HCI Reset first only for the broken-initial-credits or shutdown-LED
   devices. Intel Read Version (FC05, parameter FFh, 2 s). Exactly ten
   bytes with platform 37h is the legacy record: variants 0Bh, 0Ch,
   11h-14h take the legacy bootloader setup (with the WBS and broken LE
   coded PHY quirks and the MSFT opcode from 11h), 07h/08h (ROM parts)
   are refused as unsupported here. Otherwise TLV: the parser refuses
   an item shorter than its type (no item is required); the platform
   must be 37h; 11h-14h read the legacy record again (FC05 without
   parameter) and take the legacy bootloader setup; 17h-19h, 1Bh-1Fh,
   22h the TLV one. Every Intel controller gets the strict duplicate
   filter, simultaneous discovery and non-persistent diagnostics
   quirks; MSFT opcode FC1Eh from variant 11h on.
2. TLV (`btintel_set_dsm_reset_method` first): with `_PRR` on the
   controller's ACPI node (the USB port's node under the xHCI
   controller), `_DSM` (GUID AA10F4E0-81AC-4233-ABF6-3B2AC50E28D9)
   function 1 with 160 (the WDISABLE2 delay; not for GaP's VSEC) and
   function 3 with {01 00 type 00}. Then, all of btintel's flags
   cleared:
   - an operational image: the bootloader mode ends, BD_ADDR is checked
     for Intel's default (then the controller is unconfigured); the file
     is named and its build compared: the same build as the running one
     ("Firmware already loaded") goes on to the event mask; another
     build sends Intel Reset back to the bootloader (01 01 01 00) and
     the setup fails (the next one downloads);
   - the bootloader: no OTP address means no address of its own; the
     file (`intel/ibt-<cnvi>-<cnvr>.sfi`, from variant 1Eh the loader
     `-iml` in the bootloader and `-<firmware id>` after) must be at
     least 644 bytes; its Write Boot Params (found walking the whole
     file as commands from byte 0) gives the boot address, and a build
     equal to the bootloader's minimum build means the firmware is
     there already. Otherwise the CSS header version 00010000h, for
     variant 17h on the ECDSA marker 06h and version 00020000h, the
     RSA (engine 0) or ECDSA (engine 1) header, the payload from 644 or
     964 in four-aligned runs of whole commands, each in Secure Send
     (FC09) of at most 252 bytes, 10 s each; then 5 s for the bootloader's
     result (vendor event 06h, four bytes; a non-zero result fails).
     A failed send or a time-out sends the controller back to its
     bootloader (FC01 01 01 01 00, then 150 ms).
   - Intel Reset (FC01 00 01 00 01, the boot address; answered by the
     transport), 5 s for the bootup event (02h, six bytes), else back
     to the bootloader. Read Version again; DSBR (FC0A 00 00: BlazarI
     loader step 1, GaP and BlazarU firmware on USB, ScP loader; Linux
     never fills the value in); an intermediate loader gets the real
     firmware the same way. Then the DDC (`.ddc`, each record
     `len, id, value` in Intel Write DDC FC8B until one fails), the
     offload use cases (FC86), SAR from `BRDS` (legacy DDC records
     0131h-013Ch below BlazarI/FMP2, mutual 019Eh-01A3h and FE25 for
     GaP/FMP2), PPAG from `PPAG` (domain 12h, mode & 3 in FE0B, not on
     HrP2/JfP CNVr), Read Version once more; finally the Intel event
     mask (FC52 87 0C 00 00 00 00 00 00) and the firmware sequencer's
     status (FCB3), logged.
3. Legacy bootloader: Read Boot Params (FC0D, exactly 23 bytes; limited
   CCE refused), the file `intel/ibt-<variant>-<device revision>.sfi`
   (0Bh/0Ch, no build check) or `ibt-<variant>-<hw revision>-<fw
   revision>.sfi` (11h-14h), the RSA header and payload from 644, boot,
   DDC, Read Version, event mask. An operational 0Bh/0Ch gets only the
   event mask.

Closing (Bluetooth off, before reopening after a hardware error): HCI
Reset (10 s) and, for the shutdown-LED devices, Intel SW RF Kill
(FC3F). A Hardware Error event: HCI Reset and the exception info
(FC22 00, 13 bytes logged), then close and open without the vendor
setup. Intel Set Diagnostics (FC43) is only for a user who turns
diagnostics on in Linux and is not sent.

Log lines (the Framework 16's AX210):

```
[bluetooth] Intel TyP (AX210): bootloader, CNVi 00000410 CNVr 00000410, variant 17, firmware intel/ibt-0041-0041.sfi
[bluetooth] Found device firmware: intel/ibt-0041-0041.sfi
[bluetooth] firmware file: boot address 100800h, firmware version 75-39.26
[bluetooth] Waiting for firmware download to complete
[bluetooth] Firmware loaded in N ms
[bluetooth] Waiting for device to boot
[bluetooth] Device booted in N ms
[bluetooth] Found Intel DDC parameters: intel/ibt-0041-0041.ddc (N records)
[bluetooth] Intel TyP (AX210): firmware running, CNVi ..., build ...
[bluetooth] Fseq status: 00, executed ...
```

A failure is logged ("Intel setup failed: ...") and kept as the
controller's message, which `bluetooth status` and the Control Panel
show; the controller stays unusable until it is replugged or resumed.

The firmware files: `scripts/bluetooth-firmware.list` (the AX210's
`ibt-0041-0041`, the AX201's `ibt-0040-4150`/`ibt-0040-0041`, and a few
of the same generations), fetched by `make bluetooth-firmware` into
`~/Downloads/sources/linux-firmware` and copied to the system disk's
`/lib/firmware/intel` with `LICENCE.ibt-firmware`; never committed.

## Qualcomm ROME setup

btusb's `BTUSB_QCA_ROME` ids (twenty of them: QCA6174 and QCA9377 combo
cards' Bluetooth, e.g. 04CA:3015 on the Acer Spin SP111-31) get
`QualcommBluetooth.Setup` (btusb_main.c's `btusb_setup_qca`) before the
standard initialization: the target version by vendor request 09h
(`struct qca_version`, 20 bytes), its ROM in `qca_devices_table`
(`QualcommBluetooth.Rules`; an unknown ROM with a high half needs
nothing, any other is refused), the status by vendor request 05h, then
without `QCA_PATCH_UPDATED` (80h) `qca/rampatch_usb_<rom>.bin` -
refused unless its `qca_rampatch_version` names the same ROM and a
patch no older than the controller's - and without `QCA_SYSCFG_UPDATED`
(40h) `qca/nvm_usb_<rom>[_gf][_<board>].bin` (the board id when the
flag says multi-NVM; QCA2066's subdirectory). A file goes down as
`btusb_setup_qca_download_fw` sends it: its header (28 bytes for ROM
0302h's rampatch, 4 for an NVM) by vendor request 01h on endpoint 0,
20 ms, then 4 KiB packets on bulk OUT 02h with 3 s each. Quirks:
wideband speech, simultaneous discovery, and the enhanced synchronous
connection setup broken (`HCI_QUIRK_BROKEN_ENHANCED_SETUP_SYNC_CONN`:
SCO falls back to Setup Synchronous Connection, `EnhancedSetupUsable`).
Closing sends HCI Reset (`btusb_shutdown_qca`). Differences: btusb runs
it at every open (`setup_on_usb`), here at each start, resume and USB
reset (a radio off and on keeps the patch: the status bits say so); the
rampatch's size is checked before its version is read; no `set_bdaddr`,
no bt_en GPIO reset (USB cards have none). Before December 2026 the
controller ran from its ROM, unpatched. The files
(`rampatch_usb_00000302.bin`, `nvm_usb_00000302.bin`,
`LICENSE.QualcommAtheros-ath10k`) are in `scripts/bluetooth-firmware.list`.

## Broadcom over the UART (hci_bcm, the Raspberry Pi 5)

The Pi 5's CYW43455 has its Bluetooth on a UART, not USB:
`Drivers.BroadcomBluetooth` is Linux's `hci_bcm.c` with the serdev and
8250 parts it needs, and `BroadcomBluetooth.Setup` is btbcm.c's
initialization and patchram download with hci_bcm's speed changes
(pure logic over hooks, so `bluetooth-test` runs it against a modelled
chip). Built in on arm64; also a module (`hci-bcm`, rule
`dt:brcm,bcm7271-uart`).

- **The UART.** `brcm,bcm7271-uart` (the BCM2712's 8250, PORT_BCM7271:
  a 32-byte FIFO loaded 32 at a time, FCR ENABLE_FIFO | R_TRIG_01 (40h),
  auto flow control), `reg-shift` 2, 32-bit access, the clock from
  `clock-frequency` (96 MHz). The driver declines a UART without a
  child of hci_bcm's compatibles (13 of them). The divisor is
  8250's rounded one, (clock + speed * 8) / (speed * 16).
- **The child.** `brcm,bcm43438-bt`: `max-speed` 3000000, no
  `brcm,requires-autobaud-mode`, `shutdown-gpios` on gio 29 (BT_ON),
  no host wake. `drive_rts_on_open` as Linux sets it for bcm43438-bt
  and bcm4349-bt. If the GPIO controller has no driver yet the setup
  waits for it for up to 10 s (Linux defers the probe), then says
  `shutdown-gpios' controller (BT_ON) has no driver`.
- **Open and setup** (hci_uart_setup and bcm_setup), in order: flow
  control and RTS off, power on (BT_ON high, 100 ms), flow control and
  RTS on; host 115200 Bd; Broadcom's Update UART Baud Rate (FC18) to
  the operating speed (above 3 Mbd FC45 sets the UART clock to 48 MHz
  first), the host to it; btbcm_initialize: Reset (0C03, 100 ms),
  Read Local Version (1001), Read Verbose Config (FC79), Read
  Controller Features (FC6E), Read Local Name (0C14); the chip name from
  the UART subversion table (6119h is BCM4345C0); the patch, tried as
  `brcm/BCM4345C0.raspberrypi,5-model-b.hcd`, `brcm/BCM4345C0.hcd`,
  then `brcm/BCM.<board>.hcd` and `brcm/BCM.hcd`; Download Minidrive
  (FC2E), 50 ms, the file's records, 250 ms; host back to 115200, FC18
  again, host at speed; btbcm_finalize: the initialization again, Read
  BD_ADDR (1009) checked against Broadcom's default addresses (a
  default one gets `INVALID_BDADDR`: `BCM: Using default device
  address`), the strict duplicate filter quirk. A corrupt patch fails
  the second initialization, as on Linux.
- **Receive.** The interrupt only moves the FIFO into an 8 KiB ring
  (the head published after a barrier) and queues a deferred call; the
  ring full, it masks the receive interrupt until drained. The deferred
  call feeds the H4 parser (h4_recv_buf's table: ACL, SCO, events, ISO,
  and Broadcom's LM_DIAG (07h, 63 bytes) and the null, 31h and 34h
  vendor packets) and hands whole packets to the HCI core. A byte no
  packet type starts is counted and dropped, as h4_recv_buf drops it.
- **Transmit**: polled on THRE, 32 bytes per FIFO load, 1 s until `the
  UART did not send (CTS held off)`.
- **Firmware**: `BCM4345C0.hcd` is not in linux-firmware. `make
  bluetooth-firmware`'s fetch (scripts/fetch-gpu-firmware.sh) takes it
  from the RPi-Distro bluez-firmware repository (a shallow sparse clone
  into `~/Downloads/sources/bluez-firmware-rpi`; that repository's
  links name `BCM4345C0.raspberrypi,5-model-b.hcd` as the same file),
  and `scripts/bluetooth-firmware-rpi.list` puts it on the system disk
  as `/lib/firmware/brcm/BCM4345C0.hcd` with `LICENSE.cypress` and a
  `WHENCE.bluetooth-rpi`; never committed.

What a Pi 5 logs:
```
[hci_bcm] the Bluetooth UART, operating speed (Bd) 3000000
[hci_bcm] chip BCM4345C0
[hci_bcm] loaded brcm/BCM4345C0.hcd
[hci_bcm] local name BCM4345C0 ...
```
then the HCI core's lines as for USB controllers. Failures: `BCM:
firmware Patch file not found` (the ROM runs; the system disk lacks
the file), `BCM: Patch failed` / `the patch failed: the controller runs
its ROM`, `Failed to set baudrate` (the UART stays at 115200),
`BCM: Download Minidrv command failed`, `No reset resource, using
default baud rate`, and a command timeout from the HCI core when the
chip does not answer at all (BT_ON, or the UART's pins).

Differences from Linux: no runtime power management or host wake (the
Pi 5 has no host-wake line), no ACPI and no `brcm,bt-pcm-*` settings
(the Pi 5 routes no PCM), the UART is driven by the Bluetooth driver
itself rather than a serdev tty, and stopping the driver is refused
(the controller is kept).

## HCI core

`Bluetooth.Controller` holds a controller: the transport's routines,
the vendor setup and shutdown, the receive ring, and two queues that
keep to the controller's flow control.

- Commands (up to 32 waiting): sent while the controller grants
  command credits (Num_HCI_Command_Packets of Command Complete/Status);
  one waits for its answer at a time where needed
  (`RunControllerCommand`, used by the setup and the Intel steps), the
  others are queued (`QueueCommand`). The command timer is Linux's: a
  command not answered in 2 s is given up ("command XXXX tx timeout"),
  one credit is given back and the transport resets the controller
  (not for the initialization's own HCI Reset, which Linux sends with
  the timer off).
- ACL (48 fragments of up to 1024 bytes): fragments of each L2CAP frame
  sized to the controller's buffers, sent while the controller has
  buffers (ACL and LE credits, or shared ones when LE has none of its
  own), counted per link and given back by Number Of Completed
  Packets. A link that goes away gives its credits back.

`Bluetooth.InitSequence` (pure) lists hci_sync's steps; for each it
gives the command to send now, or none, from what the controller said
so far (features pages 0-2, supported commands, LE features) and the
host's settings (bluetoothd's defaults: SSP, LE and Secure Connections
on, link security off, connectable; wideband speech on where the vendor
setup says the controller has it); `AbsorbInitReply` takes the answers
in as hci_event.c does (the host features bits written, max page, page
scan values, erroneous data reporting, data lengths, MSFT features).
`Bluetooth.ControllerSetup` runs them; a failed command ends the
initialization, except the codec reads, MSFT and the writes of powering
on that Linux ignores. Every command waits at most 2 s (the command
timer, also while other packets keep coming), so the open ends in
bounded time: a command that must work and is not answered, fails, or
gives an answer Linux refuses (a buffer size of zero) ends it with the
state Failed and Message naming the stage and the command ("init stage
2: Read Buffer Size (1005h) was not answered"); a timeout that had the
transport reset the controller ends it too (the setup then starts
over). The log has each stage's end ("init stage 1: 4 commands", ...,
"Microsoft extension: 1 commands", "powering on: 6 commands") and the
command that ended it:

- stage 1: Reset, Read Local Features, Read Local Version, Read BD_ADDR;
- stage 2: Read Local Commands, Write SSP Mode 1 (or an empty EIR),
  Write Inquiry Mode (2 with extended inquiry, 1 with RSSI), Read
  Inquiry Response TX Power, Read Local Extended Features page 1;
  BR/EDR: Read Buffer Size (SCO buffers too), Read Class of Device,
  Read Local Name, Read Voice Setting, Read Number of Supported IAC,
  Read Current IAC LAP, Write Connection Accept Timeout 7D00h; LE: LE
  Read Local Features, LE Read Buffer Size (v2 with ISO), LE Read
  Supported States;
- stage 3: Set Event Mask (built from the features), Read Stored Link
  Key, Write Default Link Policy (role switch, hold, sniff, park as the
  features allow), Read Page Scan Activity, Read Default Erroneous Data
  Reporting, Read Page Scan Type, extended features pages 2 up to the
  max page; LE: LE Set Event Mask (from the LE features and commands),
  the TX power reads, accept and resolving list size and clear, RPA
  timeout 900 s, max and default data length, advertising sets, Write
  LE Host Supported, LE Set Host Feature (CIS);
- stage 4: Delete Stored Link Key, Set Event Mask Page 2, Read Local
  Codecs (v2 or v1) and their capabilities, Read Local Pairing Options,
  Get MWS Transport Configuration, Read Sync Train Parameters, Write
  Secure Connections Host Support, Write Default Erroneous Data
  Reporting (on for wideband speech); LE: LE Write Suggested Default
  Data Length (the controller's maxima), LE Set Default PHY (1M, 2M,
  coded unless the quirk);
- MSFT: Read Supported Features (FC1E 00), and the advertisement filter
  on (FC1E 05 01) if it monitors;
- powering on: SSP and SC, LE host support, LE address resolution, page
  scan activity 0800h/0012h and type standard, scan enable, class of
  device (computer, laptop, with the capturing and audio service
  classes), the local name "FreePascalOS" and the EIR (name, TX power,
  service UUIDs), each only if it differs.

Read Local Supported Codecs: an AX210 lists no vendor codecs, and an
empty list (as an empty standard one) reads nothing. (The capabilities
planning once counted the list with an unsigned counter to Count - 1,
so an empty vendor list ran it 4 billion times off the end of the
answer: the Framework 16 stayed in "loading the firmware" after its
firmware was running, with nothing more in the log.)

A controller left with Intel's default address is unconfigured, as in
Linux: Reset, Read Local Version, Read BD_ADDR and no more. Turning
Bluetooth off disconnects every link (reason 15h, remote power off),
waits up to 2 s for them, then closes the controller; turning it on
opens it again (the stages and powering on, no vendor setup). The line
that says it is ready:

```
[bluetooth] ready: address 8C:F8:C5:xx:xx:xx, HCI version 0Ch, manufacturer 2, subversion ..., ACL 1021x4, LE 251x..., SCO 120x6, MSFT extension   (the numbers vary)
```

`Bluetooth.Events` takes each event: command answers, inquiry results
(with RSSI, extended inquiry response), remote names, connection
requests (accepted from paired devices, or from any while
discoverable), connection complete/disconnection, the pairing events,
encryption changes, LE meta events (advertising reports, connection
complete and enhanced connection complete, which the event mask asks
for where the controller has LL privacy or extended advertising, long
term key requests, the controller's P-256 key and DH key), and a
hardware error (the vendor's part, then close and open).

## Voice links and the hands-free audio gateway

Since the profiles moved ("Profiles in the service"), the RFCOMM
channel's AT dialogue and the SDP lookups below are the service's;
the kernel keeps the voice link, its codecs and the audio input, bound
to the service's AT state.

A headset's microphone is a sound input (`/dev/audioinN`, registered
when the Bluetooth stack starts): while something records from it, the
headset's voice link is open and what it sends arrives at 48 kHz
stereo. Our side is the Hands-Free Profile 1.7's audio gateway (the
phone's role), the role whose links carry the headset's microphone;
the Headset Profile's gateway is the fallback for headsets without HFP.
There are no calls: the link carries the microphone (and our silence)
for recording.

- **Profile connection** (`Bluetooth.HandsFree`): connecting an audio
  device looks up its hands-free record (SDP, class 111Eh, its RFCOMM
  channel and features; 1108h for the headset profile) and opens an
  RFCOMM channel to it; a headset may instead open one to our gateway
  record (`Bluetooth.SdpServer`: classes 111Fh and 1203h, HFP 1.7 on
  RFCOMM channel 1, network 0, supported features with wideband speech
  when the controller has it). If both happen, theirs is kept.
- **RFCOMM** (`Bluetooth.Rfcomm`, frames in `Bluetooth.RfcommFrames`):
  the session on L2CAP PSM 3 (SABM/UA on DLCI 0), PN with Linux's
  defaults (frame 127, credit based flow control with 7 credits,
  priority 7), SABM/UA for the channel, MSC both ways (RTC, RTR, DV),
  RPN/RLS/Test/flow control answered, NSC for the rest, DISC/DM; the
  direction bit and C/R as Linux's core.c; more credits given when two
  or fewer are left.
- **AT dialogue** (`Bluetooth.HandsFreeAt`, pure): AT+BRSF (our
  features: codec negotiation when wideband speech is possible),
  AT+BAC, AT+CIND=?/? (service, call, callsetup, callheld, signal,
  roam, battchg), AT+CMER (the service level connection is up; no
  three-way calling), AT+CHLD=?, AT+BIND, then +BCS/AT+BCS for the codec
  (mSBC when both have it, else CVSD), AT+BCC, AT+VGS/VGM, AT+CKPD (the
  headset profile's button), the harmless ones answered OK; AT+NREC,
  calls and voice recognition ERROR.
- **Voice link** (`Bluetooth.Sco`, rules in `Bluetooth.ScoRules`, both
  as Linux's hci_conn.c/hci_event.c/sco.c): Enhanced Setup Synchronous
  Connection (043Dh) when the controller lists it, else Setup
  Synchronous Connection (0428h); parameter tables esco_param_cvsd (S3,
  S2, S1, D1, D0) with an eSCO capable headset, sco_param_cvsd (D1, D0)
  without, esco_param_msbc (T2, T1) for mSBC, entries needing 2-EV3
  skipped when the headset has no EDR eSCO 2M (read with Read Remote
  Features when the link came up), the next entry after the statuses
  Linux retries (0Dh, 10h, 11h, 1Ah, 1Ch, 1Eh, 1Fh, 20h); transparent
  data for mSBC (coding format 03h, 60-byte frames), CVSD in the air
  with 16-bit PCM to the host otherwise. A headset's own request is
  accepted with sco_conn_defer_accept's values once the service level
  connection is up, rejected (0Fh) otherwise. A failed mSBC link is
  negotiated again as CVSD.
- **USB** (`Drivers.BluetoothUsbSco`, rules in
  `Drivers.BluetoothUsbIsochronous`, as btusb): the isochronous
  interface's alternate setting from the links (CVSD with 16-bit
  samples 2, 4, 5 for one, two, three links; transparent alternate 6,
  else 1); SET_INTERFACE, then its isochronous IN and OUT endpoints as
  two xHCI streams. IN: twenty frames queued, SCO packets put together
  from them, a header with no link's handle dropping the rest of the
  frame. OUT: a packet in frames of the endpoint's size, or on
  alternate 6 after six or seven empty frames in turn (7.5 ms).
- **Speech** (`Bluetooth.SpeechStream`, `Bluetooth.MsbcDecoder`, the
  mSBC mode of `Bluetooth.Sbc`): mSBC frames (AD 00 00 header, 57
  bytes, 16 kHz) inside the H2 header (01h, 08h/38h/C8h/F8h) found
  however the SCO packets cut them, decoded in integers; CVSD links
  carry 16-bit samples at 8 kHz; both brought to 48 kHz by linear
  interpolation. Each SCO packet received is answered by one of the
  same length (encoded silence), the pacing a phone gives.

Log lines (a headset recorded from):

```
[bluetooth] hands-free 'Headset': service level connection up, CVSD and mSBC
[bluetooth] Port 1-10: SCO on isochronous alternate setting 6
[bluetooth] eSCO link up, air mode 0003
[bluetooth] hands-free 'Headset': microphone on, mSBC (16 kHz)
[bluetooth] hands-free 'Headset': microphone off
```

Differences from Linux kept on purpose: the gateway is ours (in Linux
it is PipeWire's or oFono's in user space, over the same kernel
socket rules); the outgoing packets are silence (nothing plays to the
headset over the voice link; A2DP plays); no wideband speech over
alternate 3 (Realtek only in Linux); no synchronous flow control
(Linux's default too).

## Linux parity audit (Intel over USB, HCI init)

Compared value by value with Linux 6.18's btusb.c, btintel.c,
hci_sync.c, hci_event.c, hci_codec.c and msft.c; the host tests
(`BluetoothTest.IntelRules`, `BluetoothTest.InitPlan`) encode Linux's
rules for the AX210 (8087:0032, TLV variant 17h) and the AX201
(8087:0026, TLV variant 19h, CNVr HrP2).

| Area | Before | Linux, and now |
|---|---|---|
| USB match | Intel ids bypassed the class check; 0037/0039/0040/07DC/0A2A/0A2B/0AA7 missing | btusb's table: class match first, Intel ids with flags, other Intel Bluetooth interfaces ignored |
| Intel quirk flags | none | broken initial credits / shutdown LED (initial HCI Reset, FC3F at shutdown), no WBS; cleared by the TLV setup as btintel does |
| Bulk IN size | 1024 | 1028 (HCI_MAX_FRAME_SIZE) |
| FC01 in bootloader | sent, no answer awaited | transport injects Command Complete (status 0) |
| Read Version routing | any TLV, variants unchecked | platform 37h; 11h-14h via the legacy record; supported variant list; legacy 0Bh/0Ch, 11h-14h; ROM parts refused |
| TLV parsing | CNV items required; no minimum lengths | an item shorter than its type fails; no item required; FW_ID (50h), git SHA (32h) |
| File names | no IML, no firmware id, no 0Bh/0Ch | `-iml` loader, `-<fw id>`, `ibt-<variant>-<devrev>` |
| Boot Params (legacy) | 23 bytes or more | exactly 23 |
| Write Boot Params search | from the payload | from byte 0 of the file |
| Already loaded | not checked | build equal to the minimum (bootloader) or running build: no download |
| Operational with another build | DDC applied | Intel Reset to bootloader, setup fails |
| Operational start | DDC + event mask | event mask only |
| Variants 15h/16h | planned | nothing to send (refused) |
| Recovery | none | reset to bootloader (01 01 01 00, 150 ms) on send/boot failures and time-outs |
| Vendor events | taken at any time, any length | only in bootloader mode; bootup 6 bytes, result 4 bytes |
| Secure Send / Reset waits | 2 s | 10 s (HCI_INIT_TIMEOUT) bounded by the 2 s command timer |
| DSBR | absent | FC0A 00 00 for BlazarI/GaP/BlazarU/ScP as Linux |
| IML | refused | second download and boot |
| Offload use cases | absent | FC86 |
| SAR (BRDS) | absent | legacy DDC records or mutual SAR + FE25 |
| PPAG | absent | FE0B with mode & 3, domain 12h |
| DSM reset method | absent | `_DSM` 1 (160 ms) and 3, `_PRR`/`_RST` used by the reset |
| Version after setup | only on download | Read Version again, then event mask; Fseq status (FCB3) |
| DDC records | stopped on a record shorter than 2 | each `fw[0]+1` bytes, stop only on a failed command |
| Default BD_ADDR | not checked | 00:03:19:9E:8B:00 or empty OTP: unconfigured |
| Command time-out | 10 s, "going on" | 2 s timer, transport reset (ACPI or USB reset) |
| Hardware error | full setup again | Reset + FC22 exception info, close, open without vendor setup |
| Power off/on | scan enable only | disconnect (15h), close (HCI Reset, FC3F), open (stages + power on) |
| Init order | Reset, Version, Features, ... | Reset, Features, Version, BD_ADDR, then stages 2-4 |
| Commands sent | fixed list, some unlisted | each only if listed in Supported Commands / features |
| Event masks | fixed | built from features and commands (BR/EDR, LE-only, LE, page 2) |
| Link policy | 0005h fixed | from role switch/hold/sniff/park features |
| Page Timeout | written (2000h) | not written |
| Missing reads/writes | many | voice setting, IAC, CA timeout, stored link keys, page scan, err data reporting, codecs, pairing opts, MWS, sync train, RPA timeout, lists, data lengths, PHYs, host feature, MSFT |
| Powering on | unconditional writes | only where they differ (SSP/SC, LE host, scan, class), address resolution, name, EIR |
| LE connection events | legacy only | LE Enhanced Connection Complete handled |
| Remote features | not read | Read Remote Supported Features on each ACL link (hci_conn_complete_evt) |
| Voice links | refused; SCO interface only claimed | sco.c/hci_conn.c setup, accept and retry rules; btusb's alternate settings and isochronous framing |

Kept different, on purpose: the Intel ROM parts (variants 07h/08h,
Wilkins/Stone Peak) are not supported; diagnostics (FC43) are never
turned on (Linux only on a user's request); one bulk IN and one
interrupt transfer stay queued where btusb keeps two; extended scanning
and advertising (Linux's choice where the controller has them) are not
used, the legacy LE scan commands are; the UEFI DSBR variable is not
read (Linux reads it and sends 0 regardless); a DDC record running past
the end of the file stops the load (Linux reads past the end).

## L2CAP

`Bluetooth.Connections` keeps the links (8 at most: an ACL handle, the
peer, BR/EDR or LE, its role, encryption) and puts each L2CAP frame
together from its ACL fragments (`Bluetooth.AclReassembly`, up to 2048
bytes). Frames for the signalling channel (1 on BR/EDR, 5 on LE), SMP
(6 on LE), ATT (4) and the dynamic channels go
to their owners.

`Bluetooth.L2cap` holds the dynamic channels (24): connection request
and response (with "pending, authentication" while a link is being
secured: a channel to a PSM that needs security waits for
encryption), configuration both ways (our MTU 1024, basic mode only;
an option of retransmission or streaming mode is refused with "unacceptable
parameters", an unknown non-hint option with "unknown options"),
disconnection, information requests (extended features: fixed
channels; fixed channels: the signalling channel alone), echo, and the LE connection parameter update (accepted
when within range). A channel that does not come up in 15 s is closed.
The servers: SDP (PSM 1), HID control and interrupt (11h, 13h; from
paired devices only), AVDTP (19h).

## Pairing and bonds

BR/EDR (`Bluetooth.Pairing`): the link is authenticated when a profile
needs it (HID, A2DP) and then encrypted. Secure Simple Pairing with
our IO capability DisplayYesNo:

- numeric comparison: the six digits go to the Bluetooth service as a
  Confirm event; the user's yes or no answers User Confirmation Request
  Reply/Negative Reply. A device with no input or output (headphones,
  a mouse) pairs "just works": the service still asks "Pair with X?"
  (Flags JustWorks) for a pairing the device began, and says yes by
  itself for one the user began.
- passkey entry: a keyboard shows nothing and types; we show the
  passkey (PasskeyDisplay); or the device shows one and the user types
  it here (PasskeyRequest).
- legacy PIN (devices before 2.1): PinRequest, answered with the PIN.

A Link Key Notification is a bond: it goes to the service as
KeyCreated (with the device's name and class) and the service writes
it to `/etc/bluetooth/devices`. A Link Key Request is answered from the
bonds the service gave back (`ControlBluetoothLoadKey`) or refused
(Link Key Request Negative Reply: the device pairs again).

LE (`Bluetooth.Smp`): pairing request with Secure Connections, bonding
and MITM asked for, our IO capability KeyboardDisplay, keys distributed
both ways (encryption and identity keys). Secure Connections: the
controller makes the P-256 key pair and the DH key (LE Read Local
P-256 Public Key, LE Generate DHKey); just works, numeric comparison
(g2) and passkey entry (20 rounds of f4); f5 for the keys, f6 for the
checks; the link encrypted with the LTK. Legacy pairing (c1, s1) with
just works and passkey, the key distribution (LTK with EDIV and Rand,
IRK, identity address) stored. A device that uses a resolvable private
address is found again by its IRK (ah). 30 s without an answer ends a
pairing.

Paired devices that connect again: BR/EDR with the stored link key,
LE with LE Start Encryption from the stored LTK. A link key the
device no longer has (encryption fails with "key missing") is
forgotten, so the next connection pairs again. How pairing
ends goes to the service as PairingDone (status 0 or the HCI/SMP
reason), and in the log:

```
[bluetooth] 8C:F8:C5:xx:xx:xx: bonded, link key type 7
[bluetooth] F1:23:xx:xx:xx:xx: bonded (LE)
[bluetooth] LE pairing failed, reason 4
```

## SDP

`Bluetooth.SdpElements` (pure) reads and writes data elements, builds
Service Search Attribute requests, parses the answers with their
continuation states, finds the HID report descriptor (attribute 0206h)
and answers requests to our own records. Our one record: the audio
source (A2DP 1.3, AVDTP 1.3, L2CAP PSM 19h), handle 00010001h, so
that headphones can connect back. Long answers are cut into parts
named by a continuation state (the byte offset).

The service serves PSM 1 and asks a HID device for its record (its
report descriptor) the first time it connects; the descriptor is kept
with the bond, so a reconnection does not ask ("Profiles in the
service"). Our records are the audio source, the hands-free gateway
and the AVRCP target (handle 00010003h).

## HID over BR/EDR and HOGP

`Bluetooth.HidHost` opens the control (11h) and interrupt (13h)
channels to a paired HID device (or accepts them from it), with the
report descriptor from SDP, and hands its input reports (DATA|INPUT,
A1h) to `Bluetooth.HidInput`. Output reports (keyboard lights) go back
as SET_REPORT on the control channel.

The ATT client for LE devices (HID over GATT) is the service's now
(`BluetoothService.Gatt`, "Profiles in the service"); what it does:
Exchange MTU, then the primary services (Read By Group Type), the HID
service's characteristics (Read By Type) and descriptors (Find
Information), the Report Map (Read and Read Blob), each Report's
Report Reference descriptor (its id and type), and finally notifications on
(Client Characteristic Configuration written 0001h) for the input
reports. Notifications go to `Bluetooth.HidInput` with their report id
put in front when the map uses ids; output reports go as Write
Command. Its small server answers the peer's MTU exchange and
discovery with "attribute not found" (we offer no services) so that
devices that look are not kept waiting. The discovery runs on every
connection (no attribute cache yet).

`Bluetooth.HidInput` uses the same parts as USB HID: the report
descriptor is parsed (`Drivers.HidReports`), and a device with a
keyboard becomes a keyboard (`Drivers.UsbKeyboard`, with its lights
written back), with a pointer a mouse (`Drivers.UsbPointer`), with
consumer or system controls the control keys (`Drivers.UsbControlKeys`),
and a gamepad goes to the game controllers' stack
(`Drivers.GamepadProtocols`, bus GamepadBusBluetooth) through its host
(`Drivers.GamepadHosts`), which can send it output and feature reports.
Log:

```
[bluetooth] HID 'Keyboard K380' connected: keyboard, control keys
[bluetooth] HOGP 'MX Master 3': 4 reports, map 1043 bytes: pointer, control keys
```

## A2DP source

Since the profiles moved ("Profiles in the service"), AVDTP's
signalling below is the service's; the kernel keeps the sound output,
the media channel it is handed and the SBC encoding and pacing.

`Bluetooth.Audio` registers a sound output of kind Bluetooth
(`Io.AudioOutput`, `AudioOutputKindBluetooth`) when the first
controller probes (the mixer thread starts only when there are outputs
at boot). The output is silent (its periods dropped, the position kept
moving) until a sink streams.

- AVDTP (signalling channel on PSM 19h, as initiator or acceptor):
  Discover, Get Capabilities (or Get All Capabilities), Set
  Configuration, Open, then a second channel for the media, Start;
  Suspend, Close and Abort the other way. `Bluetooth.A2dpCodec`
  (pure) parses the stream end points and capabilities and chooses
  SBC: 48 kHz (the mixer's rate; a sink without 48 kHz is refused, as
  there is no resampling), joint stereo, then stereo, then dual
  channel, 16 blocks, 8 subbands, loudness allocation, the bitpool
  the sink allows up to 53 (high quality, 328 kbit/s).
- The media: the output's ring is read at the clock's pace (1024
  frames a period), never past what the mixer has written
  (`AudioFramesMixed`), encoded (`Bluetooth.Sbc`, 128-sample frames)
  and sent as RTP packets (version 2, payload type 96, sequence,
  timestamp in samples) with the SBC header (frame count), as many
  frames as the channel's MTU takes (at most 15). A service thread held
  up for more than 250 ms moves its clock on (counted) rather than
  catching up through periods the mixer has not written yet, which
  would play stale sound.
- Pacing (`Bluetooth.MediaPacing`, pure), as PipeWire's media sink
  (spa/plugins/bluez5/media-sink.c): at most four media packets wait
  in the ACL queue; past that a packet is dropped and the bitpool
  goes down by 2, at most every half second, to no lower than the
  sink's minimum or 12; each second with nothing waiting it goes back
  up by 1 to the negotiated one. A smaller bitpool makes smaller
  frames, so a link that cannot carry 328 kbit/s (interference, a
  busy radio) loses quality instead of chunks of sound.
- Each Start (the sink's or ours) restarts the encoder at the
  negotiated bitpool, the RTP sequence at 0 and the pacing; the RTP
  timestamp keeps counting from the last stream, as PipeWire's does
  (it was reset to 0 while the sequence went on, so a sink saw the
  stream go backwards; with the stale periods and the unpaced queue
  above, one of the likely causes of the distortion heard on a
  Soundcore speaker the second time a file played, not yet confirmed
  on it). On Suspend one line sums the stream up:
- While a device streams, the Bluetooth service makes the Bluetooth
  output the default one (`ControlAudioSetDefaultOutput`) and gives the
  default back when it stops.

```
[bluetooth] A2DP 'WH-1000XM4': SBC 48000 Hz joint stereo, 16 blocks, 8 subbands, bitpool 53, 119-byte frames, 7 a packet
[bluetooth] A2DP stream suspended: 4120 packets, 3 not sent, bitpool 51 (lowered 2, raised 1), clock moved on 0 times
```

Connecting to a BR/EDR device the user picked (`Bluetooth.Profiles`,
with the decision in `Bluetooth.ConnectRules`, pure, as Linux's
`hci_connect_acl` and `hci_conn_complete_evt`): a link to its address
that is up is used (also one filed only under its address, as an
incoming link from a device not known yet is); a device whose
Connection Request we accepted less than 10 s ago is waited for
instead of paged; otherwise Create Connection pages it. When the
controller still answers "ACL connection already exists" (0Bh, a
request of the device's crossing ours), the link is used if it is up,
or its Connection Complete is waited for within the attempt's 20 s,
rather than failing the attempt (before, the service reported "pairing
failed: error 0Bh").

The page itself is `hci_acl_create_conn_sync`'s: the packet types are
the controller's ACL ones (DM1/DH1, DM3/DH3 with LMP_3SLOT, DM5/DH5
with LMP_5SLOT, EDR allowed), the page scan repetition mode and clock
offset (with its valid bit) come from the device's inquiry result when
it is at most 60 s old (`INQUIRY_ENTRY_AGE_MAX`), otherwise R2 and no
offset (a paired device after boot has none), and a role switch is
allowed when the controller has LMP_RSWITCH. The page timeout is the
controller's default (5.12 s), which Linux and BlueZ leave alone too.
A running discovery is stopped first, as bluetoothd suspends it before
bonding (`hci_stop_discovery_sync`): the inquiry, the LE scan, and a
Remote Name Request that is still paging another device (Remote Name
Request Cancel). Before, the name request was left running, and the
controller pages one device at a time; on the Acer Spin 1 two pairing
attempts, most likely made while names were still being asked after a scan, timed
out (status 04h, 5.12 s each) and the third, after the names were done,
connected. One line an attempt gives what was used:

```
[bluetooth] paging 00:11:22:33:44:55: packet types 0xCC18, page scan R1, clock offset 0x9234 (inquiry 17 s ago), role switch 1, scan stopped first
```

The SBC encoder: polyphase analysis filter (the specification's
prototype filter, fixed point), scale factors, bit allocation
(loudness and SNR), joint stereo decided per subband, quantization and
the frame's CRC-8. Checked by `make bluetooth-sbc-check` against
ffmpeg's decoder and sbcinfo (from the host when they are there):
37.7 dB SNR for a 48 kHz joint stereo sweep at bitpool 53.

## Profiles in the service

The profiles moved from the kernel into the Bluetooth service on
2026-12-26 (open question 7 of the user-mode design, reversing U6's
decision), with the split Linux and BlueZ have: what parses a remote
device's bytes runs in a process, what has deadlines or must work
without the service stays in the kernel.

| Kernel (as `net/bluetooth`) | Service (as bluetoothd) |
|---|---|
| HCI, transports, L2CAP with LE credit based channels | SDP server (our records) and client |
| SMP and BR/EDR pairing, the keys | AVDTP signalling, A2DP setup and SBC negotiation |
| RFCOMM (`/dev/rfcomm`) | AVRCP target (AVCTP) |
| SCO voice links (`Bluetooth.HandsFree`) | the HFP and HSP AT layer (`Bluetooth.HandsFreeAt`) |
| classic HID (`hidp`: `Bluetooth.HidHost`) | GATT client, battery, HOGP |
| the A2DP media stream and its SBC encoder | which device gets which profile |

**The channel devices.** `/dev/l2cap` (`Bluetooth.L2capDevice`, as
`l2cap_sock.c`): an open connects (a PSM, basic mode on BR/EDR or LE
credit based flow control; or the fixed ATT channel of an LE link),
or listens (a PSM, or ATT: the listener hears of each LE link with its
first ATT frame) and takes what came with NextIncoming and Attach.
Security levels are Linux's `BT_SECURITY_*` (SDP 0, low 1, medium 2,
high 3). Reads return one SDU (`ErrorWouldBlock` while none waits, 0
bytes once closed), writes send one; GetInfo gives the state, the MTUs
and the credits. `/dev/rfcomm` (`Bluetooth.RfcommDevice`, as
`rfcomm/sock.c`) does the same for server channels (incoming ones
only from paired devices). LE credit based channels follow
`l2cap_core.c`: MPS the smaller of our MTU and the link's ACL MTU
less 4, imtu / mps + 1 credits, the SDU length in the first K-frame,
segments at the peer's MPS, credits given back when they run out,
and a channel ended on an SDU past our MTU, a K-frame past our MPS,
or one without a credit (`Bluetooth.LeCredits`, pure).

**Kept channels.** An open can keep its channel under a tag
(ControlL2capKeep): when the service ends the channel is not closed,
and ListKept lists it for the next start to attach. The service keeps
AVDTP's signalling, AVCTP and the hands-free RFCOMM channel by role;
a media channel handed to the kernel is always kept. After a crash the
service manager restarts the service (`restart = on-failure`, 2 s),
which takes them back: AVDTP's stream from ControlL2capGetA2dp (the
configuration and whether it streams), the hands-free channel bound
again with CVSD. Classic HID never passes through the service, so a
keyboard types on while it is down, and the A2DP stream plays on (the
kernel keeps encoding the mixer); the mixer's Start or Suspend waits
for the service (MediaWanted is told again every 2 s). An LE
keyboard or mouse stops with the service, as with bluetoothd: its
`/dev/uhid` device goes when the open closes, and GATT runs again
after the restart.

**A2DP.** As initiator (the user connected headphones) or acceptor
(they connected to us), `BluetoothService.Avdtp` does Discover, Get
Capabilities, Set Configuration (SBC at 48 kHz, the mixer's rate,
`Bluetooth.A2dpCodec` choosing), Open; the media channel (the second
on PSM 25) is handed to the kernel with the configuration
(ControlL2capHandToA2dp, TAbiA2dpConfiguration), where
`Bluetooth.Audio` encodes and paces it. When the mixer starts or stops
the Bluetooth output the kernel tells the service (MediaWanted), which
sends Start or Suspend and says what was agreed
(ControlL2capSetStreaming). Errors are avdtp.h's (BAD_ACP_SEID,
SEP_IN_USE, UNSUPPORTED_CONFIGURATION, BAD_STATE); an unanswered
command is given up after avdtp.c's REQ_TIMEOUT of 6 s.

**AVRCP** (`BluetoothService.Avrcp`, AVCTP on PSM 23): the target
record and answers as avrcp.c and avctp.c have them; a headset's play,
pause, stop, next, previous and volume buttons become consumer control
usages on a `/dev/uhid` device ("Bluetooth remote control"), which the
kernel's HID core turns into the media keys the shell acts on, as
bluetoothd's uinput device does. No track information is offered
(Get Element Attributes answers none).

**Hands-free.** `BluetoothService.HandsFree` answers the AT lines on
RFCOMM channel 1 (or the headset's own channel found by SDP) with
`Bluetooth.HandsFreeAt`; once the service level connection is up it
binds the kernel's voice link (ControlBluetoothBindVoice: the flags
and codec), and when something records from the headset (VoiceWanted)
or the headset asks, proposes the codec (+BCS: mSBC if both can, the
controller's transparent eSCO given by ControlBluetoothGetVoiceCodecs)
and asks for the link (ControlBluetoothConnectVoice). mSBC failing on
the air falls back to CVSD once.

**GATT and HOGP** (`BluetoothService.Gatt`, as gatt-client.c,
hog-lib.c and profiles/battery): on every secured LE link, Exchange
MTU (185), the primary services, the characteristics and descriptors
of HID (1812h), battery (180Fh) and device information (180Ah), then
reads (PnP ID, report references, the report map with Read Blob, the
battery level), the HID device made on `/dev/uhid` from the report map
(bus Bluetooth, the PnP ID's vendor and product), notifications on.
Input reports get their id put first when UHID_START's flags say the
input reports are numbered (bt_uhid_input); the keyboard's lights come
back as output reports and go out by Write Command.

**Classic HID's descriptor.** The kernel's HID host asks for a paired
device's report descriptor when it lacks one (HidDescriptorWanted);
the service reads it from the device's SDP record, gives it
(ControlBluetoothLoadHidDescriptor) and keeps it with the bond, giving
every stored one when the adapter comes up, so a bonded keyboard is
taken at boot without the service (`hidp`, as HIDPCONNADD's rd_data).

**Start order.** The service starts in both modes at boot; the login
(`session` and `console`) is started after it (`after = bluetooth`, the
service manager's soft ordering, as systemd's After=: a Bluetooth
service that fails holds nothing up), so the keys are in the kernel
before anyone logs in.

**Units.** `BluetoothService.Links` (the channel and HID sink classes
the profiles are written against, pure), `BluetoothService.Channels`
(the kernel's devices behind them), `BluetoothService.Sdp`,
`.Avdtp`, `.Avrcp`, `.HandsFree`, `.Gatt` (pure, tested against a
modelled remote), `BluetoothService.Profiles` (listeners, routing by
device and role, kept channels, the kernel's events),
`Bluetooth.SdpServer`, `Bluetooth.SdpElements`, `Bluetooth.HandsFreeAt`
(moved from the kernel). The ABI is `Abi.Bluetooth.inc`'s (BluetoothAbiVersion 2).

## The Bluetooth service and its clients

`/dev/bluetooth` (`Bluetooth.Device`) is root's (rw-------) and one open
at a time: the Bluetooth service (`userland/system/bluetoothservice`,
started by `/etc/services/bluetooth.service`) holds it. Reads return
`TAbiBluetoothEvent` records (state, device found, scan finished,
pairing questions and their end, keys, connections, profiles); the
handle is ready while events wait. The controls (Abi.Bluetooth.inc):
state, power, scan (seconds), discoverable, the devices, pair,
connect, disconnect, remove, answer, load key.

The service:

- reads `/etc/bluetooth/devices` (root only: the folder rwx------, the
  file rw-------; a line "power on|off" and a line "bond <hex>" per
  device, the `TAbiBluetoothKey` record) and gives every bond to the
  kernel each time a controller comes up; turns Bluetooth off again if
  it was left off;
- keeps each new key (KeyCreated), merged with what the device had
  (a link key and an LE key of the same device are one bond);
- follows the pairing questions: the one waiting goes in every reply,
  with the process that asked to pair with that device (AskedBy),
  which answers it; a question from a device that began (AskedBy 0) is
  the taskbar's;
- routes sound to the Bluetooth output while a device plays;
- serves the port "bluetooth" (`Sys.BluetoothService`): status, power,
  scan, discoverable, pair, connect, disconnect, answer, remove. As with
  the wireless service, anyone at the machine may do all but remove a
  device, which needs root or an administrator's password (root's, or
  the user's own if in "wheel"; a wrong one waits 1.5 s and is logged
  to the security channel).

With no adapter it serves requests anyway and looks for
`/dev/bluetooth` again every 5 s (a USB adapter plugged later).

The clients:

- `bluetooth` (`userland/commands/networking/bluetooth.pas`): status,
  on/off, scan, devices, pair (answers the questions on the terminal),
  connect, disconnect, remove (asks for the administrator's password),
  visible on/off; a device by address or the start of its name.
- The Control Panel's Bluetooth page (`ControlPanel.BluetoothPage`):
  the switches, the devices with kind, state and signal, Pair, Connect,
  Disconnect and Remove; the questions of a pairing started there in
  dialogs (`SystemPanels.BluetoothPairing`: Yes/No for the digits, a
  box for a passkey or PIN).
- The state's words (`BluetoothStateText`): while the controller is
  being set up (Setup `BluetoothSetupFirmware`, which covers the whole
  setup: the vendor's firmware, then the standard initialization) they
  are the kernel's Message, set as each part starts ("starting",
  "loading the firmware", "configuring the firmware", "initializing the
  controller", "powering on"; "opening" and "closing" when Bluetooth is
  turned on and off) and sent to the service as a state event; after a
  failure, "not working: " and why.
- The taskbar's Bluetooth icon (`Desktop.BluetoothIndicator`: off, on,
  connected; the tooltip names the connected devices), the list it
  opens (`Desktop.BluetoothPopup`: on/off, the devices, Pair, Connect or
  Disconnect - a double click on a row too -, Look for devices or Stop
  looking while a scan runs, the settings; it asks the service every
  second while open, a device connecting or going changing its row in
  place, a new device or Bluetooth turned on or off opening it again
  with the new list until the user starts choosing), and the questions
  of pairings started there or by a device, with a balloon when one
  started there ends. No icon without an adapter. Devices' battery
  levels are not shown: the stack reads none (no GATT Battery Service
  client, no HFP battery report).

## Bluetooth tests and what is not done

Host tests (`make bluetooth-test`, tools/BluetoothTest, range checks
on): HCI command and event packets, ACL reassembly, L2CAP signalling
(commands, configuration options), SDP (requests, a HID record, our
record whole and in 16-byte parts with continuation states),
advertising and EIR data, the A2DP codec choice and media header, the
A2DP pacing (drops past four waiting packets, the bitpool's steps and
limits, the ring read no further than mixed) and the connect rules, the
SMP functions against the specification's sample data (c1, s1, f4, f5,
f6, g2, ah), the Intel version parsing and firmware names for both
laptops, the Secure Send fragmenting of the real firmware files when
`~/Downloads/sources/linux-firmware` has them, and the SBC encoder (frame
lengths and round trips through its own decoder at 48 and 44.1 kHz,
4 and 8 subbands, mono and stereo), Linux's Intel rules for the AX210
and AX201 (USB table and flags, routing, names, builds, DSBR, PPAG, SAR,
DSM payloads, Intel Reset bytes, event mask, vendor event lengths),
hci_sync's command sequence against a made-up controller (order,
values, nothing unlisted), the setup and open themselves
(`BluetoothTest.Open`: the real `Bluetooth.Controller` and
`Bluetooth.ControllerSetup` over host stand-ins for the kernel units in
`tools/BluetoothTest/stubs`, a made-up clock that only waits move on)
against a made-up AX210 that answers Intel's steps and then everything
(Ready, the stages logged, the progress messages in order), never
answers one command (Failed after one command timer, naming it; an
optional one's timeout with a transport reset ends it too, without one
it is passed over) or answers one with an error (a must-succeed one:
Failed naming it and the status; an optional one: Ready), and the
voice links: RFCOMM frames (FCS of
the TS 07.10 examples, credits, PN), the hands-free AT dialogue, our
gateway record, Linux's eSCO tables and command bytes, btusb's
alternate settings, SCO reassembly and transmit frames, mSBC (a round
trip through our decoder at about 38 dB), the H2 stream and the
resampling. The channel devices' pure parts (`BluetoothTest.Channels`:
LE credit based flow control against l2cap_core.c's rules, the
readers' frame queue) and the service's profiles against a modelled
remote (`BluetoothTest.Profiles`: SDP records and a client query cut
by a continuation state, AVDTP as initiator and acceptor through the
hand-off, Start and Suspend both ways, the errors and the request
timeout, a stream restored after a restart, AVRCP's answers and
pass through to consumer usages, the hands-free AT sequence to an
mSBC voice link and the CVSD fallback, HSP's button, GATT discovery
and HOGP's report map to the input device with numbered reports, the
lights written back and the battery level), and hci_bcm's setup
(`BluetoothTest.Broadcom`: the firmware names, the exact order of
commands and speed changes against a modelled BCM4345C0, the path
without a patch, a corrupt patch, the 4 Mbd clock command, the H4
parser, and the real `BCM4345C0.hcd` parsed when it was fetched).
581 checks in all.

The kernel's channel devices, the hand-off and the restart run only
on hardware (no controller in QEMU): see "Profiles in the service"
for what to check.

No emulator has a Bluetooth controller (QEMU dropped its usb-bt-dongle),
so the stack itself runs only on real machines: the log lines above
are what to look for on the Framework 16 (AX210, 8087:0032 on port 1-5)
and the GE76 (AX201 as 8087:0026, `ibt-0040-4150`).

Left for later:

- calls over the hands-free profile (the gateway only records), our
  audio to the headset over the voice link, HFP's HF indicators and
  echo cancelling;
- file transfer (OBEX), AVRCP's absolute volume and track information,
  PAN;
- EATT (enhanced ATT over LE credit based channels: the channels are
  there, the service does not open them yet);
- the hands-free channel after a service restart is bound with CVSD
  (the AT state, and with it the mSBC choice, is not kept);
- resampling for sinks without 48 kHz, AAC and other codecs;
- the peripheral role and advertising (our GATT server is a stub);
- a GATT attribute cache (HOGP discovers on every connection);
- the PlayStation controllers' Bluetooth report modes (their USB
  modes work);
- Intel's ROM parts (variants 07h/08h), other vendors' firmware setup
  (Realtek, MediaTek), more than one controller;
- hci_bcm's runtime power management and host wake, its ACPI ids, and
  the PCM settings (`brcm,bt-pcm-*`).
