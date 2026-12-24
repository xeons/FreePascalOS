# Security devices

<!-- summary: the TPM 2.0 (command response buffer, TIS FIFO, commands, /dev/tpm0, random numbers), what is left out -->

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
100-500 us sleeps between polls are 1 ms here (the scheduler's sleep).
Left out: interrupts (off in Linux by default), Braswell's LPC CLKRUN#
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
- `make tpm-test` also runs `tools/TpmTest/TpmTisTest` (76 checks): the
  FIFO over a played register file with the TIS state machine (ACCESS,
  STS with dataExpect, tpmGo, dataAvail, responseRetry, the burst
  count, the data FIFO) and a small TPM 2.0 behind it: the setup, the
  bootstrap and the timeouts it changes, bursts both ways, data left
  over read again, a command never done cancelled, a zero burst count,
  a locality never granted, no access valid, the invalid status logged
  once, the iTPM probe, Infineon's retries exhausted, Winbond's, STM's
  and Atmel's quirks, a TPM 1.2 tag, and the PCR allocation's -EFAULT
  after an unknown bank.
- No software TPM (swtpm) is installed, so QEMU has no TPM: the QEMU
  tests only show that nothing binds there.
