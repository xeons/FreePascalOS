# Security devices

<!-- summary: the TPM 2.0 (command response buffer, TIS FIFO, commands, /dev/tpm0, random numbers), the Intel ME interface (HBM, MKHI firmware version), what is left out -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

Devices a laptop has for keys and measurements: the TPM. Both of the
small laptops (Asus E210MA, Gemini Lake; Acer with the Pentium N4200,
Apollo Lake) have Intel PTT, the firmware TPM 2.0 of the processor's
security engine, as `MSFT0101` with a command response buffer.

## The TPM

**Finding it** (`Drivers.TpmCrbAcpi`, Linux 7.3.7's `crb_acpi_probe`).
`tpm_crb` binds `MSFT0101` and reads the `TPM2` table (at least 52
bytes, else "[Firmware Bug]: failed to get TPM2 ACPI table"): its
control address and start method. 7 is the command buffer, which Intel
PTT uses (the E210MA: control area at FED40040h, its `_CRS` FED40000h
for 5000h bytes); 2 and 8 start each command with the ACPI start `_DSM`
(6BBF6CAB-5463-4714-B7CD-F0203C0368D4, revision 1, function 1); 6 is the
TIS FIFO (`Drivers.TpmTisAcpi`, below), declined here; Arm's SMC (11) and FF-A (15) and AMD
Pluton's doorbell (13) are declined with a message. On an AMD processor
the random number generator is turned off ("Disabling hwrng").

**The command response buffer** (`Drivers.TpmCrb`, tpm_crb.c). The
control area must lie in one of the device's memory ranges (at most
three). With start method 7 and the range starting 40h before the
control area, that is the locality area: locality 0 is asked for through
`loc_ctrl` and waited for in `loc_state` (assigned and valid, 200 ms).
Before commands the chip is made ready (`ctrl_req` bit 0 waited to
clear), after them idle (bit 1), except for start methods 2 and 8. The
command and response buffers' addresses and sizes come from the control
area (a size past its range cut to it, one buffer for both only with
equal sizes). A command is copied in, `ctrl_start` set (start method 7 or
any `MSFT0101`) or the `_DSM` called; it is done when `ctrl_start`
clears; the answer's header gives its length; `ctrl_sts` bit 0 is an
error; `ctrl_cancel` cancels.

**The TIS FIFO** (`Drivers.TpmTis`, `Drivers.TpmTisAcpi`; Linux's
tpm_tis.c and tpm_tis_core.c). Whether the Acer's PTT is CRB or FIFO is
not known; both are driven. `tpm_tis` takes `MSFT0101` when the TPM2
table's start method is 6 (a missing or short table is "[Firmware Bug]:
failed to get TPM2 ACPI table"), and `PNP0C31`, `ATM1200`, `IFX0102`,
`BCM0101`, `BCM0102`, `NSC1200`, `ICO0102` without a table check; the
first memory range holds the registers (5000h bytes at FED40000h).
Interrupts stay off as in Linux, whose `interrupts` option is false:
every wait polls. The setup: DID_VID, access valid waited for (timeout
A), the interrupt enable register given the sources INTF_CAPABILITY
offers with the global enable off, `tpm2_probe` (a TPM 1.2 tag is
declined: "TPM 1.2 is not driven"), RID ("2.0 TPM (vendor-id 0x8086,
device-id 0x.., rev-id N)"), Intel's iTPM probe (TPM 1.2 GetTicks sent
without, then with the workaround, "Detected an iTPM."; `INTC0102` sets
it at once). Localities: requestUse, then active and valid polled every
5 ms for timeout A; a count of users, activeLocality written when the
last goes. A command: commandReady if the chip is not ready (timeout
B), bursts of the burst count (STS bits 8-23, polled for timeout A)
with stsValid (timeout C) and dataExpect checked after each, the last
byte, dataExpect clear, tpmGo; -EIO and Infineon's stsValid -EAGAIN send
again up to 50 times ("Exhausted 50 tpm_tis_send_data retries"). Done
when STS shows dataAvail and stsValid; the answer in bursts, header
first, then stsValid and no data left, else responseRetry and read
again (50 times); commandReady after. A request counts as cancelled
when STS is commandReady alone (Winbond: valid, or valid and ready;
STM: valid and ready). Timeouts are TIS_TIMEOUT_*_MAX (750, 4000, 750,
750 ms) until `tpm2_get_timeouts` makes them 750, 4000, 200 and 30. The
vendor quirks: Atmel's longer polls, Infineon's stsValid retry,
Winbond 00FEh's 5 ms settle after giving up the locality. Resume
starts and stops the chip before commands go through (tpm_tis_resume);
removal unregisters and clears the global interrupt enable. Linux's
100-500 us sleeps between polls are 1 ms here (the scheduler's sleep);
Atmel's 14.7-15 ms are 15 ms, between status polls and send retries
alike. A function-by-function comparison with tpm_tis.c and
tpm_tis_core.c found only that and the exhausted-retries message's
wording to fix. Left out: interrupts (off in Linux by default; with them
on, Linux probes the line with a TPM2_GetCapability and falls back to
polling, which is where this driver stays), Braswell's LPC CLKRUN#
workaround (`is_bsw`: Airmont only, neither laptop), TPM 1.2, the
`force` and `hid` options.

**Commands** (`Drivers.TpmTransport`, `Firmware.TpmCommands`;
tpm-interface.c, tpm2-cmd.c). A command's completion is polled every
millisecond for Linux's duration of it (TPM2_SelfTest 3 s, GetRandom
2 s, GetCapability 750 ms, CreatePrimary 300 s, others 120 s); late, it
is cancelled ("Operation Timed out"). `TPM_RC_RETRY` and `TPM_RC_TESTING`
send it again after 20 ms, doubling, up to 2 s. Bootstrapping
(`tpm_chip_bootstrap`): locality and ready, TPM2_SelfTest (quick, then
full); on `TPM_RC_INITIALIZE` TPM2_Startup(CLEAR) ("starting up the TPM
manually") and the self test again; the number of commands
(`TPM_PT_TOTAL_COMMANDS`) and their attributes; the PCR banks
(`TPM2_CAP_PCRS`: banks with a PCR selected; SHA-1, SHA-256, SHA-384,
SHA-512 and SM3-256 sized from the table, others by reading their PCR
0). A failure reading the attributes is the field failure mode,
`TPM_RC_UPGRADE` or no data the field upgrade mode: the driver goes on,
without random numbers or banks. Then PCRs can be read (`TpmReadPcr`)
and random numbers asked for (TPM2_GetRandom, up to 128 bytes, six
tries). Linux's HMAC sessions (`TCG_TPM2_HMAC`) are not done:
GetRandom goes without a session, as with that option off.

**The chip** (`Drivers.TpmChips`, tpm-chip.c, tpm-dev.c). Each chip has
a mutex; every use starts it (locality, ready) and stops it (idle,
locality given up), and is refused while suspended. It registers:
- the entropy source `tpm-rng-N` (Io.EntropySources: the `hwrng`
  thread feeds the kernel's pool from it; quality the default 1024);
- `/dev/tpmN`, one open at a time: a write is one whole command (at
  most 4096 bytes, at least 6 and its header's length; EBUSY while an
  answer is unread, EPIPE when the chip does not start), the answer is
  read after it, in parts if wanted. No `/dev/tpmrmN` resource manager
  and no non-blocking writes;
- a power handler: suspend sends TPM2_Shutdown(STATE) (errors ignored,
  "Ignoring error while suspending", as `tpm_pm_suspend`), resume lets
  commands through again;
- unregistering (removal, or the machine going down) sends
  TPM2_Shutdown(CLEAR) (`tpm_del_char_device`, `tpm_class_shutdown`);
- /dev/tpmN: an answer not read in 120 s is dropped (Linux's
  user_read_timer, "TPM user space timeout is deprecated"); a failed
  write returns `tpm_dev_transmit`'s errno as it is (ETIME, ECANCELED);
- the node's properties `tpm.version` (2), `tpm.manufacturer` (from
  `TPM_PT_MANUFACTURER`, "INTC" for PTT), `tpm.firmware-version`
  (`TPM_PT_FIRMWARE_VERSION_1` and `_2` as four numbers), `tpm.pcr-banks`,
  `tpm.commands`, `tpm.firmware-upgrade`.

Logged at start:
`[tpm_crb] start method 7, control 0xFED40040, command 0xFED40080+0xF80, response 0xFED40080+0xF80`
and `[tpm_crb] tpm0: TPM 2.0, N commands, PCR banks 0x0004/20 0x000B/32, random numbers as tpm-rng-0`
(the buffer addresses are what the control area gives; these are PTT's
usual ones).

For the FIFO: `[tpm_tis] 2.0 TPM (vendor-id 0x8086, device-id 0x..., rev-id N)`
and `[tpm_tis] tpm0: TPM 2.0, N commands, PCR banks ...`; a failure
`[tpm_tis] TPM vid 0x8086, did 0x... init failed with error -19`.

Left out: TPM 1.2,
the event log, IMA, the physical presence interface, HMAC sessions, the
resource manager, Pluton and the Arm start methods.

## The Intel ME interface

`kernel/drivers/mei` ports Linux 7.3.7's drivers/misc/mei (pci-me.c,
hw-me.c, init.c, interrupt.c, client.c, hbm.c, bus.c, bus-fixup.c). The
Gemini Lake laptop's 8086:319A and the Apollo Lake laptop's 8086:5A9A
are `MEI_ME_PCH8_CFG`: six firmware status registers (HFS_1..6 at 40h,
48h, 60h, 64h, 68h, 6Ch), the MKHI version query, no quirk probe, no
DMA ring, no ME_TRC. All 83 ids of pci-me.c bind with their
configuration (`Drivers.MeiPciIds`); the Node Manager and SPS quirks
read function 0's status registers and decline ("Device doesn't have
valid ME Interface").

The units: `Drivers.MeiTypes` (values, records, the device's
environment as routines), `Drivers.MeiHardware` (H_CSR at 4, ME_CSR_HA
at Ch, the host window at 0, the ME window at 8, H_D0I3C at 800h; the
circular buffers' depth and pointers, the link reset and start, D0i3),
`Drivers.MeiHbm` (the bus messages), `Drivers.MeiRequests` (request
blocks and their lists), `Drivers.MeiClients` and
`Drivers.MeiTransfers` (connections, flow control, reads and writes),
`Drivers.MeiInterrupt` (the thread handler and the stall timer),
`Drivers.MeiInit` (reset, start, restart, stop), `Drivers.MeiMkhi` (the
bus rescan and the MKHI fixup), `Drivers.MeiFiles` and
`Drivers.MeiCharDevice` (/dev/mei0), `Drivers.MeiPci` (the PCI driver).

The start: BAR 0 mapped, bus mastering, MSI (else the line, else
polling every 100-500 ms), then `mei_start`: the link reset (H_RST with
H_IG; the firmware's ready interrupt; H_RST released, H_RDY and H_IG
set), HOST_START with version 2.2, the firmware's version (2.0 on these
parts gives power gating, dynamic clients, immediate enumeration,
disconnect on timeout, fixed address clients and the OS version
message; 2.2 adds the capabilities request), the enumeration, each
client's properties, then ENABLED and the bus rescan. Up to three
consecutive resets, then the device is disabled. The rescan connects
the fixed address MKHI client (55213584-9a29-4916-badf-0fb7ed682aeb),
sends GEN_GET_FW_VERSION (FFh, 02h) and logs each version block
("FW version0 platform:major.minor.hotfix.build"), then sends the OS
version rule (FWCAPS 03h/06h, PTT feature, OS type 2, as an internal
message) and disconnects.

Interrupts: the handler reads H_CSR and, when H_IS or the D0i3 status
is up, turns the device's interrupt enables off and queues a deferred
call, which wakes the interrupt worker (`mei-interrupt`); that thread
runs `mei_me_irq_thread_handler` under the device lock (the firmware's
reset and ready, the ME buffer's messages, then the control messages
and writes once the host buffer is free), turns the enables on again,
and runs the 2 s stall timer (the handshake's 15 ticks, a connect's 3).
A second worker (`mei-work`) runs `reset_work` and `bus_rescan_work`,
which wait for the first; a reset the timer asks for runs there too.
Suspend runs `mei_stop` (no HOST_STOP: the link is reset with
interrupts off and D0i3 entered when HFS_1 bit 31 says it is there)
and frees the interrupt; resume connects it and runs `mei_restart`,
the timer again a second later. Stopping the driver stops the link and
both threads. Node properties: `mei.hbm-major`, `mei.hbm-minor`,
`mei.d0i3`, `mei.host-buffer-depth`, `mei.interrupts`.

Requests are Linux's request blocks (`Drivers.MeiRequests`, struct
mei_cl_cb) on its lists: control messages wait on `ctrl_wr_list` in the
order they were asked for, across clients, and on `ctrl_rd_list` for
their answer; writes go on `write_list` (no credit, or more than the
host buffer holds) and `write_waiting_list` (all of it written, the
firmware not done), up to `tx_queue_limit` (50) a client; reads wait on
the client's `rd_pending` and finish on `rd_completed`, each of at least
the client's mtu; a fixed address client gets a new block for each
message. The interrupt thread moves what finishes to a list of its own
and completes it at its end (`mei_irq_compl_handler`). An answer that
matches no request goes to the last request's client, as
`mei_hbm_cl_res` does. Firmware clients are listed last added first
(`list_add`), host clients in the order they were linked. The vtag
header (`MEI_EXT_HDR_VTAG`) goes on a write's first fragment; a read's
vtag must match its block's (`mismatched tag`) and picks the open file.

Differences from Linux: a timer reset runs on the work thread; the
requests finished before a read error are completed too (Linux leaves
them on the thread's list); a firmware disconnect request's answer
block is freed when a disconnect flushes it (Linux drops it from the
list only); one wake event serves every wait (checked every 10 ms at
most). Left out: runtime power gating (the device stays in D0 while
driven, as Linux with runtime power management off), the DMA ring
(none for PCH8; newer parts run without it, as Linux does when it
cannot allocate one), client DMA, notifications, client drivers on the
bus (HDCP, PAVP, NFC, the watchdog), the GSC and IVSC variants, sysfs.

### /dev/mei0

`Drivers.MeiFiles` is main.c's file operations, `Drivers.MeiCharDevice`
the device: `/dev/meiN`, the lowest free number, made once the link is
up and taken away after the stop (its opens then answer ENODEV). Each
open is a host client (`mei_open`: ENODEV unless the link is enabled).
The ioctls go through `CallControlHandleWithData`, which copies the
record in and back as the C library reads `_IOC`'s size and direction:

| ioctl | number | record |
|---|---|---|
| `IOCTL_MEI_CONNECT_CLIENT` | C0104801h | 16 bytes: the uuid in, `struct mei_client` (max_msg_length, protocol_version) out |
| `IOCTL_MEI_CONNECT_CLIENT_VTAG` | C0144804h | 20 bytes: the uuid and the vtag in, `struct mei_client` out |
| `IOCTL_MEI_NOTIFY_SET`, `_GET` | 40044802h, 80044803h | EOPNOTSUPP (the C library makes it ENOTTY) |

The connect is EBUSY unless the open is new or disconnected, ENOTTY
for an unknown uuid or a fixed address client the firmware does not
allow (`hbm_f_fa_supported`), waits for the firmware, and when it fails
in a link reset waits 500 ms for the link and tries again. With vtags
(HBM 2.2 and the client's `vt_supported`) a plain connect is a vtag
connect with vtag 0; the vtag connect wants vtag 1-255 (EINVAL), and
EOPNOTSUPP without them. A read takes the next message, in parts if
the buffer is short (the file's offset), its error if it failed, and
waits for one otherwise; a write is queued at once (EFBIG past the
mtu) and waits only while 50 are queued. Release disconnects, frees
the queues and unlinks. Waiting reads and writes are requests kept on
the open and finished when the interrupt thread says the client
changed; they can be cancelled.

A read woken by the disconnect answers ENODEV even if a message is
there, as `mei_read` after its wait. An open is writable while fewer
than `tx_queue_limit` writes are queued (`mei_poll`'s EPOLLOUT): the
open's own writable event (`TDeviceFile.WritableEvent`, which
`Processes.HandleReadiness` and `Processes.WaitCalls` take before the
device's). `ControlSetNonBlocking` (`CallControlHandle`, as on the
event descriptors and serial ports) makes a read with no message
waiting and a write with the queue full fail with ErrorWouldBlock
(`O_NONBLOCK`'s -EAGAIN). `IOCTL_MEI_NOTIFY_SET` checks its value
(EINVAL unless 0 or 1) before answering EOPNOTSUPP.

Differences: poll cannot ask the driver, so a read is kept asked for
(a flow control credit given) from the connect on and after each
message taken, as Linux's `mei_poll` does when it is called; an open
is ready to read and write while it is not connected (Linux: EPOLLERR
alone). `O_NONBLOCK` itself does not reach the driver yet: the C
library keeps it in its descriptor table and sends
`ControlSetNonBlocking` only for event descriptors (`set_status_flags`
in `files.cpp`), and the open flags have no non-blocking bit, so
until the C library sends it for device handles too, `open(O_NONBLOCK)`
and `fcntl` leave /dev/meiN blocking. Notifications (`hbm_f_ev_supported`,
which HBM 2.0 has) are not implemented. The vtag map holds the open's own
file: Linux lets a second file with another vtag share a connected
host client; here it connects on its own. No fsync (`mei_fsync`),
fasync or sysfs.

Expected log lines on both laptops:

    [mei_me] 0000:00:0f.0: link up: HBM 2.0, host buffer N slots, MSI
    [mei_me] 0000:00:0f.0: FW version0 P:M.m.h.b
    [mei_me] 0000:00:0f.0: FW version1 ...

and on a failure `wait hw ready failed`, `hw_start failed ret = -62 fw
status = ...`, `unexpected reset: dev_state = ENABLED fw status = ...`
or `link layer initialization failed.`

## Tests

- `make tpm-test` (`tools/TpmTest`): the commands byte for byte and
  their durations; answers parsed (a property, PCR banks with one unknown
  bank, command attributes with ContextSave's handle count, a PCR digest,
  random bytes, short answers refused); the command response buffer
  against a played CRB device in PTT's layout: the setup (locality area,
  buffers, a buffer past its range cut, unequal shared sizes refused, no
  memory range, a locality never granted), bootstrapping through
  `TPM_RC_INITIALIZE` and Startup, the banks, GetRandom over short
  answers and its six tries, `TPM_RC_RETRY` after 20 and 40 ms, a
  command timed out and cancelled, the error bit, an unknown command's
  message, Shutdown(STATE), and start method 2 through the `_DSM`.
- `make tpm-test` also runs `tools/TpmTest/TpmTisTest` (78 checks): the
  FIFO over a played register file with the TIS state machine (ACCESS,
  STS with dataExpect, tpmGo, dataAvail, responseRetry, the burst
  count, the data FIFO) and a small TPM 2.0 behind it: the setup, the
  bootstrap and the timeouts it changes, bursts both ways, data left
  over read again, a command never done cancelled, a zero burst count,
  a locality never granted, no access valid, the invalid status logged
  once, the iTPM probe, Infineon's retries exhausted, Winbond's, STM's
  and Atmel's quirks (its 15 ms between polls), a TPM 1.2 tag, and the PCR allocation's -EFAULT
  after an unknown bank.
- `make mei-test` (`tools/MeiTest`, 308 checks) plays an ME
  (`MeiFirmware.inc`): the header and message encodings, H_CSR and
  ME_CSR_HA with the buffers' pointers (wrap, overflow, the write's
  padding, write-1-to-clear status, the quick handler), the start at
  HBM 2.0 and 2.2 (the features, the capabilities granted, the
  enumeration's and properties' messages), the MKHI version and OS
  messages, a dynamic client's connect, flow control, write, read,
  timeout and disconnect, a firmware reset, the stop, D0i3 left at the
  start and entered at the stop, and the failures (no ready: three
  resets; no answer; a version not spoken; a corrupted header; a
  message for nobody; the stall timer; a connect timeout).
  `MeiQueueChecks.inc`: the lists' order, three writes in flight and
  the queue limit, two clients' control messages in order, the
  unmatched answer, the timer after a timeout, vtags written, matched
  and dropped, a fixed address client's messages, the firmware's
  disconnect request, no memory, the isolation exit's states, and no
  request block left over. `MeiFileChecks.inc`: the ioctl numbers and
  record sizes, open, the connects and their errors, vtag connects,
  read in parts, write, the queue full, poll's state, release.
- QEMU has no ME interface; the driver is tested on the laptops.
- No software TPM (swtpm) is installed, so QEMU has no TPM: the QEMU
  tests only show that nothing binds there.
