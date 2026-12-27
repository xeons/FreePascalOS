# Driver framework: user-mode drivers, U6 as built

<!-- summary: user-mode drivers stage U6 as built: the "later" rows measured in QEMU under KVM in both modes (USB audio periods through usbisotest in user mode against the kernel's usb-audio, bulk reads through libusb in user mode against the kernel's usb-storage), the figures, and the decision per row (USB audio, USB network dongles, Bluetooth profiles, HD Audio all stay in the kernel, with why; the Bluetooth profiles later moved to the service); the read-ahead's stall recovery found in QEMU; the measurement script -->

Status: **built** (stage U6 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U5](driver-framework-user-mode-u5.md).
U6 is an evaluation: its output is measurements and a decision for
each row the design left "later". This note gives the figures, how
they were taken, and the decisions.

| Stage | State | Where |
|---|---|---|
| U0 to U5 | built | [U0](driver-framework-user-mode-u0.md), [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md), [U3](driver-framework-user-mode-u3.md), [U4](driver-framework-user-mode-u4.md), [U5](driver-framework-user-mode-u5.md) |
| **U6** | built: the measurements (`make user-mode-u6-measurements`), the decisions below | `scripts/measure-user-mode-u6.py`, `userland/lib/drivers/usbisotest` (the audio period stream), `userland/tests/usbdrivertest.pas` (`audio`, `busy`), `ports/devel/libusb/files/libusbtest.c` (`bulk-read`) |

## What was measured, and how

`make user-mode-u6-measurements` boots the system twice in QEMU under
KVM (4 processors, 2 GB, QEMU's xHCI) with QEMU's USB audio device
(`usb-audio`, 46F4:0002, 48 kHz 16-bit stereo) and a 64 MiB USB stick
(`usb-storage`, 46F4:0001), and prints every figure with `[u6]`:

- **Boot 1, user mode** (`driver.test=usb`). `usbisotest` (dual mode,
  in a host process) drives the audio device's streaming interface.
  `usbdrivertest audio 10` sends it `DriverControlUsbTestAudioPeriods`:
  for 10 s it keeps 2 periods of 5 ms queued (5 isochronous packets of
  1 ms, 192 bytes each), as an audio driver does, and submits the next
  period as each one completes. Every completion carries when its
  last packet finished on the bus (`ReportTime`, the relay's stamp in
  the completion handler); the host notes how long after that it had
  the completion (Sys.Time's monotonic clock), and reports the
  median, the 99th and 99.9th percentiles and the maximum, missed and
  failed packets, and completions later than a period (5000 µs: the
  next period would have run dry). `usbdrivertest busy` measures the
  processors' busy share over the same 10 s (Sys.SystemUsage), and the
  host's processor time is read from its process. The run is repeated
  with `burn -t 4` spinning on every processor. Then the stick is
  unbound from `usb-storage` (`devices unbind -y`) and read through
  `/dev/usb` by libusb: `libusbtest bulk-read` sends bulk-only
  transport READ(10) commands (CBW, data, CSW, with REQUEST SENSE on
  a check condition) of 4 KiB and of 64 KiB.
- **Boot 2, kernel mode** (no test option). The kernel's `usb-audio`
  plays a 10 s tone (`tone -d /dev/audioN 440 11`), processors' busy
  share measured idle and under `burn`; the stick is read by the
  kernel's `usb-storage` (`dd` of `/dev/diskN`, 4 KiB and 64 KiB
  blocks).

The kernel-mode audio path has no per-period stamp of its own (the
kernel's usb-audio is fed by the mixer at dispatch level, with no
process wake-up in between), so the comparison for audio is the
user-mode hop's latency against the period, and processor time in
both modes.

## The figures

Four runs on the development host (an i9-12900H under KVM), the
user-mode audio stream each time 2001 completions, 10005 packets:

| | run 1 | run 2 | run 3 | run 4 |
|---|---|---|---|---|
| user mode, audio periods, idle: host latency median / 99th / 99.9th / max | 24 / 60 / 194 / 213 µs | 72 / 213 / 392 / 895 µs | 79 / 181 / 260 / 286 µs | 88 / 227 / 455 / 572 µs |
| the same with `burn` on 4 processors | 12 / 27 / 36 / 72 µs | 14 / 34 / 50 / 60 µs | 15 / 24 / 40 / 50 µs | 10 / 21 / 23 / 41 µs |
| missed packets, failed packets, completions later than a period | 0, 0, 0 (both) | 0, 0, 0 (both) | 0, 0, 0 (both) | 0, 0, 0 (both) |
| usbisotest's host, processor time in 10 s (idle; under `burn`) | 53 ms; 31 ms | 156 ms; 32 ms | 161 ms; 29 ms | 185 ms; 29 ms |
| processors busy, user-mode periods (system idle 0.1 to 0.3 %) | 0.3 % of 4 | 0.8 % of 4 | 0.8 % of 4 | 0.9 % of 4 |
| processors busy, kernel usb-audio playing (system idle 0.1 to 0.2 %) | 0.3 % of 4 | 0.1 % of 4 | 0.7 % of 4 | 0.8 % of 4 |
| kernel usb-storage, `dd` 4 KiB / 64 KiB blocks | 12.8 / 46.4 MB/s | 12.3 / 47.5 MB/s | 12.6 / 40.0 MB/s | 12.3 / 44.2 MB/s |
| libusb in user mode, READ(10) of 4 KiB / 64 KiB | not taken (see below) | not taken | 0.3 MB/s (11777 µs a command) / 4.7 MB/s (14062 µs a command) | 0.3 MB/s (11900 µs) / 4.7 MB/s (14017 µs) |

What they say:

- **The user-mode hop for a period** is a few tens of microseconds at
  the median and stays under 0.5 ms at the 99.9th percentile against a
  5 ms period (the design's budget: under 500 µs of jitter); the worst
  of 8000 periods was 0.9 ms, still more than four times inside the
  period, and no packet was missed or late in any run, idle or under
  full load. Under `burn` the latency is lower: a spinning guest has
  no halted processor to wake (under KVM, waking a halted virtual
  processor goes through the host's scheduler), so the idle figures
  are the worse case.
- **Processor cost** is small in both modes: 200 wake-ups a second cost
  the host 3 to 19 ms of processor time a second (0.3 to 1.9 % of one
  processor); the kernel's usb-audio is within the measurement's noise
  of idle.
- **Bulk through libusb** in QEMU costs about 11 ms a command. That is
  not the path's cost: the relay reads a bulk IN endpoint ahead
  (1024-byte reads, U3's protocol 1.3), and QEMU's `usb-storage`
  stalls an IN token outside a command's data and status phases (its
  `usb_msd_handle_data` answers USB_RET_STALL), where a real
  bulk-only device NAKs. Each command's read-ahead after the status
  stalls once, and the xHCI driver's pipe recovery (Reset Endpoint,
  CLEAR_FEATURE(ENDPOINT_HALT), then a pause of 10 ms times the
  failures since the last good read) costs the 10 ms. The
  difference between the two sizes is the path itself: 60 more
  1024-byte reads cost 2117 to 2285 µs, 35 to 38 µs a read, 27 to
  29 MB/s through the user-mode path against 40 to 47 MB/s for the
  kernel's usb-storage at 64 KiB (21 to 25 µs a KiB). Run 4 read 8 MiB
  in 4 KiB commands instead of 64 MiB (the 11 ms a command). Runs 1 and 2 have no libusb figure: the backend
  ended a transfer at the first read shorter than asked (fixed, below)
  and `devices unbind` waited for a confirmation (`-y` since).

## Decisions

| Row (the design's "later") | Decision | Why |
|---|---|---|
| **USB audio** | **kernel** | The budget fits (above), so the dual-mode path stays available and tested (`usbisotest`), but the move buys little and costs a crossing each way: the period data comes from the kernel's mixer and goes to the kernel's xHCI driver, so a host would sit between two kernel parts for every period, as the design's Ethernet row argues for the receive path. The parsing a user-mode driver would contain (the class descriptors) is read once at bind, from Linux's `sound/usb` tables, and is covered by the camera and audio QEMU tests. A vendor USB audio device with a protocol of its own (a DSP headset's controls) can still be a user-mode driver: the isochronous path and the period figures above are what it would have. |
| **USB network dongles, tethering** (CDC ECM/NCM, RNDIS) | **kernel** | The user-mode bulk path moves 27 to 29 MB/s (about 230 Mb/s) through the read-ahead's 1024-byte reads in QEMU, below a USB 3 gigabit dongle (RTL8153: 1 Gb/s, RTL8156: 2.5 Gb/s) and below the kernel's 40 to 47 MB/s on the same device; and every received frame would cross twice, into the host and back into the kernel's network stack, the reason the design keeps Ethernet in the kernel. Network boot over a dongle (the design's other condition) also needs it there. No dongle driver exists in either mode yet; when one is written it is a kernel module. |
| **Bluetooth profiles** (SDP, RFCOMM, HFP, A2DP and SBC, GATT, HOGP; open question 7) | **kernel**, the stack whole (reversed 2026-12-26: the profiles moved to the Bluetooth service with Linux's split, the media stream, voice links, RFCOMM and classic HID staying kernel; see the design's "Bluetooth profiles") | Not measurable here: QEMU has no Bluetooth controller and the host's must not be passed in. Decided on the paths: A2DP and the hands-free audio are periods from and to the kernel's mixer (USB audio's double crossing, with SBC and mSBC coding in between), and HID and HID over GATT keyboards and mice must work at the login screen with the driver service down, as the boot keyboard and the touchpad do. The profiles parse bytes a remote device chose: they keep the kernel's bounds checks and the Bluetooth tests. |
| **HD Audio, ACP** (and HDMI audio) | **kernel** | The design put it after USB audio, which stays; one interrupt a period moves the same period data between the mixer and the controller, and HDMI audio is tied to the display drivers (ELD, the audio component) that are kernel by the design. No dual-mode HD Audio driver exists to measure; the user-mode figures above bound what the hop would add. |

The design's tables say these rows are "kernel (decided at U6)" now,
but for the Bluetooth profiles, moved to the service afterwards: the
two reasons above are met by keeping the media stream, the voice links
and classic HID in the kernel (no period crosses into a process, a
bonded keyboard works without the service), as Linux does.

## What building U6 changed

- **libusb's bulk IN across the read-ahead** (the port's revision 2):
  the back end ended a transfer at the first completion shorter than
  the piece it asked for. The relay reads a bulk IN endpoint ahead in
  1024-byte reads, so a 4 KiB transfer came back as 1 KiB and a
  bulk-only command's status was read as data. A piece that comes back
  short but a whole number of the endpoint's packets now goes on, as a
  host controller ends a transfer only at a short packet
  (`freepascalos_usb.c`, `max_packet` from the grant's endpoint).
- **The read-ahead and a device that stalls an idle IN** (QEMU's
  usb-storage) cost a stall recovery each time: noted, not changed. The
  read-ahead is U3's design for bulk IN (nothing dropped, the endpoint
  held when reads are not taken); real bulk-only devices NAK, and
  bulk-only storage stays the kernel's (the boot set).

## Tests

- `make user-mode-u6-measurements`: the two boots above; it fails only
  when a measurement could not be taken (the shell, usbisotest
  running, its start stream, both audio runs, the stick unbound and
  read both ways, the kernel's usb-audio and its audio output, both
  `dd` runs). Its figures are printed, not checked against limits: they
  depend on the host.
- `usb-u3-driver-test` (its raw section runs libusbtest, listdevs and
  testlibusb, so the back end's change is covered there too) and
  `usb-camera-test` (usbisotest's start stream in user mode).
