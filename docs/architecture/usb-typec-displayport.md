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
- `make intel-gpu-test` (1358 checks), `TypecPortTests`:
  - the FIA addressing;
  - live status on ICL, TGL and ADL-P;
  - the mode readout tables;
  - connect with the fallback, and disconnect;
  - lane counts from DFLEXPA1;
  - DFLEXDPMLE1 with and without lane reversal;
  - the TC-cold domain per platform, and link references.
- `make amdgpu-logic-test` (1180 checks), `UsbcTests`:
  - the encoder caps record in v1.4 and its absence in v1.5;
  - the query's bytes and its reply;
  - alternate mode and the lane cap;
  - `has_query_dp_alt`'s versions;
  - the RDPCS bits.

## Left

- Intel:
  - the TC lock and link references are not yet called from the DDI
    enable and disable sequences;
  - the FIA lane count is not yet set at modeset;
  - the i915 `oob_hotplug_event` handler is not written; the HPD and
    modeset path for Type-C connectors comes with it.
- AMD: alternate mode and the lane cap are logged but not yet used by
  DC's link setup, since the AMD driver does not yet train links
  itself.
- The Intel PMC mux and cros_ec_typec's DP and mux paths: neither is
  needed on the target laptops.
- TCPM ports (where the OS runs PD itself) have no provider here yet.
  The alternate mode bus and the DP driver do not depend on one.
