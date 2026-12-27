# DisplayPort MST

<!-- summary: DisplayPort multi-stream transport: the sideband messages (CRCs, headers, every request and reply, chunking), PBN and time slots, the topology manager (probe, ESI, up requests, remote DPCD and EDID, the payload table and ACT), Intel's MST stream steps (intel_dp_mst.c), the tests, what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). DisplayPort over USB-C, the
usual way an MST hub or a dock is attached, is in
[usb-typec-displayport.md](usb-typec-displayport.md).

With MST, one DisplayPort link carries several streams. A branch device
(a hub, a dock or a daisy-chained monitor) splits them to its output
ports. The source learns the topology through *sideband messages*,
which it writes to the branch's DPCD (DOWN_REQ at 1000h) and reads back
(DOWN_REP at 1400h; the branch's own requests arrive at UP_REQ, 1600h).

Each stream is given time slots in the link's 64-slot MTP. The first
branch learns them from the source's *payload table* (DPCD 1C0h), and
every branch on the path learns them from an ALLOCATE_PAYLOAD message.
An ACT (allocation change trigger) makes the new table take effect.

The code is a translation of Linux 7.3.7's
`drivers/gpu/drm/display/drm_dp_mst_topology.c` and `drm_dp_helper.c`'s
`drm_dp_bw_overhead`, both MIT. Intel's stream steps come from
`intel_dp_mst.c` and `intel_ddi.c`, read for their behaviour.

## The messages: `Graphics.DpMstMessages`

Everything in this unit is pure.

- **CRCs.**
  - The header CRC is 4 bits (polynomial 13h) over the header's
    nibbles.
  - The data CRC is 8 bits (polynomial D5h; Linux writes it as 1D5h)
    over the body.
  - Both are bit for bit `drm_dp_msg_header_crc4` and
    `drm_dp_msg_data_crc4`.
- **Headers.** The header holds lct, lcr, the RAD nibbles, broadcast,
  path_msg, msg_len, SOMT, EOMT and seqno, and is 3 + lct/2 bytes long.
  - Broadcast messages (CONNECTION_STATUS_NOTIFY,
    RESOURCE_STATUS_NOTIFY and CLEAR_PAYLOAD_ID_TABLE) use lct 1, lcr
    6, as Linux does.
- **Requests.** Every request `drm_dp_encode_sideband_req` knows is
  encoded and decoded back:
  - GET_MSG_TRANSACTION_VERSION, LINK_ADDRESS, CONNECTION_STATUS_NOTIFY
    and ENUM_PATH_RESOURCES;
  - ALLOCATE_PAYLOAD (with SDP stream sinks), QUERY_PAYLOAD and
    RESOURCE_STATUS_NOTIFY;
  - REMOTE_DPCD_READ and REMOTE_DPCD_WRITE;
  - REMOTE_I2C_READ (up to 4 transactions) and REMOTE_I2C_WRITE;
  - POWER_UP_PHY, POWER_DOWN_PHY and CLEAR_PAYLOAD_ID_TABLE;
  - QUERY_STREAM_ENCRYPTION_STATUS.
- **Replies and up requests.** The reply parsers are Linux's, with the
  same length checks (`drm_dp_sideband_parse_reply`). The up request
  parser handles CONNECTION_STATUS_NOTIFY and RESOURCE_STATUS_NOTIFY.
  The up reply (the ACK) is encoded too.
- **Chunks.**
  - A message is sent in chunks of at most 48 bytes, so a chunk's body
    holds 47 bytes minus the header (`NextDpSidebandChunk`).
  - Each chunk carries its own CRC, with SOMT on the first and EOMT on
    the last.
  - The receiver checks each chunk's header, takes the header from the
    first chunk and appends the bodies until EOMT, as
    `drm_dp_sideband_msg_set_header` and `_append` do.
- **Bandwidth.**
  - `DpBandwidthOverhead` is `drm_dp_bw_overhead`: FEC, DSC, SSC, MST
    and the 8b/10b and 128b/132b symbol rules.
  - `DpCalculatePbnMode` is `drm_dp_calc_pbn_mode`: the overhead with
    4 lanes, an hdisplay of 4096, MST and SSC.
  - `DpVcPayloadBandwidth` is `rate x lanes x efficiency / ((1e6 x 8 x
    5400) >> 12)`.
  - `DpMstUpdateSlots`: 8b/10b uses 63 slots from slot 1, and
    128b/132b uses 64 slots from slot 0.
  - `DpTimeSlotsForPbn` is the PBN divided by the payload bandwidth,
    rounded up.
- **Helpers.** `DpCalculateRad`, `DpUfpNumberAtLct` and `DpIsEndDevice`
  work on relative addresses and peer device types.

## The topology manager: `Graphics.DpMstTopology`

There is one manager per DP port that found a branch: DPCD 1.2 or
later with MSTM_CAP's MST_CAP. The owner (the GPU driver's hotplug work
for that port) passes in the AUX read and write, a sleep and a hotplug
note (`TDpMstAux`) and serializes the calls, as Linux's `probe_lock`
and `qlock` do. The manager holds up to 16 branches of 16 ports each,
and up to 8 payloads.

- **MST on and off** (`DpMstSetMst`, `drm_dp_mst_topology_mgr_set_mst`).
  - Turning MST on writes MSTM_CTRL (111h) = 7 (MST_EN, UP_REQ_EN and
    UPSTREAM_IS_SRC) and clears the payload table.
  - Turning it off writes 0 and forgets the topology.
- **The probe** (`DpMstProbe`).
  - CLEAR_PAYLOAD_ID_TABLE is broadcast once.
  - LINK_ADDRESS goes to the primary branch, then to every
    message-capable branch found behind it.
  - Ports are added, changed and pruned as
    `drm_dp_mst_handle_link_address_port` and `drm_dp_port_set_pdt`
    do: the peer device type, the input, message capability, DisplayPort
    and legacy plug states, the DPCD revision and the GUID.
  - ENUM_PATH_RESOURCES is sent for each connected output port that has
    a sink: the full and available PBN, and FEC.
  - A branch whose GUID is zero gets one written. The GUID is
    generated as a version 4 GUID, deterministic per branch.
- **Transactions.**
  - A request is chunked into DOWN_REQ, 16 bytes per AUX write. An AUX
    error is retried five times.
  - The ESI (2002h, 4 bytes) is polled for DOWN_REP_MSG_RDY, as Linux's
    `poll_hpd_irq` does, for up to 4 seconds.
  - The reply is read from DOWN_REP 16 bytes at a time and assembled;
    the ESI ack is written to 2003h.
  - NAK replies come back with their reason. A reply from another
    branch, or for another request type, is dropped.
- **ESI and up requests** (`DpMstHandleEsi` and `DpMstPollEsi`,
  `drm_dp_mst_hpd_irq_handle_event`).
  - UP_REQ_MSG_RDY messages are ACKed at once (UP_REP) and queued.
  - They are handled after the current wait, never inside a
    transaction.
  - CONNECTION_STATUS_NOTIFY is handled as `drm_dp_mst_handle_conn_stat`:
    the port's state changes, a new branch is probed, and the owner's
    hotplug note is called.
- **Remote access.**
  - `DpMstRemoteDpcdRead` and `DpMstRemoteDpcdWrite` reach a sink
    behind the branch.
  - `DpMstReadEdidBlock` reads an EDID block with REMOTE_I2C_READ: a
    segment write to 30h, then the offset write and read at 50h, as
    `drm_dp_mst_i2c_read`.
- **Payloads.**
  - `DpMstSetLink` takes the link's rate, lane count and encoding.
  - `DpMstAllocatePayload` gives a sink's PBN the lowest free VCPI
    from 1 and its time slots.
  - Part 1 (`drm_dp_add_payload_part1`) picks the start slot and
    writes the payload table (1C0h: VCPI, start and count).
    PAYLOAD_TABLE_UPDATE_STATUS (2C0h) is polled 20 times at 10 ms for
    UPDATED.
  - `DpMstCheckActStatus` waits up to 3 seconds for ACT_HANDLED.
  - Part 2 sends ALLOCATE_PAYLOAD to the sink's branch.
  - Removal mirrors it: part 1 writes the slots back (the clear is
    VCPI 0, start 0, count 3Fh), and part 2 frees the VCPI and moves the
    later payloads' start slots down, as Linux does.
  - `DpMstListSinks` lists the ports with a connected sink.

## The atomic state: `Graphics.DpMstAtomic`

The topology's share of an atomic check, as `drm_dp_mst_helper.c` keeps
it:

- **The state**: one payload per port with a stream (its PBN, its
  time slots and its VCPI), the PBN divider and the slot count of the
  link (`drm_dp_get_vc_payload_bw`; 63 slots on 8b/10b, starting at
  slot 1).
- **`drm_dp_atomic_find_time_slots`**: a port's slots are
  ceil(PBN x 4096 / divider). Asking again for the same port replaces
  its earlier request.
- **`drm_dp_atomic_release_time_slots`**: the port's payload freed,
  its VCPI given back.
- **`drm_dp_mst_atomic_check_mgr`**:
  - each path's bandwidth: the PBN of the streams under every branch
    and port, against each port's full PBN. A port without one gives
    -EINVAL, a port over its limit -ENOSPC with the failing port named;
  - the slots: more than the link has gives -ENOSPC;
  - the payloads: more than `max_payloads` gives -EINVAL (i915 uses
    the pipe count, four on ADL-P); a new payload's VCPI is the first
    free one.

## The connectors: `Graphics.DpMstConnectors`

The topology's output ports as connectors, as `drm_dp_mst_port`'s
`connector` is kept:

- every output port (input ports have none) gets an entry with its
  place (LCT, RAD and port number) and its PATH property,
  `mst:<base connector id>-<RAD port numbers>-<port>`;
- the status is `drm_dp_mst_detect_port`'s: nothing without DDPS; a
  branch is connected only without MCS; an SST sink is connected; a
  legacy converter is connected when LDPS is set;
- a sync after a probe or a CONNECTION_STATUS_NOTIFY reports the
  entries added and the entries removed with their port. Turning MST
  off drops them all.

The manager's suspend and resume are `drm_dp_mst_topology_mgr_suspend`
and `_resume`:

- suspend writes MSTM_CTRL as MST_EN | UPSTREAM_IS_SRC (5) and forgets
  which branches were sent LINK_ADDRESS;
- resume reads the DPCD caps, writes MSTM_CTRL 7, reads the GUID at
  30h, checks it (writing a new one if the hub forgot it) and probes
  again. A hub that does not answer gives -1, and i915 then turns MST
  off on the port.

## Intel: the stream steps: `Drivers.IntelDpMstStreams`

This unit covers display 11 to 13. It holds the register values and the
order of the steps; the link training, PLLs, timings and the transcoder
enable belong to the modeset, which passes them in as callbacks
(`TIntelMstStreamAccess`).

- **TRANS_DDI_FUNC_CTL** (60400h + 1000h x transcoder) in MST mode
  (`intel_ddi_transcoder_func_reg_val_get`):
  - the mode select is DP_MST (3 << 24), or 128b/132b (4 << 24);
  - the port is (port + 1) << 27 on TGL and later, and port << 28 on
    ICL;
  - the BPC is 6, 8, 10 or 12;
  - the sync polarities;
  - `DDI_PORT_WIDTH` (3 lanes are written as 4);
  - on display 12 and later, the MST transport select names the master
    transcoder (bits 11:10).
- **Pre-enable** (`mst_stream_pre_enable`):
  - power up the PHY;
  - for the first stream, the primary encoder's pre-enable (link
    training with DP_TP_CTL in MST mode);
  - payload part 1;
  - the transcoder clock, except for the first stream on display 12
    and later;
  - on display 13, for a slave stream, the function value written
    without its enable.
- **Enable** (`mst_stream_enable`):
  - the function written;
  - DP_TP_STATUS ACT_SENT cleared: 60544h + 1000h x transcoder on TGL
    and later, 64044h + 100h x port before;
  - VC_PAYLOAD_ALLOC (bit 8) set;
  - ACT_SENT (bit 24) awaited for 1 ms;
  - the sink's ACT checked;
  - payload part 2;
  - the transcoder enabled.
- **Post-disable** (`mst_stream_post_disable`):
  - the transcoder disabled;
  - removal part 1;
  - ACT_SENT cleared, VC_PAYLOAD_ALLOC cleared, the ACT awaited and
    checked;
  - removal part 2;
  - TRANS_DDI_FUNC_CTL2 cleared;
  - the function's enable cleared, and on a slave transcoder (or on
    ICL) the port and mode cleared;
  - the PHY powered down and the clock released as in pre-enable.

## Intel: the MST link configuration: `Drivers.IntelDpMstConfig`

`intel_dp_mtp_tu_compute_config` without DSC:

- the bits per pixel from the maximum down in steps of 6;
- the data and link M/N from the effective data rate (with the SSC
  overhead) over the link, N starting at 8000000h and 80000h, reduced
  below FFFFFFh;
- the TU size is ceil(data M x 64 / data N);
- the PBN is ceil(rate x 64 / 54000) with the overhead, and the remote
  TU is aligned to 4 / lanes; the slots then come from the atomic
  state above. The FEC overhead factor is 1028530.

Examples checked in `MstConfigTests` (each value computed from Linux's
formulas): 1080p60 on HBR2 x4 is 24 bpp, TU 14, PBN 560; 2160p60 on
HBR2 x4 is TU 48, PBN 1920; 2160p60 does not fit on HBR x4. Two streams
of 48 and 14 slots fit on one link; two of 48 slots give -ENOSPC.

The ports the driver keeps for MST are in `usb-typec-displayport.md`
(Intel: Type-C in the modeset and hotplug): a topology manager per
Type-C port, two MST connectors per port bound to the topology's
connectors, the ESI on a short pulse, and suspend and resume.

## Tests

- `make dp-mst-test` (195 checks):
  - Linux's kunit cases from `drm_dp_mst_helper_test.c`:
    `drm_dp_calc_pbn_mode`'s and `drm_dp_get_vc_payload_bw`'s tables,
    and the sideband request round trips for every request type;
  - the header and data CRCs against an independent bitwise CRC;
  - `drm_dp_bw_overhead` with MST and SSC, and with FEC;
  - the slot arithmetic for 8b/10b and 128b/132b;
  - a model hub behind a model AUX, with two downstream ports, a
    second branch and sinks with EDIDs. It runs the probe (a GUID
    written to a branch that had none), an up request
    (CONNECTION_STATUS_NOTIFY with its ACK), remote DPCD, the EDID over
    REMOTE_I2C_READ in several chunks, and payloads added, ACTed and
    removed, with the payload table checked;
  - the atomic state and connectors on the model hub: PATH names, the
    connectors added and their statuses, slots and VCPIs, the payload
    limit, a port over its full PBN, slot exhaustion on RBR x1, a
    port unplugged and a second hub removed through
    CONNECTION_STATUS_NOTIFY, a port without a full PBN, suspend,
    resume with a forgotten GUID and with the hub gone, and MST off.
- `make intel-gpu-test` (1490 checks), `MstStreamTests` and
  `MstConfigTests`:
  - the function values on ICL, TGL and ADL-P;
  - the step order of pre-enable, enable and post-disable (first and
    later streams), and the registers they leave;
  - ACT_SENT both arriving and timing out;
  - a slave transcoder's function cleared;
  - CHICKEN_TRANS's FEC stall bit cleared on display 12 and later;
  - the MST link configuration examples above.

## Left

- **KMS.** The manager, the connectors and the atomic check run in the
  Intel driver, but no stream is lit: display 12/13's DDI enable (the
  PHY's PLL, link training at a new rate) does not exist yet, so the
  driver's atomic check refuses a CRTC on an MST connector. Once it
  exists, the commit runs `IntelDpMstComputeConfig`, the atomic state,
  and the stream steps with the Type-C hooks. Only two MST connectors
  are kept per port (the KMS objects are fixed at registration), so a
  third monitor on a hub is logged but not shown.
- **AMD.** DC's MST stream allocation (`DP_MSE_SAT`, the HPO and DIO
  stream encoders' MST mode) is not translated. The AMD driver does not
  yet train links itself.
- **Not done in the manager:**
  - DSC over MST (the virtual DPCD of a DSC-capable branch). The
    target laptops do not need it to light up a monitor. It matters
    for 4K60 or more per stream on a two-lane link (a dock with USB 3
    alongside), and for three or more 4K monitors on one hub;
  - HDCP's QUERY_STREAM_ENCRYPTION_STATUS use (the encoding exists).
    Nothing on the system plays protected content, so HDCP is not
    needed on the targets.
