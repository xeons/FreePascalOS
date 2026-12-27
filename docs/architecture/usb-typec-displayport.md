# USB-C DisplayPort (alternate mode)

<!-- summary: DisplayPort over USB-C: the Type-C alternate mode bus, the DisplayPort alternate mode driver, UCSI's alternate modes and DP emulation, the out-of-band hotplug registry, Intel's Type-C ports (intel_tc.c) and AMD DCN 3.1's USB-C paths; what each target laptop does, the tests, what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). MST, which often runs over
the same cable, is in [displayport-mst.md](displayport-mst.md).

A USB-C port carries DisplayPort by entering the *DisplayPort alternate
mode* (VESA DisplayPort Alt Mode, SVID FF01h). The port's PD controller
and the partner exchange structured vendor defined messages (SVDMs):
Discover Identity, Discover SVIDs, Discover Modes, Enter Mode, then the
DisplayPort ones, Status Update and Configure. After Configure, the
mux routes two or four of the cable's high-speed lanes to the GPU's PHY,
and HPD arrives in Attention messages. Then the GPU driver reads DPCD
and trains the link as on any DP connector.

On a PC, who does this depends on the machine. Either the firmware
(the EC or the PD controller) does all of it and only reports to the
OS over UCSI, or the OS runs the exchange itself (a TCPM port, or UCSI
with `ALT_MODE_OVERRIDE`).

Everything here follows Linux 7.3.7. The files, read for their
behaviour (GPL-2.0-only), are:

- `drivers/usb/typec/bus.c`, `class.c` (modes), `mux.c`, `retimer.c`
- `drivers/usb/typec/altmodes/displayport.c`
- `drivers/usb/typec/ucsi/ucsi.c` (alternate modes), `ucsi/displayport.c`
- `drivers/gpu/drm/drm_connector.c`'s `drm_connector_oob_hotplug_event`
- `drivers/gpu/drm/i915/display/intel_tc.c`

The AMD files, DC's `dcn31_dio_link_encoder.c`, `bios_parser2.c` and
`dmub_cmd.h`, are MIT and translated.

## The pieces

- **`Io.UsbPdVdo`**: the PD 3.x VDO layouts. These are the SVDM header
  (`VDO(svid, 1, ver, cmd) | OPOS | CMDT`), the ID header and product
  VDOs, and the DisplayPort mode VDO with its receptacle/plug pin
  assignments and its Status and Configure VDOs. The commands are
  Enter 4, Exit 5, Attention 6, Status Update 10h and Configure 11h.
- **`Io.TypecAltModes`**, the alternate mode bus (`bus.c`).
  - A port's, a partner's and a plug's modes are registered by SVID
    and mode index; a driver binds to a partner mode by SVID.
  - `typec_altmode_enter` and `_exit` go through the port's operations.
  - The mux goes to the USB safe state first, then to the mode's
    state, and back to USB on exit. The mux state is
    `TYPEC_STATE_MODAL + index`.
  - The retimer is notified with the same state, and `typec_altmode_
    attention` passes VDOs to the bound driver.
  - Mux and retimer providers register against a port, as
    `typec_mux_register` and `typec_retimer_register` do.
- **`Io.TypecDisplayPort`**, the DisplayPort alternate mode driver
  (`altmodes/displayport.c`).
  - The states and the work item are Linux's: Enter, Status Update,
    then Configure with the pin assignment chosen.
  - The pin choice: with multi-function preferred, D and then B are
    taken if both sides have them. Otherwise C, E and A are taken in
    that order, with `get_count_order` on the mask.
  - DFP_D/UFP_D come from the port's and the partner's capabilities,
    with the receptacle bit choosing which pin field is read.
  - Attention is handled: HPD state, IRQ_HPD, exit and USB
    configuration requests, and a configuration change.
  - HPD goes to the GPU through `TypecDisplayPortHotplugSink`, by the
    connector's firmware node, like `drm_connector_oob_hotplug_event`.
- **`Io.UcsiAltModes`**: UCSI's alternate modes (`ucsi.c` and
  `ucsi/displayport.c`).
  - GET_ALTERNATE_MODES is read for the connector (recipient 0) and
    for the SOP partner (1), two modes per command.
  - GET_CURRENT_CAM says which partner mode is active.
  - With `ALT_MODE_OVERRIDE` (feature bit 3), SET_NEW_CAM enters and
    exits a mode. Without it, the firmware's choice stands and the OS
    only reflects it.
  - The DisplayPort emulation is Linux's `ucsi_displayport`:
    - Enter and Exit: GET_CURRENT_CAM first, and if a CAM is already
      active, nothing more is done.
    - SET_NEW_CAM with the pin assignment.
    - Status Update and Configure answered locally.
    - The port's VDO gets RECEPTACLE and pins C, D and E.
- **`Drivers.UcsiAcpi`** registers each connector's port modes when the
  connector is registered, and removes them when it stops. On each
  connector change it re-reads the partner's modes:
  - on disconnect, it unregisters them;
  - on connect or when the CAM changes, it runs `UcsiCheckAltModes`;
  - it then runs the port work before publishing the status.

  A connector's firmware node is its ACPI child under the USBC000
  device, as `ucsi_find_fwnode` without a `reg` property: the
  connector number's child device, in the namespace's order.
- **`Graphics.ConnectorHotplug`**, the out-of-band hotplug registry.
  - A display driver registers a connector with its firmware node and
    a handler.
  - `ReportConnectorHotplug(Node, Connected)` calls the handler under
    the registry's mutex, outside any interrupt.
  - As in Linux, only a connector whose firmware node matches gets
    the event.

## Intel: the Type-C ports

`Drivers.IntelTypecPorts` is `intel_tc.c` for display 11 to 13 (ICL,
TGL, ADL-P/N and RPL-P/U). It works over a small access record (read,
write, power get and put, delay), so `make intel-gpu-test` runs it
against a model FIA.

- **Modes**: disconnected, TBT-alt, DP-alt, legacy.
- **The FIA registers.**
  - The bases are 163000h, 16E000h and 16F000h.
  - With the modular FIA, a port uses FIA `tc / 2` at index `tc % 2`.
  - The registers are DFLEXDPSP (+8A0h: live status, TBT, DP-alt),
    DFLEXDPPMS (+890h: PHY ready), DFLEXDPCSSS (+894h: ownership),
    DFLEXPA1 (+880h: the pin assignment) and DFLEXDPMLE1 (+8C0h: the
    lane enables).
- **ADL-P** reads instead:
  - TCSS_DDI_STATUS (161500h + 4 x tc; bit 2 is ready);
  - ownership from DDI_BUF_CTL bit 6;
  - the HPD live state from GEN11_DE_HPD_ISR (44470h) and SDEISR
    (C4000h).
- **Port numbering**: ICL's TC1 is port C; display 12 and later's TC1
  is port D. TGL has six TC ports; ADL-P/N and RPL-P/U have four.
- **Legacy ports**: a port is legacy when the VBT gives it neither
  Type-C USB nor TBT, or when it is HDMI-only.
- **The flows** are Linux's:
  - init;
  - the readout of the mode the firmware left;
  - sanitize;
  - connect: the default mode, or a fallback when the PHY is not ready
    or ownership cannot be taken;
  - disconnect;
  - lock, and get and put link references;
  - the delayed idle disconnect;
  - `link_needs_reset`;
  - FIA lane count programming (DFLEXDPMLE1 from the pin assignment
    and the lane reversal);
  - `max_lane_count` from DFLEXPA1.
- **TC-cold**: ICL takes AUX for a legacy port and TC_COLD_OFF
  otherwise; TGL always takes TC_COLD_OFF; ADL-P takes AUX unless the
  port is in TBT mode.
- **At bring-up**, `Drivers.IntelTypecPortSetup` reads every Type-C
  output of the VBT. It reads all the registers first, then logs them
  in one message:

  `[intel] Type-C ports as the firmware left them`

  The message has one line per port: its mode, whether it is
  connected, the live status and the pin assignment.

## Intel: Type-C in the modeset and hotplug

Two units take the Type-C ports from the readout into the driver.

`Drivers.IntelTypecLinks` holds the pure steps, checked against model
registers in `make intel-gpu-test` (`TypecLinkTests`):

- **The encoder hooks** of `intel_ddi.c`, in Linux's order, over a
  callback record for the steps around them:
  - `pre_pll_enable`: the link reference (`intel_tc_port_get_link`
    with the lane count), the active DPLL, the main link AUX domain
    (TBT AUX in TBT-alt, the legacy AUX otherwise), and the FIA lane
    count unless the port is in TBT-alt;
  - `tgl_ddi_pre_enable_dp`: the DDI IO domain unless TBT-alt, and
    `icl_program_mg_dp_mode` between the clock enable and the
    transcoder clock;
  - `post_disable_dp` and `post_pll_disable`: the IO domain, then the
    AUX domain, then the link reference, given back.
  - An MST stream calls the primary's `pre_pll_enable` only for the
    first stream and its `post_pll_disable` only for the last.
- **The Dekel PHY**: the address is 168000h + 1000h x tc plus the
  offset's low 12 bits; HIP_INDEX_REG0/1 (1010A0h, 1010A4h) select the
  bank. `icl_program_mg_dp_mode` writes DKL_DP_MODE's X1 and X2 bits
  from the pin assignment, lane reversal and lane count, and on
  display 13 reads the register back and writes it again
  (WA_14018221282). ICL's MG_DP_MODE registers are covered too.
- **HPD**: GEN11_DE_HPD's TC bits (16 + tc) and TBT bits (tc), the
  long and short pulses in TC_HOTPLUG_CTL (44038h) and TBT_HOTPLUG_CTL
  (44030h), and the PCH's TC bits (24 + tc) with SHOTPLUG_CTL_TC
  (C4034h). The setup values are `gen11_hpd_irq_setup` and
  `icp_hpd_irq_setup`'s TC half, with SHPD_FILTER_CNT at F8h (250 us).
- **`intel_dp_oob_hotplug_event`**: an event raises the pin only when
  the state changed.
- **`intel_ddi_hotplug`'s Type-C rules**:
  - an unchanged detection is retried up to five times, a second
    apart, unless the port runs MST;
  - when a DP-alt sink leaves a lit link, the link reset runs two
    seconds later, and only if the link still needs it.

`Drivers.IntelTypecDisplay` is the kernel side (display 12 and 13 with
`intel.modeset=on`; Gen9 LP keeps its own hotplug):

- **At bring-up** every Type-C output of the VBT gets its TC port. The
  AUX wells (ICL_PWR_WELL_CTL_AUX2: TC1 index 3, TBT1 index 9) serve as
  the TC-cold and AUX power. Each port is sanitized against the pipe
  the firmware lit on it, and logged with its mode after sanitize.
- **Connectors**: each dark Type-C port gets a DisplayPort connector,
  and each port gets a DP MST encoder with two connectors for MST
  streams. All start disconnected. Programs see them through the KMS
  device; a connector that becomes connected reaches the display
  emulation through `ChangeEmulatedConnector`.
- **The interrupt** takes GEN11_DE_HPD_IIR and SDEIIR and decodes the
  TC pins into atomic bit sets. The deferred call wakes the
  `IntelTypec` thread.
- **The thread** runs `intel_dp_detect` for each port it was woken for,
  under the TC lock:
  - live status, then the DPCD over AUX, then MSTM_CAP;
  - an MST sink gets the topology manager turned on and probed, and its
    output ports become connectors (`Graphics.DpMstConnectors`) bound
    to free MST connectors, each with its EDID over REMOTE_I2C_READ;
  - an SST sink gets its EDID (block 0); the SST connector reads
    disconnected while the port runs MST, as on Linux;
  - a short pulse on an MST port is the manager's ESI (with a probe
    when one is wanted);
  - the retries, the link reset and the idle disconnect (one second
    after the last unlock) run as timed work in the same thread.
- **Out-of-band hotplug**: the GPU's ACPI child devices are paired
  with the VBT's outputs as `intel_acpi_assign_connector_fwnodes`
  pairs them, and the Type-C ports' children are registered with
  `Graphics.ConnectorHotplug`.
- **Suspend and resume**: the MST managers are suspended and the TC
  ports' works flushed (`intel_dp_mst_suspend`, `intel_tc_port_suspend`).
  On resume each manager is resumed, and a hub that is gone turns MST
  off on its port. Every port is then detected again.
- **Lighting**: the Gen12 driver changes modes only on pipes the
  firmware lit. It has no DDI enable yet for a dark port (the Dekel
  PHY's PLL and signal levels, link training at a new rate). The
  atomic check therefore refuses a CRTC on a Type-C or MST connector
  and logs why. The hooks above are what that enable will call.

## AMD: DCN 3.1's USB-C paths

`AmdGpu.UsbcDpAlt` (pure) and `AmdGpu.UsbcPorts`, from
`dcn31_dio_link_encoder.c`.

- **USB-C paths.** A path is USB-C (`DP_IS_USB_C`) when its encoder's
  `ATOM_ENCODER_CAP_RECORD` has `ATOM_ENCODER_CAP_RECORD_USB_C_TYPE`
  (100h). This is record type 20 in the encoder's records of an object
  table v1.4 (`AmdGpu.DisplayObjects`). v1.5 has no such record, as in
  Linux's `bios_parser_get_encoder_cap_info`.
- **Alternate mode** (`dcn31_link_encoder_is_in_alt_mode`):
  - The driver asks DMCUB with `DMUB_CMD__VBIOS` (128), sub-type
    `TRANSMITTER_QUERY_DP_ALT` (26).
  - The payload is 4 bytes: phy_id (UNIPHY A = 0) and three reply
    bytes, is_usb, is_dp_alt_disable and is_dp4.
  - `SendAmdDmcubCommandWithReply` reads the reply back from the
    ring's slot once DMCUB has taken it (`dmub_rb_get_return_data`).
  - The path is in alternate mode when is_dp_alt_disable is 0.
- **Lane cap** (`dcn31_link_encoder_get_max_link_cap`): two lanes when
  the path is in alternate mode, is_usb is set and is_dp4 is not.
- **Query or registers** (`has_query_dp_alt`): the query is used from
  DCN 3.1.5 on, or when the DMCUB firmware is not 4.0.0 to 4.0.10.
  Otherwise the driver reads `RDPCSTX_PHY_CNTL6` (DPALT_DISABLE is bit
  17, DPALT_DP4 is bit 16). DCN 3.1.4's link register list does not
  map that register, so Phoenix always uses the query.
  - The firmware's DMCUB runs here; the driver loads none, so the file
    header's version is unknown.
  - A DMCUB that does not answer leaves the path not in alternate mode.
- **At bring-up**, the display audio stage reads the display paths and
  logs each USB-C path, all queries made first:

  `[amdgpu] USB-C display paths`, then
  `UNIPHY C: DP alt mode, 2 lanes at most`

- amdgpu does not implement `oob_hotplug_event`. HPD reaches DC over
  the HPD pin as on a DP connector.

## What each target does

The answers come from what Linux does on each machine.

- **Framework Laptop 16 (Phoenix).**
  - The EC's PD stack enters DP alternate mode itself. The OS sees it
    through UCSI over ACPI (PNP0CA0); the laptop has no GOOG0014 node,
    so cros_ec_typec does not bind, on Linux or here.
  - `ALT_MODE_OVERRIDE` decides whether SET_NEW_CAM is used. The OS
    reflects the partner's modes, the active CAM and the DP state into
    the Type-C class.
  - HPD reaches amdgpu over the hardware HPD wire, as on Linux.
  - The display side is DCN 3.1.4's USB-C path above: alternate mode
    and the lane count from DMCUB.
- **MSI Raider GE76 12UE (Alder Lake-P).**
  - `\_SB.UBTC` has `_STA` 0, so no UCSI binds, as on Linux.
  - The Intel PMC mux (`intel_pmc_mux.c`) has no consumer without a
    UCSI or TCPM port, so it is not built. The PD controller and the
    firmware set the mux.
  - The display reads the state from the FIA and TCSS live status
    (`intel_tc.c`), which is what this driver does.
- **Other UCSI laptops** (the Asus and Acer machines): the same UCSI
  path. Out-of-band HPD to i915 needs the connector's firmware node to
  match the GPU's connector node, which x86 firmware rarely provides.

## Tests

- `make typec-dp-test` (96 checks):
  - VDO encodings against Linux's macros;
  - the bus's enter and exit with the mux and retimer states;
  - the DP driver's state machine: Enter, Status Update, Configure,
    Attention with HPD and IRQ_HPD, and exit;
  - the pin choice for every capability pair `displayport.c`
    distinguishes;
  - UCSI's GET_ALTERNATE_MODES decoding;
  - the DP emulation with and without an active CAM;
  - HPD reaching the hotplug sink with the connector's firmware node.
- `make intel-gpu-test` (1490 checks), `TypecPortTests` and
  `TypecLinkTests`:
  - the FIA addressing;
  - live status on ICL, TGL and ADL-P;
  - the mode readout tables;
  - connect with the fallback, and disconnect;
  - lane counts from DFLEXPA1;
  - DFLEXDPMLE1 with and without lane reversal;
  - the TC-cold domain per platform, and link references;
  - the DKL addresses and DP mode bits, the SST enable and disable
    order, the TBT-alt skips, MST's first and last stream;
  - HPD decoding and setup values, the out-of-band event, the retries,
    the link reset and the idle disconnect.
- `make amdgpu-logic-test` (1180 checks), `UsbcTests`:
  - the encoder caps record in v1.4 and its absence in v1.5;
  - the query's bytes and its reply;
  - alternate mode and the lane cap;
  - `has_query_dp_alt`'s versions;
  - the RDPCS bits.

## Left

- Intel:
  - display 12/13's DDI enable for a dark port: the Dekel PHY's PLL
    (the TC PLL) and signal levels, and link training at a new rate.
    Until it exists, a USB-C monitor is detected and listed but not lit
    unless the firmware lit it;
  - the SST short pulse runs a full detection instead of
    `intel_dp_short_pulse`'s link check;
  - the SST EDID is block 0 only (no CTA extension modes);
  - the combo PHY ports' HPD on display 12/13 (only the TC pins are
    taken).
- AMD: alternate mode and the lane cap are logged but not yet used by
  DC's link setup, since the AMD driver does not yet train links
  itself.
- The Intel PMC mux and cros_ec_typec's DP and mux paths: neither is
  needed on the target laptops.
- TCPM ports (where the OS runs PD itself) have no provider here yet.
  The alternate mode bus and the DP driver do not depend on one.
