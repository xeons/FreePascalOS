# Class survey drivers: platform, virtio, network and display link

<!-- summary: As built: the class survey's remaining platform, virtio, network and display-link drivers (Intel PMC core, AMD PMF, AMD SFH, SteelSeries, igc, the virtio devices, DisplayPort alternate mode and MST), each read from Linux 7.3.7 and compared after; the diagnostic views (/dev/NAME, debugfs's equivalent) -->

The class survey's second table ([driver-framework-status.md](driver-framework-status.md),
"Class survey: remaining items as of phase 8") left a driver per row.
This note says how each was built: what of Linux 7.3.7 it follows, what
was decided, what the comparison after found, and what is left. Each
was read from the reference before it was written and compared with it
after, by a pass of its own.

## Diagnostic views

What Linux puts in debugfs (`/sys/kernel/debug/pmc_core/ltr_show`) a
driver here gives as one character device for root, `/dev/NAME`
(`Io.DiagnosticFiles`). Reading it gives every view the driver has,
each under a line `==> VIEW <==` (as `head(1)` prints several files),
in the reference's own format, so its output reads as Linux's. A write
of `VIEW TEXT` hands the text to that view's write routine:

    cat /dev/pmc_core
    echo "ltr_ignore 3" > /dev/pmc_core      # Linux: echo 3 > pmc_core/ltr_ignore
    echo "lpm_latch_mode S0i3.0" > /dev/pmc_core

The text is made when the file is opened (64 KiB at most) and read from
there, so one read sees one moment. One device per driver rather than
per view: /dev holds 128 devices, and Linux's directories have a dozen
files each. The views' text is written with `Io.ViewText`, which has
the printf widths (`%-32s`, `%15s`, `0x%-16x`) the reference's views
use; it is plain Pascal, so host tests compare whole lines.

`RemoveDiagnosticFile` takes the views back when a driver stops (an open
file reads what it already has, a write fails); the device stays listed
and gets the views again when the driver starts.

## Intel PMC core

Linux 7.3.7's `drivers/platform/x86/intel/pmc/`: `core.c`, `core.h`,
`pltdrv.c`, `ssram_telemetry.c` (base discovery), and every
generation's file: `spt.c`, `cnp.c`, `icl.c`, `tgl.c`, `adl.c`,
`mtl.c`, `arl.c`, `lnl.c`, `ptl.c`, `wcl.c`, `nvl.c`.

- **Tables written from the source.** `scripts/intel-pmc-maps.py`
  reads the generations' files, `core.h`, `msr-index.h` and
  `intel-family.h` and writes `Drivers.IntelPmcSpt` to
  `Drivers.IntelPmcNvl` (every `pmc_bit_map`, map list, `pmc_reg_map`,
  `pmc_info` list, LPM register index and `pmc_dev_info`, with each
  generation's D3 fixup devices read from its `*_d3_fixup`) and
  `Drivers.IntelPmcModels` (`intel_pmc_core_ids` with the models'
  family and number). No name, bit or offset is typed by hand: 3,540
  IP block, signal and LTR names, the same count as the C files'.
  Run it again when the reference moves and compare.
- **The logic** (`Drivers.IntelPmcCore`, plain Pascal over register
  access the caller gives): the SLP_S0 residency with
  `pmc_core_adjust_slp_s0_step` (Alder Lake's PCH has no SLP_S0
  counter: its LPM counter's 30.5 us tick), LTR decoding
  (`convert_ltr_scale`), `pmc_core_send_ltr_ignore` by `ltr_show`
  index over several PMCs, ignoring all LTRs around suspend but the
  ME's, the low power modes (`LPM_EN` in `LPM_PRI`'s order when it
  verifies, `LPM_DEFAULT_PRI` when not), `set_etr3`, and suspend and
  resume as `pmc_core_suspend` and `pmc_core_resume_common`: the
  package C-state MSRs and the SLP_S0 counter saved and compared, and
  with `pmc.warn_on_s0ix_failures=1` the reference's report (the
  deepest package C-state not reached, with each counter; or
  `SLP_S0_DBG` and the `LPM_STATUS` registers).
- **The machine's side** (`Drivers.IntelPmc`, module `intel-pmc-core`,
  class system): an Intel processor of `intel_pmc_core_ids`, and the
  ACPI device INT33A1, or none on `pltdrv.c`'s models outside a
  hypervisor. INT33A1's `_CID` is PNP0D80, the LPS0 device acpi-lps0
  drives, so this driver does not bind it: it reads its `_DSM` (Tiger
  Lake's substate requirements) and `_DSD`
  (`intel-cec-pson-switching-enabled-in-s0`) only. The primary PMC's
  PWRMBASE comes from the SSRAM device on Meteor Lake and later (with
  the IOE's and PCH's behind it; Nova Lake's by ACPI), else from the
  LPIT's SLP_S0 residency counter less the map's offset
  (`lpit_read_residency_count_address`), else 0xFE000000. Then the
  generation's init (Coffee Lake's Cannon Point map when there is no
  SPT PMC, Tiger Lake's `_DSM` requirements, the D3 fixups: an Intel
  device without a driver is put in D3hot through its PM capability),
  the read lock bit, the HP Elite x2 1013 G3's crystal quirk (DMI),
  `tsc_khz` measured over 20 ms for `package_cstate_show`.
- **Suspend to idle.** The PMC is a low-power idle device
  (`Power.PlatformProviders`, which now keeps up to four, AMD's and
  Intel's registered together, called through one table, the first
  known report given). Going in: Cannon Lake's suspend (C1 auto
  demotion off on each processor through `Power.EveryProcessor`, the
  GbE's LTR ignored), every LTR ignored, the counters saved. Coming
  out: the generation's D3 fixups again, the C1 auto demotion and the
  LTRs restored, and `[pmc] S0ix reached: SLP_S0 residency N us of M
  ms`, or `S0ix NOT reached`; suspend to idle's report takes the
  residency (`pm_report_hw_sleep_time`).
- **Views** (`/dev/pmc_core`): `slp_s0_residency_usec`,
  `pch_ip_power_gating_status`, `ltr_ignore`, `ltr_restore`
  (write-only), `ltr_show`, `s0ix_blocker`, `package_cstate_show`,
  `pll_status`, `mphy_core_lanes_power_gating_status` (the XRAM
  messages, "Access denied" under PMC_READ_DISABLE),
  `slp_s0_debug_status`, `slp_s0_dbg_latch`, `substate_residencies`,
  `substate_status_registers`, `substate_live_status_registers`,
  `lpm_latch_mode`, `substate_requirements` (`_DSM` maps, or the
  blocker table's form), `pson_residency_usec`, and the sysfs
  attribute `etr3`; each only where `pmc_core_dbgfs_register` makes it.
- **Comparison after.** Checked against `core.c` line by line: the
  views' formats and their conditions, `ltr_ignore_all`'s ME exception,
  the index arithmetic over PMCs (`ltr_ignore_max + 2` and one),
  `pmc_core_lpm_display`'s 32-bit cap, the resume report using the
  primary's offset and maps for every PMC (as the reference does), the
  32-bit hardware sleep time. Two differences, both decided: Tiger
  Lake's `substate_requirements` shows the `_DSM`'s requirements (in
  7.3.7 `tgl_l_pmc_dev` has no `sub_req_show`, so the file it makes
  has no-op operations and reads empty); and the S3 path is not
  hooked (the PMC is told only around suspend to idle, where Linux's
  late suspend runs for both).
- **Left:** what needs Intel's PMT telemetry (`intel_vsec`,
  `pmt_telem_*`): the Meteor Lake and later substate requirements (the
  LPM and blocker tables), `die_c6_us_show`, `pkgc_ltr_blocker_show`,
  `pkgc_blocker_residency_show`. There is no PMT driver here; the
  views that need it are not made.
- **Tests:** `make platform-drivers-test` (the PMC part: 105 checks:
  the tables against the reference's values, the counters, LTRs, the
  modes, every view's text against Linux's format, the writes, suspend
  and resume with both failure reports, the LPIT).
- **On the MSI** (Alder Lake-HX, `adl_pmc_dev`): `cat /dev/pmc_core`
  after a suspend to idle; `ltr_show` names what keeps the package
  out of PC10, `substate_residencies` says whether S0i2.0 or S0i3.0
  was reached. The boot log's `[pmc] Intel PMC core (...)` line names
  the base and the substates.

## AMD PMF

Linux 7.3.7's `drivers/platform/x86/amd/pmf/`: `core.c`, `acpi.c`,
`sps.c`, `auto-mode.c`, `cnqf.c`, `metrics.c`, `pmf.h`; `spc.c` and
`tee-if.c` read for what Smart PC does before the TEE.

- **The platform profile class** (`Power.PlatformProfiles`, Linux's
  `platform_profile.c`): handlers register the profiles they offer; the
  machine's one profile is the power profile (`CallSetPowerProfile`),
  whose three values are Linux's `low-power`, `balanced` and
  `performance`. A choice goes to every handler that offers it; a
  handler registered while the profile is not balanced gets it at once
  (a module loaded later, a restarted driver), and all get it again
  after a resume. No ABI change: the power settings already set the
  power profile. `Io.PowerSupplies` got `RemovePowerSupplyListener`
  (a module's stop) and calls its listeners outside its lock from a
  copy.
- **The logic** (`Drivers.AmdPmfCore`): the mailbox as
  `amd_pmf_send_cmd` drives it (the response polled 50 us up to 20000
  times, cleared, the argument and message written, the answer's
  codes: busy -16, unknown -22, the rest -5; a get waits 2 ms for the
  data; the V2 mailbox of 1Ah M80h with its two more arguments), the
  APMF and APTS buffers with the reference's size checks, the static
  slider (V1: the firmware's table per power source and mode, seven
  limits; V2: the state index per source and mode, then the APTS
  state's five), the OS slider's event to the EC, auto mode (the moving
  average of three samples, the four transitions in priority order, the
  power thresholds as floor less delta, CQL's on-lap target) and CnQF
  (the six transitions per source, averaged over each time constant,
  run only under the balanced profile), the SBIOS requests' AMT and CQL
  bits, the power source notifier's rule, the metrics table (the
  socket power from `smu_pmf_metrics`' APU and dGPU power), the
  heartbeats.
- **The machine's side** (`Drivers.AmdPmf`, module `amd-pmf`): the ACPI
  ids of `amd_pmf_acpi_ids` (AMDI0100 only with `amd_pmf.force_load`),
  the root complex 00:00.0's device id in `pmf_pci_ids`, the PMF base
  from SMN 0x13B102E8 and 0x13B102EC through the root's index and data
  registers, the mailbox at base + 0x10000. APMF's verify interface and
  system parameters (their failure leaves the features off, as in the
  reference), the static slider when function 9 or 8 is offered, then
  Smart PC's first steps, then auto mode (function 5) or CnQF (11, 12).
  One worker thread runs the metrics loop
  (`amd_pmf.metrics_table_loop_ms`, first after three rounds), the V1
  heartbeat and the power source changes; the firmware's Notify runs
  the SBIOS request handler on the ACPI notify thread. The metrics
  table is a physical page the SMU writes (`virt_to_phys` of a
  kzalloc in the reference); it is kept after a stop, as the SMU may
  still write it.
- **Smart PC is left out**: its policy runs in AMD's trusted
  application inside the PSP's TEE (`amdtee`, the PSP's TEE ring in
  `drivers/crypto/ccp`), which this system does not have. What the
  reference does before the TEE is done (the policy's memory resource,
  the metrics buffer's address to the SMU, the policy checked) and
  logged; without the TEE Linux goes on to auto mode or CnQF, as here.
  Also left: the util interface (`/dev/amdpmf_interface`, its ioctl)
  and the 1Ah M80h NPU metrics it serves (the M80h table's address and
  size are read and checked at probe, as the reference does).
- **Views** (`/dev/amd_pmf`): `current_power_limits` (debugfs, APMF
  V1: `spl:N fppt:N sppt:N sppt_apu_only:N stt_min:N stt[APU]:N
  stt[HS2]: N`, read from the SMU) and `cnqf_enable` (the device's
  sysfs attribute: `on` or `off`; `echo "cnqf_enable 0" > /dev/amd_pmf`).
- **Comparison after.** Against `core.c`, `acpi.c`, `sps.c`,
  `auto-mode.c`, `cnqf.c`, `metrics.c`: the command order of each
  limit set, the Q8.8 temperatures, the source-and-mode table index
  (`prop[idx]` filled source-major), the OS slider's bits per source,
  `amd_pmf_hidden_choices` (quiet and balanced-performance accepted,
  mapped to power saver and performance), the unsigned comparison of
  the average with the thresholds, CnQF's full set of limits sent every
  sample under balanced, the power source rule (nothing while auto
  mode or CnQF holds balanced), the buffer checks (APTS has no
  two-byte check). Found and fixed in the pass: the Smart PC policy
  check is "any byte not 0xFF" (`amd_pmf_pb_valid`), not the cookie.
  Differences, decided: the power source listener runs on notable
  supply changes (online, status, capacity steps) rather than on every
  property change; `current_power_limits`' skin temperatures are the
  low bytes of the SMU's 32-bit answers, which is what the reference's
  `u8` fields keep.
- **Tests:** `make platform-drivers-test` (the PMF part: 128 checks:
  the buffers' packed sizes against `pmf.h`, the mailbox's sequence
  and every answer, the timeout's length, the interface, the static
  slider V1 and V2 per profile and source, the OS slider's event, auto
  mode's moving average, thresholds and transitions with AMT and CQL
  events, CnQF's priorities and the balanced rule, `cnqf_enable`
  writes, the heartbeats).
- **On the Framework 16** (Phoenix, root 0x14E8): the boot log's
  `[amd-pmf] registered PMF device successfully (root 0x14e8, APMF
  VN, functions 0x..., ...)` line says what the firmware offers; with
  the static slider, choosing power saver or performance in the power
  settings changes the limits (`cat /dev/amd_pmf` shows them on V1).

## AMD sensor fusion hub

Linux 7.3.7's `drivers/hid/amd-sfh-hid/`: `amd_sfh_pcie.c`,
`amd_sfh_client.c`, `amd_sfh_hid.c`, `hid_descriptor/amd_sfh_hid_desc.c`
and `amd_sfh_hid_report_desc.h`, `sfh1_1/amd_sfh_init.c`,
`amd_sfh_interface.c`, `amd_sfh_desc.c`.

- **What it makes**: module `amd-sfh` (PCI 1022:15E4, the MP2 with its
  V1 and V2 interfaces, and 1022:164A, SFH 1.1 on Phoenix and later,
  the Framework 16's) makes one HID device per sensor the firmware
  reports and turns on, as Linux does: a function sub-node
  `hid.sensor-hub` (bus 0x20, 1022:0001, "hid-amdsfh 1022:0001 ALS")
  with the sensor's report descriptor. The HID sensor hub
  (`Drivers.HidSensorHub` in kernel mode, the `hid-sensor-hub` package
  in user mode) drives it as it drives an I2C hub's: the light sensor
  into the sensors class and `Io.AmbientLight`, the accelerometer as
  IIO. The gyroscope, magnetometer and presence sensor get their
  devices too (the hub has no consumer for them yet, as before).
- **The descriptors** are written from the header by
  `scripts/amd-sfh-descriptors.py` (`Drivers.AmdSfhDescriptors`: 345,
  345, 414, 364 and 245 bytes, report ids 1 to 5).
- **The logic** (`Drivers.AmdSfhCore`, no hardware): the command words
  of each generation (V1's command, sensor and period with its
  parameter word; V2's with the interrupt-disable bit, length 16 and
  the light sensor's C2P register memory type; 1.1's sensor, command
  and sub-command value), the responses each waits for, the sensor
  lists (the MP2's from its active control status or
  `amd_sfh.sensor_mask`; 1.1's from its base information),
  `amd_sfh_float_to_int`, the feature and input reports packed as
  `amd_sfh_hid_desc.h` lays them out, and the readings (the MP2's
  integers over 1000 from its DMA buffer, V2's light from C2P_MSG5;
  1.1's floats from its memory: accelerometer and magnetometer over
  100, gyroscope over 1000, the color values only with the light
  sensor's feature bit 1).
- **The machine's side** (`Drivers.AmdSfh`): BAR 2 (128 KiB at least),
  the Chromebook check, the HP ProBook x360 435 G7's interrupts and
  the two HP ENVY sensor masks; on family 1Ah SFH 1.1's other register
  window. A worker thread starts the firmware (1.1: its memory's base
  from C2P_MSG22, five seconds' wait, the base information checked,
  SRA started, each other sensor stopped and started, the presence
  sensor left off) and then gives each enabled sensor's input report
  every 200 ms; GET_REPORT is answered at once, SET_REPORT taken. Stop
  turns the enabled sensors off and then all; suspend and resume do
  what the reference's do (1.1 leaves the presence sensor alone).
  `/dev/amd_sfh`'s view `hpd` (1.1) is the sysfs attribute: `enabled`
  or `disabled`, written with a boolean.
- **The hub's consumers**: the light sensor's readings are now taken
  whatever the input's sensor state says, as Linux's
  `als_capture_sample` takes them and as the accelerometer's already
  were. AMD sends Ready as 2 with the states counted from 0, which reads
  as "not available" (hid-sensor-hub 1.1.1).
- **Left out, decided**: the interrupt (its handler only clears two
  registers; the worker clears them every round and INTx stays off),
  the tablet mode switch device (`sfh1_1/amd_sfh_init.c`'s auxiliary
  device; the convertible's switch comes from the PMF or the EC here),
  `amd_get_sfh_info` (the PMF's Smart PC inputs, which have no
  consumer without the TEE). Report ids start at the descriptor's id
  rather than 0 before the first GET_REPORT (the reference's
  `report_id[i]` starts at 0, so its first reports go out unnumbered).
- **Comparison after.** Against every file above: the bitfield
  packing of the three command unions and the parameter word (checked
  against the reference's unions compiled on the host), the
  `amd_mp2_get_sensor_num` order (op before light, light before
  presence), the V2 stop's zeroed DMA address, the 1.1 response match
  (response 0, command and sensor id fields), `hpd_status`' two
  layouts (MP2: bits 24..27; 1.1: bits 24..25), the light sensor's
  unit exponent of -1 (Linux's scale is 0.1 as well, so a reading of
  351 is 35.1 lux in both), the suspend's and resume's presence rule
  per generation. Found and fixed in the pass: the `hpd` view refused
  when there is no presence sensor (the reference has no attribute
  then).
- **Tests:** `make platform-drivers-test` (the SFH part: 101 checks:
  the command words, the responses, the sensor lists with the mask
  override, `amd_sfh_float_to_int` on values taken from the reference
  compiled on the host, every report's size and bytes, the readings of
  each generation, and the five descriptors read by the sensor hub's
  own parser with the light and accelerometer reports decoded through
  it).
- **On the Framework 16**: the boot log's `[amd-sfh] SFH 1.1,
  firmware 0x...: ALS (on) ...` line lists the sensors; the light
  sensor's readings then reach the sensors class (`[light] N lux` in
  kernel mode).
