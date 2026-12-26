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
  demotion off on each processor through `Kernel.EachProcessor`, the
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
