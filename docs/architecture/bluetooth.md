# Bluetooth

<!-- summary: USB transport, Intel firmware setup, HCI, L2CAP, pairing (SSP, LE SC), SDP, HID, HOGP, A2DP, the Bluetooth service, tests, limits -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Bluetooth

Bluetooth from the USB adapter to the desktop: a USB transport and
Intel's firmware setup (`kernel/drivers/bluetooth`), the host stack
in the kernel (`kernel/bluetooth`, units `Bluetooth.*`: HCI, L2CAP,
pairing, SDP, HID, HID over GATT, A2DP), `/dev/bluetooth` for the
Bluetooth service in user mode (`/bin/bluetoothservice`), which keeps
the bonds and serves the programs people use (`bluetooth`, the Control
Panel's Bluetooth page, the taskbar's Bluetooth icon).

```
  bluetooth   Control Panel (Bluetooth)   taskbar (Desktop.BluetoothIndicator/Popup)
        \___________ port "bluetooth" (Sys.BluetoothService) ___________/
  Bluetooth service: bonds in /etc/bluetooth/devices, power, questions, sound routing
=========== /dev/bluetooth: controls 700-710, read = TAbiBluetoothEvent (Abi.Bluetooth.inc) ===========
  Bluetooth.Thread       one thread per controller: setup, events, timers, audio, sending
  Bluetooth.Events       HCI events          Bluetooth.Discovery  inquiry + LE scan
  Bluetooth.Profiles     connecting devices, bringing up their profiles when secured
  Bluetooth.Pairing      BR/EDR: SSP, PIN, link keys      Bluetooth.Smp  LE security manager
  Bluetooth.Connections  ACL links, reassembly            Bluetooth.L2cap  channels, signalling
  Bluetooth.Sdp          SDP server and client      Bluetooth.HidHost  HID (BR/EDR)
  Bluetooth.Gatt         ATT client (HOGP), small server       Bluetooth.Audio  A2DP source (AVDTP, SBC)
  Bluetooth.HidInput     reports into the HID stack (keyboards, pointers, keys, gamepads)
  Bluetooth.Controller   command queue and credits, ACL queue, receive ring
=========== transport routines (Bluetooth.Controller.TBluetoothTransport) ===========
  Drivers.BluetoothUsb (class E0/01/01, Intel ids)      IntelBluetooth.Setup (firmware download)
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
GPL-2.0-only, so nothing is translated from them. What Intel's
controllers expect (the vendor commands, their order, the firmware's
naming) was taken as behaviour, the rest from the Bluetooth Core
Specification 5.4, the HID, HOGP, A2DP, AVDTP and GAVDP profiles and
the SBC part of the A2DP specification.

## Bluetooth transport over USB

`Drivers.BluetoothUsb` claims interface 0 of a USB device whose
interface class is E0/01/01 (wireless controller, RF, Bluetooth), or
any of Intel's ids (8087: 0025, 0026, 0029, 0032, 0033, 0035, 0036,
0038, 0AAA), and with it interface 1 (SCO, isochronous; not used).

- HCI commands go as class requests on the control endpoint (bmRequestType
  20h, request 0, value 0, index 0).
- Events come on the interrupt IN endpoint (usually 81h), a repeating
  transfer; an event longer than the endpoint's packet arrives in
  pieces and is put together by `Drivers.BluetoothUsbFrames` (pure)
  from its length byte.
- ACL data goes out on the bulk OUT endpoint (02h) and comes in on the
  bulk IN endpoint (82h), a repeating transfer (`UsbStartBulkIn`, added
  to the xHCI driver beside `UsbStartInterruptIn`; the pieces are put
  together from the ACL header's length).
- In Intel's bootloader the controller answers Secure Send (FC09) and
  sends its vendor events on the bulk IN endpoint: the transport sends
  FC09 on bulk OUT and reads bulk IN as events until the operational
  firmware runs.

What arrives goes to the controller's receive ring (48 packets of up to
2056 bytes, under a spin lock, filled at interrupt time); the
controller's thread takes them. A suspend and resume marks the
controller for setup again (the firmware is gone); unplugging marks it
gone, and the thread ends and frees it. The log line:

```
[bluetooth] Port 1-5: Intel AX210 (8087:0032), events 81, ACL 82/02
```

SCO and eSCO (voice) need isochronous IN transfers, which the xHCI
driver does not do yet: there is no hands-free profile (HFP) for that
reason.

## Intel firmware setup

Intel's adapters start in a bootloader and need their firmware each
time they are powered (`IntelBluetooth.Setup`, run by the controller's
thread before the standard setup):

1. Intel Read Version (FC05, parameter FFh). Newer controllers (TLV
   answers: the AX201 of Ice/Tiger Lake as 8087:0026, the AX210/AX211
   as 8087:0032/0033) give type-length-value records; older ones a
   fixed structure. `IntelBluetooth.Version` parses both into
   `TIntelVersion` and `PlanIntelFirmware` names the files:
   - TLV: `intel/ibt-<cnvi>-<cnvr>.sfi` from the CNVi and CNVr top
     (type, step); the AX210 (8087:0032) is `ibt-0041-0041.sfi`, the
     AX201 in the MSI GE76 (8087:0026, CNVi 0040 with a 4150 CNVr)
     `ibt-0040-4150.sfi`, which linux-firmware ships as a link to
     `ibt-0040-0041.sfi` (`make-system-disk.sh` follows the WHENCE
     links).
   - Legacy: `intel/ibt-<hw_variant>-<device_revision>.sfi` (or with
     the firmware variant for older parts).
   Already operational (a warm restart): the setup goes straight to the
   DDC step.
2. The file is requested (`Io.Firmware.RequestFirmware`, which answers
   once the system volume is mounted) and checked: its CSS header,
   RSA or ECDSA signature block, and the boot address from the command
   records (FC0E "write boot params").
3. Secure Send (FC09) in fragments of at most 252 bytes: the CSS header
   (type 00h), the public key (03h), the signature (02h), then the
   command records (01h) cut at record boundaries. ECDSA files (newer
   controllers that allow both) send the ECDSA header and key instead.
   The controller answers every fragment; the last is answered by the
   vendor event 06h (firmware downloaded), waited for 5 s.
4. Intel Reset (FC01: reset type 0, patch enable 1, DDC reload 0, boot
   option 1, the boot address), then the boot event (vendor 02h),
   waited for 5 s, and Read Version again to log what runs.
5. The DDC file (`ibt-....ddc`), its records written with FC8B, then the
   Intel event mask (FC52).

Log lines (amd64, the Framework 16's AX210):

```
[bluetooth] Intel TyP (AX210): bootloader, CNVi 0041 CNVr 0041, ... firmware intel/ibt-0041-0041.sfi
[bluetooth] firmware intel/ibt-0041-0041.sfi: 713792 bytes, ECDSA, boot address 00100800h, build 75-39.26
[bluetooth] firmware downloaded in N ms; booting
[bluetooth] Intel firmware running, ...
[bluetooth] device configuration intel/ibt-0041-0041.ddc: N records
```

A failure is logged ("Intel setup failed: ...") and kept as the
controller's message, which `bluetooth status` and the Control Panel
show; the controller stays unusable until it is replugged or resumed.

The firmware files: `scripts/bluetooth-firmware.list` (the AX210's
`ibt-0041-0041`, the AX201's `ibt-0040-4150`/`ibt-0040-0041`, and a few
of the same generations), fetched by `make bluetooth-firmware` into
`~/Downloads/sources/linux-firmware` and copied to the system disk's
`/lib/firmware/intel` with `LICENCE.ibt-firmware`; never committed.
Intermediate loader images (IML, the BlazarI generation) are not
handled.

## HCI core

`Bluetooth.Controller` holds a controller: the transport's routines,
the vendor setup, the receive ring, and two queues that keep to the
controller's flow control.

- Commands (up to 32 waiting): sent while the controller grants
  command credits (Num_HCI_Command_Packets of Command Complete/Status);
  one waits for its answer at a time where needed
  (`RunControllerCommand`, used by the setup and the Intel steps), the
  others are queued (`QueueCommand`). An answer that does not come in
  10 s is logged and the queue goes on.
- ACL (48 fragments of up to 1024 bytes): fragments of each L2CAP frame
  sized to the controller's buffers, sent while the controller has
  buffers (ACL and LE credits, or shared ones when LE has none of its
  own), counted per link and given back by Number Of Completed
  Packets. A link that goes away gives its credits back.

`Bluetooth.ControllerSetup` (after the vendor setup): Reset, Read Local
Version, Supported Features and Commands, BD_ADDR, Buffer Size (and LE
Buffer Size), Set Event Mask (and Page 2, LE Event Mask), Write Simple
Pairing Mode, Write Inquiry Mode (extended results), LE Host Supported,
Secure Connections Host Support, Class Of Device (laptop computer,
00010Ch), Local Name "FreePascalOS", Default Link Policy (role switch,
sniff), Page Timeout, then page scan on. A command the controller does
not support (its Supported Commands bit) is skipped; one that fails is
logged and the setup goes on. The line that says it is ready:

```
[bluetooth] ready: address 8C:F8:C5:xx:xx:xx, HCI version 0Ch, manufacturer 2, subversion ..., ACL 1021x4, LE 251x...   (the numbers vary)
```

`Bluetooth.Events` takes each event: command answers, inquiry results
(with RSSI, extended inquiry response), remote names, connection
requests (accepted from paired devices, or from any while
discoverable), connection complete/disconnection, the pairing events,
encryption changes, LE meta events (advertising reports, connection
complete and enhanced, long term key requests, the controller's P-256
key and DH key), and a hardware error, after which the controller is
set up again.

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

`Bluetooth.Sdp` serves PSM 1 and asks a HID device for its record (its
report descriptor) the first time it connects; the descriptor is kept
with the device (and in its bond, so a reconnection does not ask).

## HID over BR/EDR and HOGP

`Bluetooth.HidHost` opens the control (11h) and interrupt (13h)
channels to a paired HID device (or accepts them from it), with the
report descriptor from SDP, and hands its input reports (DATA|INPUT,
A1h) to `Bluetooth.HidInput`. Output reports (keyboard lights) go back
as SET_REPORT on the control channel.

`Bluetooth.Gatt` is the ATT client for LE devices (HID over GATT):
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
  frames a period), encoded (`Bluetooth.Sbc`, 128-sample frames) and
  sent as RTP packets (version 2, payload type 96, sequence, timestamp
  in samples) with the SBC header (frame count), as many frames as the
  channel's MTU takes (at most 15). When the ACL queue is short of room
  (8 slots or fewer), a packet is dropped rather than letting the sound
  fall behind.
- While a device streams, the Bluetooth service makes the Bluetooth
  output the default one (`ControlAudioSetDefaultOutput`) and gives the
  default back when it stops.

```
[bluetooth] A2DP 'WH-1000XM4': SBC 48000 Hz joint stereo, 16 blocks, 8 subbands, bitpool 53, 119-byte frames, 7 a packet
```

The SBC encoder: polyphase analysis filter (the specification's
prototype filter, fixed point), scale factors, bit allocation
(loudness and SNR), joint stereo decided per subband, quantization and
the frame's CRC-8. Checked by `make bluetooth-sbc-check` against
ffmpeg's decoder and sbcinfo (from the host when they are there):
37.7 dB SNR for a 48 kHz joint stereo sweep at bitpool 53.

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
- The taskbar's Bluetooth icon (`Desktop.BluetoothIndicator`: off, on,
  connected; the tooltip names the connected devices), the list it
  opens (`Desktop.BluetoothPopup`: on/off, the devices, Pair, Connect or
  Disconnect, Look for devices, the settings), and the questions of
  pairings started there or by a device, with a balloon when one
  started there ends.

## Bluetooth tests and what is not done

Host tests (`make bluetooth-test`, tools/BluetoothTest, range checks
on): HCI command and event packets, ACL reassembly, L2CAP signalling
(commands, configuration options), SDP (requests, a HID record, our
record whole and in 16-byte parts with continuation states),
advertising and EIR data, the A2DP codec choice and media header, the
SMP functions against the specification's sample data (c1, s1, f4, f5,
f6, g2, ah), the Intel version parsing and firmware names for both
laptops, the Secure Send fragmenting of the real firmware files when
`~/Downloads/sources/linux-firmware` has them, and the SBC encoder (frame
lengths and round trips through its own decoder at 48 and 44.1 kHz,
4 and 8 subbands, mono and stereo).

No emulator has a Bluetooth controller (QEMU dropped its usb-bt-dongle),
so the stack itself runs only on real machines: the log lines above
are what to look for on the Framework 16 (AX210, 8087:0032 on port 1-5)
and the GE76 (AX201 as 8087:0026, `ibt-0040-4150`).

Left for later:

- SCO/eSCO and the hands-free and headset profiles (isochronous USB
  transfers first);
- file transfer (OBEX), AVRCP (media keys, absolute volume), PAN;
- resampling for sinks without 48 kHz, AAC and other codecs;
- the peripheral role and advertising (our GATT server is a stub);
- a GATT attribute cache (HOGP discovers on every connection);
- the PlayStation controllers' Bluetooth report modes (their USB
  modes work);
- Intel's intermediate loader images (IML), other vendors' firmware
  setup (Realtek, MediaTek), more than one controller.
