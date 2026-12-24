# Wireless

<!-- summary: 802.11 layer, Intel/Realtek/MediaTek Wi-Fi, the wireless service, wifisim, tests, limits -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Wireless

Wi-Fi in four parts: drivers of wireless adapters (the Intel AX210
family, the MediaTek MT7921/MT7922, the simulated radio), the kernel's 802.11 layer
(`kernel/wireless`, units `Wireless.*`), the wireless service in user
mode that holds the secrets and runs WPA2/WPA3/OWE (`/bin/wireless`,
with libwireless), and the programs people use (`wifi`, the Control
Panel's Wi-Fi tab, the taskbar's Wi-Fi icon).

```
  wifi   Control Panel (Network > Wi-Fi)   taskbar (Desktop.WirelessIndicator/Popup)
        \______________ port "wireless" (Sys.WirelessService) ______________/
  wireless service: profiles, choice of security, SAE, OWE, 4-way handshake   (libwireless: Wpa.*)
  network service: DHCP on wlan0 like any interface                        wifisim (simulated APs)
=========== CallWirelessRequest 319, CallReadWirelessEvent 320 (Abi.Wireless.inc) ===========
  Wireless.Connection   join, authenticate, associate, port, deauth, beacon loss, roaming
  Wireless.Scanning     channels by NVM and regulatory rules, probe elements, 6 GHz neighbours
  Wireless.BssTable     access points heard, choice      Wireless.Regulatory (wireless-regdb)
  Wireless.Devices      adapters = network adapters wlanN; data path 802.11 <-> Ethernet
  Wireless.Elements / .Frames / .Definitions   (pure; host tested)
  Wireless.Thread       management frames, EAPOL, timers under the wireless lock
=========== Wireless.Adapters (the driver interface) ===========
  Drivers.IntelWireless (AX210, AX211; station, AP, P2P)   Drivers.SimulatedRadio (simradio)
  Drivers.MediatekWireless (MT7921, MT7922; station, AP, P2P) Drivers.RealtekWireless (RTL8852BE; station)
```

### The 802.11 layer

**Adapters** (`Wireless.Adapters`, `Wireless.Devices`). A driver calls
`RegisterWirelessAdapter` with its routines - start and stop a scan,
join an access point (tune, set the firmware's contexts up), associated
(what the association settled: HT/VHT/HE, width, AID, QoS, MFP), port
authorized, transmit a management frame, transmit a data frame (dispatch
level, never waits), set and remove keys, the radio, power save, the
link's signal and rates - and with its capabilities: the bands and
channels its NVM allows (with passive/DFS flags), legacy rates, the HT,
VHT, HE and 6 GHz capability elements, the ciphers, whether it scans
6 GHz neighbours itself, scans while associated, reports beacon loss.
It calls back with received frames (`WirelessFrameReceived`, saying
whether the hardware decrypted them and left the IV/MIC), the scan's
end, the radio switch, a lost connection and a firmware failure.
Every adapter is also a network adapter (`NetworkAdapterKindWireless`,
named `wlan0`, `wlan1`...; `InterfaceFlagWireless` in its interface
record), so the stack - DHCP, IPv6, sockets - sees Ethernet: an
Ethernet frame becomes a QoS data frame to the access point with an
RFC 1042 SNAP header, and data frames from it (each subframe of an
A-MSDU) become Ethernet frames, in the driver's deferred routine.
Before the port is authorized only EAPOL passes (802.1X port control);
the link (`LinkUp`) is the authorized port.

**Optional routines and the firmware's country.** What only some
hardware does comes in `TWirelessDriverExtensions`, set with
`SetWirelessDriverExtensions` after registering (a record of its own,
so drivers that fill `TWirelessDriverRoutines` field by field never
leave a new routine undefined): the interface's mode (station, access
point, P2P group owner or client, mesh), starting and stopping an access
point with a beacon template, updating the beacon, adding, removing and
authorizing stations, remaining on a channel, tuning to one, and being
told that an association starts to end (`Disassociating`, before the
layer's deauthentication, as mac80211's `ieee80211_set_disassoc` tells
the driver: Intel turns power save off and flushes the station's queues
there; see intel-wireless-commands.md, "The MLD leave sequence"). A driver
whose firmware decides the country (Intel's location-aware regulatory,
MCC) calls `WirelessRegulatoryHint`: that country then rules over the
user's and the access point's (`CountrySourceFirmware`), the layer
raises `WirelessEventRegulatoryChanged` and `wifi status` names the
source.

**Protection the hardware leaves to software.** The capability flags say
what the hardware checks itself; the layer does the rest
(`Wireless.Replay`, `Wireless.ManagementProtection`, `Wireless.Aes`, all
pure and host tested):

- *Replays* (no `CapabilityReplayCheckInHardware`): where the driver
  leaves the CCMP/GCMP header in a decrypted frame
  (`ReceiveSecurityHeaderPresent`), its 48-bit packet number must be
  above the last on its counter - one per TID for individually addressed
  QoS data, one for other data, one for protected management frames,
  one per group key (set from the RSC the handshake gave). Replays are
  dropped and counted.
- *BIP* (no `CapabilityManagementProtectionInHardware`): with management
  frame protection in force, a group-addressed deauthentication,
  disassociation or robust action frame needs a valid MME made with the
  IGTK (BIP-CMAC-128/256, BIP-GMAC-128/256; the IPN must grow), an
  individually addressed one the Protected bit and a fresh packet
  number; others are dropped. Robust frames we send go with the
  Protected bit (the hardware adds CCMP), and `SignBip` signs
  group-addressed ones (for access point mode).
- *Beacon protection* (no `CapabilityBeaconProtectionInHardware`): once
  the handshake gave a BIGTK (the station asks with extended capability
  84), the access point's beacons must carry a valid MME made with it
  (key IDs 6 and 7, the Timestamp left out of the MIC); a beacon that
  fails is ignored - not taken as a sign of life, its elements not
  stored.

The AES underneath is constant time without a table (the S-box computed
as x^254 in GF(2^8), eight bytes at once in a 64-bit word; GHASH bit by
bit) and uses no vector registers. `wifi status` shows the protection in
force and the frames dropped.

**Access point mode (hotspot)** (`Wireless.AccessPoint`), for drivers
with `StartAccessPoint`: `WirelessStartAccessPoint` (an SSID, a
frequency, the service's RSNE) builds the beacon template the driver
sends, answers probe requests, open system authentication (SAE's frames
go to the service, `WirelessSendAuthentication` answering a station),
associations (an association ID per station, 16 at most) and leaving;
`WirelessEventStationAssociated`, `WirelessEventEapol` (Bssid: the
station) and `WirelessEventStationLeft` tell the service, which runs the
access point's side of SAE and the 4-way handshake with libwireless,
installs the station's pairwise key (`WirelessSetKey` with its address)
and the group keys, and authorizes its port (`WirelessAuthorizeStation`).
The data path carries an authorized station's data (to the DS) to the
stack and the stack's frames to the stations (from the DS; group frames
to all). The wireless service's hotspot (`WirelessService.Hotspot`,
WPA2-Personal or WPA3-Personal) sets the interface to 192.168.137.1/24 in
the system settings (the network service applies it) and serves DHCP
(192.168.137.100-199) on it. `wifi hotspot start SSID PASSWORD [--wpa3]
[--channel N]`, `wifi hotspot` (the stations), `wifi hotspot stop`; the
Control Panel's Wi-Fi tab has a Hotspot switch (a WPA3 hotspot with a
fresh password). Sharing another connection to the stations goes
through one call point, `ShareUplink` in `WirelessService.Sharing`,
which for now logs "sharing not available": IP forwarding, NAT and DNS
forwarding are to come from the network stack's sharing API, and the
hotspot's stations reach this machine only until then. Not done:
power-save buffering; HT/VHT/HE operation; WPA2/WPA3 transition and
802.1X hotspots.

**Mesh (802.11s)** (`Wireless.Mesh`, `Wireless.MeshFrames`), for drivers
with `CapabilityMesh` and the access point routines:
`WirelessStartAccessPoint` with `WirelessAccessPointMesh` makes a mesh
point (driver mode `WirelessModeMesh`). Its beacons carry the wildcard
SSID, the Mesh ID and a Mesh Configuration element (HWMP, airtime,
neighbor offset synchronization, open, accepting peerings). Peering
follows the Mesh Peering Management protocol, open, with no
authentication. A beacon of the same Mesh ID from an unknown mesh
point makes the layer send a Mesh Peering Open (resent each second
while the peering is not up). An Open is answered with a Confirm (and
our Open if not yet sent). The peering is established once both have
arrived, the Confirm naming our link ID; a Close ends it. Established
peers are the access point's stations (`WirelessListStations`,
`WirelessEventStationAssociated`/`Left`).

Data goes as QoS data frames with a Mesh Control field. Frames to a
peer have four addresses. Group frames have three, carry the mesh
source and sequence number, and go to all peers. A group frame
received is passed up and queued to the wireless thread, which sends
it on with one hop less to live. The seen (source, sequence) pairs keep
a frame from being taken or forwarded twice. Forwarding runs from the
thread, not the receive path, so radios delivering to each other
synchronously cannot deadlock.

The wireless service's `WirelessService.MeshPoint` handles joining and
leaving, and gives the interface a static address (`--address`, or
10.42.0.N/24 from its Ethernet address), shared with the hotspot
through `WirelessService.InterfaceAddress`. The command forms are
`wifi mesh join MESHID [--channel N] [--address A/P]`, `wifi mesh` (the
peers), and `wifi mesh leave`.

Not done:
- AMPE/SAE: no authenticated, encrypted mesh.
- HWMP path selection: an individually addressed frame reaches only a
  peer one hop away.
- Mesh power save, gates and proxies.

**Wi-Fi Direct (P2P): not done.** The driver interface has the modes
(`WirelessModePeerToPeerGroupOwner`/`Client`), `CapabilityPeerToPeer`,
and `RemainOnChannel` for the listen state. The group owner side would
reuse the access point mode. What is missing is P2P itself:
- device discovery: the P2P IE in probes on the social channels, and
  the listen/search cycle;
- GO negotiation and invitation action frames;
- WPS provisioning (M1-M8 with Diffie-Hellman group 5, PBC and PIN),
  through which P2P devices hand each other the group's credentials.

Without WPS no other P2P device could join, so a partial version would
not have been useful. It is left for a later batch.

**Several adapters.** Each adapter has its station in the service (`wifi
-i wlanN ...`); the taskbar's Wi-Fi icon shows the active connection (the
first connected adapter, else the first joining) with the adapter named
in its tooltip, and its popup has a button per adapter; the Control
Panel's Wi-Fi tab chooses the adapter it shows. Both show the country in
force and where it comes from.

**Locking and threads.** One mutex, the wireless lock, covers the
connection state, the BSS tables and the drivers' routines (which may
wait for firmware); the data path never takes it. Management frames and
EAPOL frames are queued by the driver callback (64 per adapter) and
handled by the `Wireless` thread (priority 13), which also runs each
adapter's timers at least once a second. Lock order: wireless lock,
then the network lock, then spin locks.

**The BSS table** (`Wireless.BssTable`, 128 entries per adapter, 90 s
lifetime) is filled from beacons and probe responses
(`Wireless.Elements` reads SSID, rates, DS/HT/VHT/HE operation and the
channel width, RSN (ciphers, AKMs, MFP bits, PMKID count, group
management cipher), the RSN extension (SAE hash to element), WPA (only
to refuse it), WMM, country, BSS load, OWE transition, and reduced
neighbour reports, whose 6 GHz access points are kept to be probed). A
hidden network's beacon keeps the name its probe response gave. A
full table makes room by dropping an access point only a neighbour
report named, else the weakest one heard (not the one heard first: a
scan hears 2.4 GHz first, so a crowded place lost all of it).
EAPOL frames from the access point being joined are queued even before
the data path opens (message 1 may come right behind the association
response). Choosing (`SelectBss`): same SSID, the AKM asked for offered, the
pairwise cipher, MFP when required; the best score wins - the signal,
plus 6 dB on 5 GHz and 9 on 6 GHz while the signal is above -70 dBm,
minus 40 for 30 s after an access point refused us.

**Joining** (`Wireless.Connection`). `WirelessConnect` names the SSID,
the AKM and ciphers, the authentication algorithm, MFP and the elements
for the association request (the service's RSN element, RSN extension,
OWE's DH element). The kernel chooses an access point (scanning first,
by name for a hidden network), joins it through the driver,
authenticates - open system itself; SAE by raising
`WirelessEventAuthenticationNeeded` and carrying the service's commit
and confirm frames (`WirelessSendAuthentication`, events
`WirelessEventAuthenticationFrame`) until `WirelessFinishAuthentication`
- and associates with its rates, HT/VHT/HE capabilities (as the access
point has them and the driver does) and WMM. Each step waits 400 ms
and is tried three times (SAE 10 s, the handshake 15 s).
`WirelessEventAssociated` carries the request's, the response's and the
access point's elements; an open network is connected at once, others
when the service authorizes the port. A deauthentication or
disassociation from the access point ends it (an unprotected one is
ignored while MFP is in use); SA queries are answered.

**Roaming.** While connected the signal is looked at every 3 s (the
driver's link information, else beacons); below -70 dBm a background
scan (at most every 20 s) looks for another access point of the same
network and security, and one 8 dB stronger is moved to by
reassociation (`WirelessEventRoaming`, then Associated: the service
runs the handshake again, SAE included). When the beacons stop (3 s,
or ten beacon intervals; the Intel firmware reports it itself) the best
other access point heard in the last 30 s is joined, else the
connection is lost (`WirelessDisconnectBeaconLoss`) and the service
joins again later. When the driver reported the loss, a deauthentication
with reason 4 goes to the old access point first, as mac80211's
`ieee80211_connection_loss` sends it; a loss the layer found itself ends
without one, as mac80211's own probing does. The address is kept: the network service sees the
link go down and up on the same network.

**Scans** (`Wireless.Scanning`): the channels the adapter's NVM allows
that the country does not forbid - active where the rules let the
station probe, passive on DFS and NO-IR channels; on 6 GHz the preferred
scanning channels (every fourth from 5) and the neighbours reduced
neighbour reports named. `wifi.6ghz=off` (or `iwl.6ghz=off`) leaves
6 GHz out. A scan that does not end in 15 s is stopped. The boot log
tells each of the first 16 scans (then every 25th): "scan N (asked
for / to connect / to roam), channels 2.4 + 5 + 6 (P passive), SSIDs S:
started" or why it was not (radio off, one running, a connection being
made, no channel allowed, the driver's error), and at its end "scan N
done after T ms: A access points known (B with a name)".

**Regulatory** (`Wireless.Regulatory`). wireless-regdb's db.txt (ISC)
is compiled by `scripts/make-regulatory-table.py` (`make
regulatory-table`; the download is in ~/Downloads/sources/wireless-regdb)
into `Wireless.RegulatoryRules.inc` - 183 countries, their 2.4/5/6 GHz
rules with power, bandwidth and DFS/NO-IR/indoor flags - kept in the
repository with the database's licence. The country in force is the
user's (`wifi country XX`, kept by the wireless service), else the
access point's country element while associated, else the world's
("00": 2.4 GHz 1-11 active, the rest listen only). `WirelessGetRegulatory`
gives the rules in force.

**System calls.** `CallWirelessRequest` (319: operation, adapter,
address, length, argument) lists adapters, status and networks
(anyone), and for root starts scans, connects, carries SAE frames, sends
EAPOL, sets keys, authorizes the port, disconnects, turns the radio on
or off, sets the country and options, gives an event handle
(`WirelessWatchEvents`), and drives the simulator. A root-only request
from another user is refused with ErrorNotPermitted and logged ("request
N of user U refused", the first 8, then every 50th). The desktop's
Wi-Fi menu, Control Panel and `wifi scan` call `RequestWirelessScan`
(`Sys.WirelessService`): the system call, and when that is not
permitted the wireless service's scan request. (Before, a user's scan
from the taskbar or Control Panel was refused without a word.)
`CallReadWirelessEvent` (320) takes an adapter's next event
(`TAbiWirelessEvent`: scan done, authentication needed and frames,
associated, connect failed, disconnected, EAPOL, roaming, radio, link)
waiting up to a timeout. Each adapter's queue holds 48 events (the
oldest is dropped). Status changes also signal the network change
watchers (`CallWatchNetworkChanges`), which the taskbar and Control
Panel follow.

### Intel Wi-Fi (AX210, AX211)

`Drivers.IntelWireless` and the `IntelWireless.*` units
(`kernel/drivers/network/wireless`) drive Intel's AX210 family, translated
from Linux's iwlwifi (dual GPL-2.0/BSD-3-Clause; translated under
BSD-3-Clause with Intel's notice in each unit; mac80211 was read only).
Untested on hardware so far.
Every host command, notification and answer it uses is listed, with
the version firmware 89 lists and iwlwifi's struct, in
[intel-wireless-commands.md](intel-wireless-commands.md) ("Intel Wi-Fi
command audit"); `make wireless-test` checks them all.

| PCI ID (8086:) | Part | MAC | Firmware (`/lib/firmware/intel/iwlwifi/`) |
|---|---|---|---|
| 2725 | AX210 (discrete, PCIe) | Ty | `iwlwifi-ty-a0-gf-a0-NN.ucode`, `iwlwifi-ty-a0-gf-a0.pnvm` |
| 51F0, 51F1, 54F0, 7A70, 7AF0, 7F70 | AX211 (CNVi in Alder Lake, Raptor Lake) | So | `iwlwifi-so-a0-gf-a0-NN.ucode` + `.pnvm` (GF radio), `iwlwifi-so-a0-hr-b0-NN.ucode` (HR radio) |

The radio type comes from CSR_HW_RF_ID; the driver asks for API 89 (as
Linux 7.3's iwlwifi) down to 59 (below 77 without the MLD interface: the
legacy path below), then the PNVM. `make wifi-firmware`
fetches the files of `scripts/wifi-firmware.list` from linux-firmware
into ~/Downloads/sources/linux-firmware, and `make system-disk` (and so
the USB image) puts them in /lib/firmware with their licence.

- `IntelWireless.Models` (PCI IDs, names, SOC latency and LTR settings,
  firmware names), `IntelWireless.FirmwareFile` (the TLV file: sections
  and separators, IML, API and capability flags, command versions,
  version string; the PNVM's section for the SKU, MAC and radio),
  `IntelWireless.Commands` (command IDs and byte-exact encoders for the
  versions firmware 89 lists: UMAC scan v17, PHY context v4, MAC config
  v2, link config, station config, SCD queue config v3, SEC_KEY, TLC v4
  ...), `IntelWireless.Nvm` (NVM_GET_INFO to the channels with their
  flags, antennas, HT/VHT/HE/6 GHz capability elements) - pure, checked
  by the host test, which also parses linux-firmware's own ucode and
  pnvm files.
- `IntelWireless.Transport`: prepare and reset the card (with the
  mailbox's OS_ALIVE), APM (L0s off), the MAC address from the fuses,
  UREG_CHICK's MSI-X (or MSI) mode after each reset, 512 receive buffers
  of 4 KiB (transfer and completion descriptors), the command queue of
  256-byte TFDs with its byte count table, data queues, the context-info
  boot (the kick, the 250 us boot LTR of a discrete AX210 or the IML spin
  of an AX211, UREG_CPU_INIT_RUN), host commands with their answers and
  notifications, MSI-X (else MSI) plus a 20 ms poll.
- `IntelWireless.ContextInfo` (pure): the PRPH scratch and the context
  info v2 as bytes, the firmware's LMAC, UMAC and paging chunks placed
  as iwl_pcie_init_fw_sec places them. `IntelWireless.Alive` (pure): the
  ALIVE notification (status, error tables, SKU id).
- The receive frame handler (RFH) is set up by the firmware from the
  context info, its free-buffer write index starting at zero; the ALIVE
  *interrupt* (bit 0 of CSR_INT and of the MSI-X hardware causes) says it
  is ready, and the driver then gives the posted buffers again
  (RFH_Q0_FRBDCB_WIDX_TRG, iwlwifi's restock). Before that the firmware
  has nowhere to put the ALIVE *notification*. The 20 ms poll looks for
  the cause in both registers during the boot too.
- `IntelWireless.Operation`: ALIVE, PNVM (the ISR6 doorbell is rung even
  without a PNVM file, as the firmware waits for it; no
  PNVM_INIT_COMPLETE fails the bring-up as in iwlwifi), NVM, antenna and PHY setup,
  BT coexistence, SOC latency, power table, the firmware's regulatory
  domain (MCC), scan config; joining (PHY context, MAC, link, the access
  point's station, management and data queues, session protection),
  association (station, MAC, link updated, firmware rate scaling, beacon
  filtering, power save unless `iwl.powersave=off`), keys by SEC_KEY,
  radio off and on (the firmware stopped and started).
- `IntelWireless.Receive`: received MPDUs (signal, channel, decryption
  status), transmit status and block-ack reclaim (BA_NOTIF), scan
  complete, missed beacons and the end of the session protection (as
  iwlwifi decides a connection loss), the rate scaling's rate, CT-kill
  (the radio blocked for 5 s), the radio switch. The values are in
  [intel-wireless-commands.md](intel-wireless-commands.md), "Device
  commands and notifications".
- `IntelWireless.Regulatory`: location-aware regulatory (LAR). At
  bring-up MCC_UPDATE "ZZ" (MCC_SOURCE_GET_CURRENT, which also tells the
  firmware we take its updates), then the platform's WRDD country; the
  answer (v3/v4/v8 by the version the firmware lists) gives the country
  and every channel's flags, which replace the NVM's channels. The
  country goes to the 802.11 layer (`WirelessRegulatoryHint`), the
  channels with `UpdateWirelessCapabilities`. MCC_CHUB_UPDATE (the
  firmware changed country by itself) is followed by the worker
  (`IntelWireless.Worker`, a thread per adapter for what the deferred
  routine finds that needs commands); a country learnt over the air is
  not taken while associated, as iwlwifi does.
- `IntelWireless.PlatformAcpi`, `IntelWireless.PowerTables`,
  `IntelWireless.PlatformPower`: the platform's tables, read with the
  AML interpreter from the adapter's ACPI node (`Io.AcpiPciDevices`
  finds a PCI function's node through its bridges) and sent in
  iwl_mvm_up's order - LARI_CONFIG_CHANGE (the _DSM switches of
  Intel's GUID: SRD channels, 6 GHz, 11ax, UNII-4, channel activation;
  v1/v6/v8/v12) after the SOC configuration; then PPAG (antenna gain,
  revisions 0-5, sent as v1/v5/v7 for the makers iwlwifi approves, read
  from SMBIOS: `Firmware.SmbiosStrings`), SAR profile 1 on both chains
  (WRDS/EWRD revisions 0-3, REDUCE_TX_POWER v3-v8), the GEO offsets
  (WGDS revisions 0-4, PER_CHAIN_LIMIT_OFFSET v1-v5) and TAS (WTAS,
  TAS_CONFIG v2-v5; the USA and Canada blocked for other makers). The
  boot log has a line with what the platform has ("platform tables
  (\_SB_.PC00.CNVW): WRDS yes (SAR on), EWRD yes, WGDS yes (revision
  3, 8 profiles), PPAG no, WTAS yes (on, 0 countries blocked), WRDD no,
  _DSM 0x...; maker ...") and one per table sent. A platform without
  them leaves the firmware's defaults.
- `IntelWireless.BlockAck`, `IntelWireless.Reorder`: block-ack. The
  access point's ADDBA requests are taken out of the received frames by
  the driver (mac80211 does it for iwlwifi), the worker allocates a
  BAID (RX_BAID_ALLOCATION_CONFIG_CMD v1/v2) and answers (window up to
  64, A-MSDU in A-MPDU allowed; status 37 if the firmware gives none);
  received MPDUs carrying the BAID go through iwlwifi's reorder buffer
  (SN, NSSN, old-SN and duplicate bits of the descriptor's reorder data;
  FRAME_RELEASE and BAR_FRAME_RELEASE move the window); DELBA ends it.
  The transmit side of block-ack is the firmware's own with TLC offload
  (as in iwlwifi: its ADDBA requests and aggregation per TID).
- `IntelWireless.ReceiveChecks` (pure): what iwlwifi's rxmq.c does to
  a received MPDU before mac80211 sees it. The security status
  (iwl_mvm_rx_crypto: CCMP/GCMP count as decrypted when MIC_OK is set,
  a bad MIC is dropped, SEC_UNKNOWN inside an A-MPDU is dropped), the
  padding (`StripReceivedFrame`, iwl_mvm_create_skb: with MFLG2_PAD the
  firmware puts 2 bytes **after the IV** of a decrypted frame, so the
  header and the 8-byte CCMP header are kept and the 2 bytes after them
  go; the MIC/CRC bytes of mac_flags1 come off the end), the duplicate
  check per TID (iwl_mvm_is_dup: sequence and A-MSDU subframe, Retry
  set; reset when the AP station is added) and the A-MSDU Present bit
  cleared on the subframes the hardware split, whose later subframes
  carry the first one's packet number (`ReceiveAllowSamePacketNumber`
  lets the layer's replay check accept it once more). Until December
  2026 the driver took the padding from right after the 802.11 header:
  on the Framework 16 every protected unicast QoS data frame (26-byte
  header, so padded) lost PN0/PN1 and arrived with the key byte where
  the Extended IV bit belongs, and the layer dropped it as a replay;
  broadcast frames (24-byte header, no padding) and the unprotected
  EAPOL frames were untouched, so the join and DHCP (broadcast flag)
  worked while DNS and ping to the router did not.
- Data transmit as iwl_mvm_set_tx_params: data before the port opens
  (and EAPOL) goes with IWL_TX_FLAGS_HIGH_PRI, unencrypted EAPOL with
  ENCRYPT_DIS; the pairwise key's SEC_KEY_CMD carries the transmit
  packet number (tx_seq, 0 for a new key) and rx_seq 0, as
  iwl_mvm_mld_send_key (it had the received counter in rx_seq). A
  command's sequence is its slot in the 128-entry command queue
  (INDEX_TO_SEQ), not the running write pointer; the driver remembers
  the command of each slot, so a REPLY_ERROR names it ("sent there:
  group 0x.. command 0x.."). The firmware error of the Framework 16's
  run (error 0x00A40300, bad_cmd_seq_num 0x00A4) was about the
  command with sequence 0xA4, the write pointer 164 sent unmasked.
- **Counters** (`TIntelDevice.Counters`, `TAbiWirelessDriverCounters`,
  read by `WirelessGetStatistics` through the driver's
  `GetStatistics` routine; the 802.11 layer and ARP on the interface
  add theirs): received data by kind (unicast, group), management,
  other; drops by reason (bad CRC, malformed, bad MIC, unknown security
  in an A-MPDU, duplicate); not decrypted; replays the firmware
  flagged; A-MSDU subframes; the reorder buffer (frames through it,
  held now, dropped as old or duplicate, FRAME_RELEASE and
  BAR_FRAME_RELEASE, overflows of the pool); data handed to the
  transport, refused as the queue was full or there was no queue; the
  transmit statuses (acknowledged, failed and the last failure's
  status, aggregates sent and acknowledged from the compressed BA);
  management sent and failed; commands refused. Each is an increment
  in the path it counts (the receive and transmit-status paths run in
  the worker, not at interrupt level), no logging per frame.
- `IntelWireless.ScanStatistics` (pure): SCAN_COMPLETE_UMAC and
  SCAN_ITERATION_COMPLETE_UMAC decoded, the frames heard while a scan
  runs counted by kind for the log, and a received frame's frequency
  from the RX MPDU descriptor (the band in mac_phy_band bits 6-7 when
  the firmware has BAND_IN_RX_DATA, else from the channel number). The
  band numbers are the firmware's PHY_BAND_* (5 GHz 0, 2.4 GHz 1, 6 GHz
  2): until December 2026 the driver had 2.4 and 5 swapped, so every
  scan asked for 2.4 GHz channel numbers on 5 GHz and the reverse, and
  received frames got no frequency. A scan the layer stops (its 15 s
  limit, a connect, radio off) is over for the driver too: a
  completion for an older uid is let go. The scan's last log line also
  gives the beacons and probe responses heard per band (2.4/5/6 GHz).
- **Firmware errors** (`IntelWireless.Worker`, `IntelWireless.RestartPolicy`):
  the error interrupt dumps the error tables, fails any command waiting
  at once (instead of each waiting out 2 s), tells the layer
  (`WirelessFirmwareFailed`: the connection attempt ends with
  WirelessFailedAdapter, which the service does not count as a refusal)
  and has the worker restart the firmware as iwlwifi's restart does:
  stop, start, firmware and configuration sent anew, then
  `WirelessFirmwareRecovered` and the adapter scans and connects again.
  Three restarts in a row at most (five quiet minutes earn the count
  back); after that, turning the radio off and on starts it again.
- **Command versions**: every command is written at the version the
  firmware lists (iwl_fw_lookup_cmd_ver); `make wireless-test` checks
  the join commands against firmware 89's table and their sizes against
  iwlwifi's structures. RLC_CONFIG (v2, sent after the PHY context) was
  24 bytes where iwl_rlc_config_cmd is 32: firmware 89 stopped at the
  first join with UMAC error 0x201002FD, data 0x20 / 0x18 (the size
  wanted, the size sent), cmd_header 0x000C0508 (group 5, command 8).
- `IntelWireless.ScanPlanning`: iwlwifi's 6 GHz scan. A scan covering
  6 GHz is split as cfg80211 splits it: 2.4/5 GHz first, then the 6 GHz
  part probing the asked-for networks' short SSIDs (CRC-32) and the
  reduced neighbour reports' BSSIDs and short SSIDs with per-channel
  bitmaps within iwl_mvm_umac_scan_cfg_channels_v7_6g's limits
  (PSC_NO_FILTER for a broadcast scan, the PSD, don't-toggle-antenna);
  while no 6 GHz channel is allowed yet, a scan now and then listens on
  the preferred 6 GHz channels (the passive 6 GHz scan).
- `IntelWireless.LegacyCommands`, `IntelWireless.LegacyStation`:
  firmware before the MLD interface (API 59-74; the MLD interface came
  with 77): MAC_CONTEXT_CMD, BINDING_CONTEXT_CMD, ADD_STA v12,
  ADD_STA_KEY v2/v3, REMOVE_STA, SCD_QUEUE_CFG, PHY_CONTEXT v3, TLC v3,
  scan versions 14-16 - so the adapter works with an older ucode when
  the newest is missing. On that path associations use VHT at most
  (HE needs STA_HE_CTXT_CMD) and the IGTK is not given to the firmware
  (the 802.11 layer checks BIP).
- `IntelWireless.WakeOnWireless`: with `iwl.wowlan=on` (or `magic`,
  `disconnect`) and a connection, suspend leaves the firmware watching
  for a magic packet or the connection's loss (WOWLAN_CONFIGURATION v6,
  D3_CONFIG_CMD, the ISR6 doorbell's D3 handshake; no WOWLAN_PATTERNS,
  which iwlwifi sends only with patterns); the machine wakes through the card's PME when its ACPI
  wake source is enabled (`CallSetWakeSource`, network wake sources are
  off by default). Waking logs the firmware's reason ("woke the
  machine: 0x00000001 magic packet") and restarts the firmware, so the
  connection is joined again; iwlwifi resumes the connection in place
  (keys' counters and GTK rekey offload carried across), which is not
  done here.
- Transmitting: data frames and robust management frames (once MFP is
  in force and the pairwise key installed) carry the Protected bit as
  mac80211 hands them to iwlwifi; the firmware adds the CCMP/GCMP
  header and MIC. A station sends no group-addressed robust frames, so
  no BIP signing is needed; received BIP and packet numbers are checked
  by the 802.11 layer (the firmware does not claim
  `CapabilityReplayCheckInHardware` or
  `CapabilityManagementProtectionInHardware`).
- `IntelWireless.Errors`: on a firmware error or a firmware that never
  comes alive, the CSR registers and the LMAC/UMAC error tables (named
  fields, program counters) are written to the boot log between "send
  these lines back" markers. The no-ALIVE dump adds the MSI-X causes,
  the LTR registers, the IML response, UREG_CHICK, whether the ALIVE
  interrupt was seen and how often the ring was restocked, the receive
  ring's indexes, the PRPH info mirrors and the secure-boot, power-down
  and secondary-device state registers. The PNVM timeout dumps the error
  tables too.
- Options: `iwl.disable=1`, `iwl.6ghz=off` (or `wifi.6ghz=off`),
  `iwl.ht=off`, `iwl.vht=off`, `iwl.he=off`, `iwl.powersave=off`,
  `iwl.aggregation=off` (block-ack requests refused), `iwl.platform=off`
  (the ACPI power tables not sent), `iwl.wowlan=on|magic|disconnect`.

The adapter is registered (wlan0) as soon as it is found, with every
channel the family can have; the firmware is loaded once the volumes are
mounted and brought up on a thread of its own. A scan asked for before
then waits for the bring-up (up to 12 s) and keeps only the NVM's (or
the regulatory answer's) channels. Suspend to RAM stops the firmware
(unless Wake-on-WLAN is armed); waking starts it again.

The host test (`make wireless-test`) checks every command encoder
against iwlwifi's own structure layouts:
`tools/WirelessTest/make-iwlwifi-layouts.py` compiles Linux's
`fw/api/*.h` with stand-ins for the kernel's types and writes the sizes
and field offsets into `WirelessTest.IntelLayouts.inc` (committed; run
the script again after a Linux update); it also compiles
`pcie/iwl-context-info-v2.h`, against which `WirelessTest.IntelBoot`
checks the context info, the PRPH scratch (with the chunks of
linux-firmware's ty-a0-gf-a0-89), the ALIVE decoding and the boot's
register values. It also parses sample ACPI
tables, the MCC answer, the reorder buffer, the 6 GHz plan, and the
command versions of the older ucode files the legacy path serves
(`scripts/wifi-firmware-test.list`, fetched by `make wifi-firmware`).
This found and fixed: MAC_PM_POWER_TABLE and MCC_UPDATE sent too long,
the MCC answer's country read from the wrong bytes, 6 GHz channels in a
regular scan marked with the GO-friendly bit instead of FORCE_PASSIVE,
the PHY context never widened past 20 MHz after association, EDCA
TXOPs in the wrong unit, data frames sent without the Protected bit.

**Access point and P2P** (`IntelWireless.AccessPoint`,
`IntelWireless.AccessPointCommands`; firmware with the MLD interface;
`iwl.ap=off` leaves them out): the driver fills
`TWirelessDriverExtensions` and claims `CapabilityAccessPoint` (and
`CapabilityPeerToPeer` when the firmware has ROC_CMD v3 or later).
SetMode chooses the station's MAC type (BSS station, or P2P client for
`WirelessModePeerToPeerClient`) or the access point's (AP and P2P GO
both use the firmware's GO type, as iwlwifi does). StartAccessPoint
follows iwl_mvm_mld_start_ap_ibss: the PHY context at the channel and
width, MAC_CONFIG (GO; probe requests and beacons passed), the link
active with the beacon interval and DTIM, BEACON_TEMPLATE_CMD v10-v14
(the TIM's offset and size, the CSA, ECSA and broadcast TWT elements'
offsets, the lowest basic rate's flags), the multicast station
(STATION_TYPE_MCAST, queue TID 0: group data after the DTIM beacon) and
the broadcast station (STATION_TYPE_BCAST_MGMT, queue TID 8: probe
responses, authentication, frames to stations not associated).
AddStation gives each client a peer station (ids 4 and up, eight at
most), a queue and TLC rate scaling. Frames are routed as
iwl_mvm_get_ctrl_vif_queue does, at the band's lowest basic rate for
the stations without rate scaling; pairwise keys go to the client's
station, group keys to the multicast station; the IGTK is not given to
the firmware - the 802.11 layer signs group-addressed robust frames
with BIP. RemainOnChannel adds the auxiliary station (AUX_STA_CMD) and
its queue and sends ROC_CMD (P2P discovery, or the hotspot activity for
a plain station; the v5 and v6 lengths); frames sent while it runs go
through the auxiliary queue (P2P over AUX); ROC_NOTIF says when it
starts and ends. SetChannel tunes the PHY context alone. Not done: the
P2P device MAC, a GO's notice of absence and CTWindow, HE for the AP,
client power-save buffering beyond the firmware's multicast queue and
the TIM the layer writes, and AP/P2P on the pre-MLD path (station only
there). Host test: the commands against iwlwifi's layouts
(`make-iwlwifi-layouts.py` gained the beacon template, ROC v5/v6, the
AUX station and the P2P device data). On hardware the first
transmit status of the broadcast and auxiliary queues (and up to eight
failures) is logged with the rate_n_flags asked, the firmware's initial
rate and the TX_CMD version, to settle the legacy-rate format those
queues need.

Not done yet: multiple receive queues (RSS: RFH_QUEUE_CONFIG,
RSS_CONFIG_CMD) - the transport services every queue from one deferred
routine with every MSI-X cause on vector 0, so a second queue would
gain nothing until interrupts are spread over processors; HE on the
pre-MLD path; keeping the connection across Wake-on-WLAN; ARP/NS
offload in D3 (PROT_OFFLOAD_CONFIG); UEFI variants of the platform
tables (iwlwifi reads the UEFI ones first where a BIOS has them; only
ACPI here).

### Wi-Fi on real hardware

The Framework Laptop 16's AX210 (05:00.0, firmware 89.5afa0ea1.0) first
loaded its firmware but never reported ALIVE: the dump showed both CPUs
running in the runtime image (UMAC PC 0x804A618E, LMAC PC 0x004D0912,
CPU2 secure-boot status 0xB03 as on working boots) and CSR_INT 0x3 - the
ALIVE and IML interrupts raised and never acted on. The driver had
written the RFH write index before the kick (which the firmware's RFH
setup resets) and ignored the ALIVE interrupt, so the firmware had no
receive buffer for the notification. Fixed by restocking at the ALIVE
interrupt as iwlwifi does; in the same pass the missing UREG_CHICK
MSI-X mode, the boot LTR, OS_ALIVE, L0s disable and the PNVM doorbell
without a PNVM were added, and packets on the command queue without the
unsolicited mark that are not the awaited answer now reach the waits
and the handler (they were dropped). Expected next: "firmware alive,
status 0xcafe, 144 bytes, ..., receive ring restocked 1 time(s)".

The first boots of the laptop (Intel AX211, 8086:51F0) and of the AX210
machine (8086:2725):

1. On the build machine: `make wifi-firmware` (once), then `make && make
   userland && make esp system-disk && make usb-image`, and write
   `build/amd64/usb.img` to a USB stick. Secure Boot off.
2. Boot the stick. The serial console is not needed: the boot log is
   `/var/log/boot-latest.log` on the stick (readable on another machine,
   or in the Log Viewer).
3. Expected lines (laptop; the AX210 shows `8086:2725`, `ty-a0-gf-a0`,
   MAC type 0x042):

   ```
   [iwlwifi] 00:14.3 8086:51f0: Intel Wi-Fi 6E AX211 160MHz, hardware revision 0x..., (MAC type 0x037), radio 0x... (type 0x10d), subsystem ...
   [iwlwifi] ... MAC address .., interrupts by MSI-X
   [wireless] wlan0: Intel Wi-Fi 6E AX211 160MHz, address ...
   [firmware] loaded /lib/firmware/intel/iwlwifi/iwlwifi-so-a0-gf-a0-89.ucode, 1737112 bytes
   [iwlwifi] ... firmware 89.a67023b2.0 (API 89): ... sections, IML ... bytes, MLD API
   [iwlwifi] ... firmware sent to the device (context info), waiting for ALIVE
   [iwlwifi] ... firmware alive, status 0xcafe, ...
   [iwlwifi] ... PNVM loaded, 2 chunks, ...
   [iwlwifi] ... NVM version ..., antennas tx 3 rx 3, channels ...
   [iwlwifi] ... platform tables (\_SB_....): WRDS yes (SAR on), EWRD ..., WGDS ..., PPAG ..., WTAS ..., WRDD no, _DSM 0x...; maker "..."
   [iwlwifi] ... LARI_CONFIG_CHANGE (the platform's _DSM switches) sent (version 8, 28 bytes)
   [iwlwifi] ... regulatory domain from the firmware: "ZZ" (or a country), source 16, status 0, channels 13 + 25 + 0
   [iwlwifi] ... SAR profile 1 (REDUCE_TX_POWER) sent (version 8, 120 bytes)   (and PPAG, GEO, TAS where the platform has them)
   [iwlwifi] ... ready: Intel Wi-Fi 6E AX211 160MHz, firmware 89.a67023b2.0
   ```
4. Log in, then `wifi adapters` (the bands and firmware), `wifi scan`,
   `wifi connect "NETWORK"` (it asks for the password), `wifi status`,
   `ifconfig wlan0`, `ping -c 3 9.9.9.9`. Try the taskbar's Wi-Fi icon
   too. `wifi country XX` sets the country (6 GHz needs one that allows
   it).
5. Send back: `/var/log/boot-latest.log` (all `[iwlwifi]`, `[wireless]` and
   `[firmware]` lines), `/var/log/wireless.log`, the output of the `wifi`
   commands, and above all any `---- firmware error dump ----` block,
   "firmware did not come alive" with what follows it, "no answer to
   command G.CC", "the firmware refused ..." or "the scan request was
   refused, status N". A scan leaves, per scan, "[wireless] scan N
   (asked for) ... started", "[iwlwifi] scan U accepted (SCAN_REQ_UMAC
   v17): C channels", "the firmware started scan U", "scan U complete
   (EBS e), heard B beacons, P probe responses, ... bad frames" and
   "[wireless] scan N done after T ms: A access points known"; where
   that chain stops is the stage to look at ("no scan: the firmware is
   not running / has not ended the last one", "got no answer"). "no firmware found" means `make wifi-firmware`
   was not run before `make system-disk`.
6. If the machine hangs at the driver, boot with `iwl.disable=1` (the
   boot menu's options) and send the log up to the last `[iwlwifi]`
   line; `iwl.6ghz=off`, `iwl.he=off` and `iwl.powersave=off` take
   pieces out one at a time, and so do `iwl.platform=off` (the ACPI power
   tables) and `iwl.aggregation=off` (block-ack).
7. After joining, a fast download should show "block-ack session: TID 0,
   BAID ..., window 64" in the log; "the firmware gave no BAID" or a
   stall with it is worth sending. To try Wake-on-WLAN: boot with
   `iwl.wowlan=on`, enable the Wi-Fi card's wake source, suspend while
   connected and wake it with a magic packet from another machine; send
   the "Wake-on-WLAN armed" and "woke the machine" lines (or what came
   instead). An older ucode (rename the -89 file away) exercises the
   path before the MLD interface ("firmware before the MLD interface"
   on the join line).
8. Access point (once the wireless service offers it): start an AP on
   a 2.4 GHz channel and join it from a phone. Expected: "interface
   mode 1", "access point started on 2412 MHz, 20 MHz wide, beacon
   every 100 TU, queues a/b", then "access point: station added, id 4,
   AID 1, queue c" per client. Send "the beacon template was refused",
   "the multicast/broadcast station was refused" and any firmware
   error dump; `iwl.ap=off` takes the AP and P2P routines out. For P2P,
   "remain-on-channel was refused" is the line to send.

### Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)

`Drivers.RealtekWireless` and the `RealtekWireless.*` units translate
Linux's rtw89 (dual GPL-2.0/BSD-3-Clause; translated under BSD-3-Clause
with Realtek's notice in each unit). **The RTL8852BE registers a wlan
adapter** (stage 8: scans by the firmware, joins WPA2/WPA3 networks
through the wireless service, passes data with the hardware's
CCMP/GCMP); the RTL8852AE goes to the PHY tables (stage 6: its channel
set-up is not translated). Untested on hardware.

| PCI ID (10ec:) | Part | Firmware (`/lib/firmware/rtw89/`) | Goes to |
|---|---|---|---|
| 8852, a85a | RTL8852AE (802.11ax, 2x2) | `rtw8852a_fw-1.bin`, `rtw8852a_fw.bin` | stage 6 (tables) |
| b852, b85b | RTL8852BE (802.11ax, 2x2) | `rtw8852b_fw-2.bin`, `-1`, `rtw8852b_fw.bin` | stage 8 (wlan) |
| c852 | RTL8852CE (802.11ax, 6 GHz, 160 MHz) | `rtw8852c_fw-2.bin`, `-1`, `rtw8852c_fw.bin` | file checked only |
| 8922, 892b | RTL8922AE (802.11be) | recognized only | - |

The bring-up runs in a thread (`rtw89`) once the firmware file is
read, in the stages rtw89's probe and `rtw89_core_start` go through;
each logs `stage N (...) done`, and `rtw89.stage=N` stops after stage N
and powers the chip off again (for bisecting on hardware):

1. **power-on** (`RealtekWireless.Power`): BAR 2, the chip version
   (R_AX_SYS_CFG1); the RTL8852B's `rtw8852b_pwr_on_func` (switching
   regulators, power state machine, the crystal's serial interface,
   isolation, DMAC/CMAC functions), the RTL8852A's power sequence table
   (`rtw8852a_pwron` run as `rtw89_mac_pwr_seq` runs it); a MAC left on
   is switched off first. The efuse is read once at probe
   (`rtw89_dump_physical_efuse_map_ddv`, the logical map's MAC address
   at 0x400 and RFE type at 0x2CA) and the secure-boot bytes at
   physical 0x5EC (`rtw89_efuse_read_fw_secure_ax`).
2. **DLE/HFC** (`RealtekWireless.Mac`, `RealtekWireless.Quotas`): the
   host interface and DMAC functions, the DLE's download layout and
   quotas (`rtw89_mac_dle_init` with rtw885x_dle_mem_pcie's DLFW mode),
   the H2C channel's flow control (`rtw89_mac_hfc_init` pre-init).
   `RealtekWireless.Quotas` holds the RTL8852A/B/C's layouts
   (rtw89_mac_size's wde/ple sizes and quotas) and HFC tables, and
   computes the register values; the host test checks that every layout
   fills its FIFO and the values.
3. **PCIe** (`RealtekWireless.Pci`): the rings - commands (channel 12,
   64 entries of 2176 bytes), best effort (ACH0) and management (B0MG),
   64 entries of 2560 bytes (a WD page and the frame in one buffer),
   small idle rings for the other channels; the RX queue (128 buffers of
   11.5 KB) and the release-report queue (64) - and
   `rtw89_pci_ops_mac_pre_init_ax` (the PHY's tunings over MDIO, the
   885xB's reference clock calibration bit, the DMA stopped and idle,
   indexes cleared, `rtw89_pci_mode_op`, the rings and BD RAM written as
   `rtw89_pci_reset_trx_rings` does, the BD RAM reset, only channel 12
   open). MSI or MSI-X: the handler masks the interrupts, a deferred
   call serves the release reports and the RX queue and unmasks them; a
   20 ms timer also polls. The RTL8852C's AXI DMA set-up is not
   translated (it stops here).
4. **firmware** (`RealtekWireless.FirmwareDownload`,
   `RealtekWireless.FirmwareFile`): the image (the RTL8852B prefers the
   "CE" normal image), the WLAN CPU stopped and started in download
   mode, the header (without its dynamic part, part size 2020) as an
   H2C once the H2C path is ready, the sections not ignored in pieces of
   2020 bytes once the download path is ready, the CPU's status polled
   until "ready" (checksum, security and CV failures named); five
   attempts; on failure the status registers and the CPU's program
   counter are logged. Secure-boot chips (MSS) are recognized but the
   key choice is not translated: their download may be refused.
5. **MAC** (`RealtekWireless.MacInit`, `RealtekWireless.MacRegisters`):
   `sys_init_ax`, the BB/RF enables (the 885xB's through the crystal
   interface), `trx_init_ax` (the running DLE layout, HFC on all
   channels, STA scheduler, MPDU processing with the FCS appended,
   security engine; CMAC 0: scheduler, address CAM, RX filters, CCA,
   NAV, spatial reuse, TMAC, TRX protocol, RMAC, protocol, CMAC DMA;
   release reports to the host), the PCIe post-initialisation (all
   channels open), interrupts on. The error interrupt masks
   (enable_imr_ax) are left out: there is no system error recovery.
6. **PHY** (`RealtekWireless.Phy`, `RealtekWireless.PhyTables`): BB
   registers at 0x10000, RF registers directly (address bit 16) or
   through the serial interface; the BB reset around the BB table, the
   RF tables per path with the list of registers told to the firmware
   (`rtw89_fw_h2c_rf_reg`, H2C category 2 classes 8/9), the NCTL block
   and its table. The tables come from the firmware file's elements
   (formats 1 and 2), walked for the chip's RFE type and CV. The BB
   gain table (element 3) is kept, not written: LNA/TIA gains and RPL
   offsets per gain band and path (`rtw89_phy_config_bb_gain_ax`,
   `RealtekWireless.EfuseData`). Then, the RTL8852B only, what
   `rtw89_core_start` does after the tables: Bluetooth coexistence
   (`RealtekWireless.Coexistence`: the arbiter in Realtek mode, the WLAN's
   responses and beacons at high priority, the TRX masks, the antenna's
   control path and the grant forced to the WLAN - there is no time
   sharing with Bluetooth), `bb_sethw` (the RPL bases), the PHY status
   IEs and both RX paths (`RealtekWireless.ReceivePaths`), the TX power
   unit and references, the power trim from phycap (thermal and PA
   bias), the first channel (2.4 GHz channel 1) and PPDU status reports
   to the host.
7. **calibration** (`RealtekWireless.Calibration*`, rtw8852b_rfk.c):
   DPK init, RCK, DACK and RX DCK once; RX DCK, IQK, TSSI and DPK on
   every channel the station joins, TSSI's scan mode while the firmware
   scans; DPK tracking with the temperature.
8. **registered** (`RealtekWireless.Station`, `RealtekWireless.Scan`,
   `RealtekWireless.WlanAdapter`): the station role created
   (`rtw89_mac_vif_init`), the adapter registered with the 802.11 layer.

**Channels** (`RealtekWireless.Channel`, `RealtekWireless.ChannelPlan`):
`rtw8852bx_set_channel_mac/bb` and `rtw8852b_set_channel_rf` between
`set_channel_help`'s enter and leave (the scheduler paused through the
firmware's register messages, H2CREG `SCH_TX_EN`; PPDU status off; the
BB held in reset): the MAC's RF mode and subcarrier, the BB's band, SCO
compensation, CCK thresholds and filter, the LNA/TIA gain errors of the
band, the efuse's RX gain offsets and the RPL compensation, the
bandwidth and primary channel, the 5 MHz masks, the channel index; the
synthesizer (RF 0x18 with the LCK check and its three recoveries) and
the RX baseband filter of both paths. `RealtekWireless.ChannelPlan`
(pure) describes the channel as `rtw89_chan_create` does (primary
index, subband) and computes `rtw89_phy_get_txsc`,
`rtw89_encode_chan_idx` and the SCO compensation.

**Transmit power** (`RealtekWireless.TransmitPower`,
`RealtekWireless.PowerTables`): the firmware file's TX power elements
(9 by rate, 10/11 limits, 13/14 RU limits, 16 transmit shapes) are
chosen as `rtw89_fw_recognize_txpwr_from_elm` chooses them (the RFE
type's, else the default) and looked up where rtw89 copies them into
tables (the last matching entry wins); the by-rate words, rate offsets,
limits and RU limits of the channel are written as
`rtw89_phy_set_txpwr_byrate/offset/limit/limit_ru_ax` write them, for
the regulatory domains the REGD element (20) gives the efuse's
country, else worldwide (no SAR, no antenna gain, no 6 GHz
constraint), with the CCK transmit shape and the BB's references.

**Receiving the signal** (`RealtekWireless.PhyStatus`, pure): the PPDU
status reports after each PPDU (MAC info, users, RX counters, PLCP, the
PHY status header and its IEs) give the RSSI - IE00/IE01's RPL as the
885xB converts it - and IE01 the channel a frame came on.

**The station** (`RealtekWireless.Station`,
`RealtekWireless.CommandLayouts`): port 0's registers by network type
(`rtw89_mac_port_update`: TSF reset, beacon timing, BSSID fit and TSF
sync once linked), the MAC ID's DMAC/CMAC tables, role maintain, join
information, the address and BSSID CAM entry (version 0: our address,
the BSSID, the AID, hashes, the security CAM slots), the default CMAC
table; the association sends the association CMAC table (lowest RTS
rate of the band, HE padding), join information and the CAM with the
AID, and rate adaptation (`RealtekWireless.RateSelection`, pure: modes
and rate mask from the access point's HT/VHT/HE capabilities and the
agreed legacy rates, as `rtw89_phy_ra_sta_update`).

**Scans** (`RealtekWireless.Scan`) are the firmware's
(`rtw89_hw_scan_*` for AX): a probe request per band and SSID given as
an offloaded packet, the channel list in batches of 69 (45 ms a
channel, 105 ms passive/DFS with a 20 ms dwell; the operating channel
visited every 100 ms while associated), `H2C_FUNC_SCANOFLD`; the RX
filter takes every beacon and probe response meanwhile. The scan
reports (C2H class 1 function 9) give the channel entered, which is
the frequency frames are reported at, and the end of a batch: a worker
thread sends the next or ends the scan, tuning the operating channel
again.

**Frames** (`RealtekWireless.WlanAdapter`): management frames go on
B0MG (qsel 0x12) at the band's lowest rate with the hardware's
sequence numbers; data on ACH0 (qsel 0) with the 802.11 layer's
sequence number, the retry floor at the lowest rate. With a pairwise
key the driver writes the CCMP/GCMP header (packet number, key ID, as
rtw89's `IEEE80211_KEY_FLAG_GENERATE_IV`: this chip has no hardware
security header) and the hardware encrypts with the security CAM entry
and appends the MIC. Keys: pairwise in the address CAM's slot 0, group
keys 1-3 in slots 2-4, each with its security CAM entry (two for
256-bit keys); the IGTK/BIGTK stay with the layer. Received WLAN frames
lose their FCS (APPEND_FCS); decrypted ones are flagged Decrypted,
SecurityHeaderPresent and MicPresent (8 or 16 bytes) - no replay or BIP
flags: the 802.11 layer checks packet numbers. Frames wait (up to four,
20 ms) for their PPDU's status report to carry its signal.

The command channel (`RealtekWireless.Commands`): H2C packets with the
sequence number and a receive acknowledgement every fourth (as rtw89 on
the AX chips), optionally waiting a second for the done
acknowledgement (its status checked); C2H packets from the RX queue
dispatched, the acknowledgements counted, others logged.

`RealtekWireless.Descriptors` (pure) builds and reads the TX WD body
and info (v0, and the RTL8852C's v1 layout), the TX/RX buffer
descriptors, WP and address info, H2C/C2H headers, the RX descriptor
(short and long) and the release reports; `make-rtw89-layouts.py`
reads rtw89's headers and writes `WirelessTest.RealtekLayouts.inc`
(structure sizes, and for sample values the words rtw89's masks make),
which the host test checks the encoders and parsers against (it found
the RX descriptor's security-type field at the wrong bits).
`RealtekWireless.Device` holds the adapter's state and the register
accessors and log lines.

Options: `rtw89.disable=1` (leave the chips alone), `rtw89.poweron=0`
(only the firmware file is checked), `rtw89.stage=N`.

**Not done yet**, in the order they are needed (rtw89's files named):

- dynamic mechanisms: DIG, CFO tracking, EDCCA; the TX power domain
  from the user's or the access point's country (the efuse's is used:
  the 802.11 layer does not tell drivers the country);
- protected management frames sent by the station (deauthentication,
  SA query, action frames under MFP): the RTL8852B cannot encrypt
  management frames (rtw89's `hw_mgmt_tx_encrypt = false`, mac80211
  does it in software); the 802.11 layer has no software CCMP, so they
  go out unprotected;
- TX aggregation (A-MPDU sessions, `rtw89_core_tx_update_ampdu_info`),
  the RX BA CAM (the hardware makes dynamic entries), beacon filter and
  beacon-loss C2Hs (the layer times beacons), the general packets
  (null data, PS-Poll templates);
- the RTL8852A's channel set-up, TX power and calibrations
  (rtw8852a.c, rtw8852a_rfk.c: its own registers), then it registers
  like the RTL8852B;
- power save (ps.c, LPS H2C); system error recovery; the secure-boot
  (MSS) key choice (`__get_mssc_key_idx`);
- the RTL8852C (its power-on functions, AXI DMA, v1 ring registers,
  `fill_txdesc_v1`), the RTL8922AE (BE generation, header v1 firmware),
  AP mode through `TWirelessDriverExtensions`.

The host test parses linux-firmware's rtw89 files (every format of the
RTL8852A/B/C), checks the image selection and section walk, walks the
register tables, decodes a sample efuse, checks the descriptors against
rtw89's layouts, the DLE/HFC values and the download pieces; and the
station's parts: the channel description and indexes, the efuse's RX
gain/TSSI/thermal values and phycap trims, BB gain pairs and the file's
gain table, the PPDU status parse, the TX power words of
rtw8852b_fw-2.bin for RFE types 1 and 11 on channels 6, 36/40, 44/80
and 149 (against `make-rtw89-power.py`, which computes them as rtw89
does: elements copied into arrays, then read), the H2C encoders (role,
join, address CAM, CMAC fields, scan channel and offload, rate
adaptation, BA CAM) against the words rtw89's masks make
(`make-rtw89-layouts.py`), the security CAM entry and the rate masks.

### MediaTek Wi-Fi (mt76 connac2: MT7921, MT7922, MT7925)

`Drivers.MediatekWireless` and the `MediatekWireless.*` units
translate Linux's mt76 (BSD-3-Clause-Clear, MediaTek's notice kept in
each unit). The MT7921 and MT7922 are driven as stations, access
points and P2P devices; the MT7925 (connac3) gets its address map, the
ownership handshake, chip id and WFSYS reset only. **Untested on
hardware.**

| PCI ID (14c3:) | Part | Firmware (`/lib/firmware/mediatek/`) |
|---|---|---|
| 7961, 0608 | MT7921 (802.11ax) | `WIFI_MT7961_patch_mcu_1_2_hdr.bin`, `WIFI_RAM_CODE_MT7961_1.bin` |
| 7922, 0616 | MT7922 (802.11ax, 6 GHz) | `WIFI_MT7922_patch_mcu_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7922_1.bin` |
| 7925, 0717 | MT7925 (802.11be) | `mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `mt7925/WIFI_RAM_CODE_MT7925_1_1.bin` |

- `MediatekWireless.FirmwareFile`: the models; the ROM patch and the RAM
  code parsed (regions, download modes, versions); the MT7921 family's
  address map (fixed BAR windows, else the L1 remap window).
- `MediatekWireless.Device`: BAR 0 and chip addresses (the shared L1
  remap register under a spin lock), the LPCR ownership handshakes, the
  WFSYS reset, the WFDMA (mt7921_dma_init, mt792x_dma_enable: transmit
  rings 0 data, 16 firmware download, 17 commands; receive rings 0 and 4
  for events - before and after the download - and 2 for data; the
  prefetch windows; GLO_CFG; the host interrupt mask), interrupts (MSI-X
  or MSI, masked by the handler, acknowledged and unmasked by the
  deferred routine as mt792x_irq_tasklet does) and a 20 ms poll; the MCU
  channel - one command at a time, the answer matched by its sequence
  number (mt7921_mcu_parse_response), 3 s each; the data path's tokens
  (a page per frame: TXD and TXP, then the frame).
  `MediatekWireless.Rings`: the WFDMA rings (mt76's dma.c).
- `MediatekWireless.Messages`: the connac2 TXD, the classic and unified
  MCU headers, the RXD of events and answers, each answer's status.
- `MediatekWireless.Download`: NIC_POWER_CTRL, the patch semaphore,
  PATCH_START_REQ / TARGET_ADDRESS_LEN_REQ per region with its mode,
  4 KiB FW_SCATTER chunks on the download ring, PATCH_FINISH_REQ,
  FW_START_REQ with the override address, MT_CONN_ON_MISC's N9 ready.
- `MediatekWireless.BringUp`: normal mode, driver own, L0s off, the
  downloads (three tries with a WFSYS/WFDMA reset between), NIC
  capabilities (MAC address, streams, bands, 6 GHz), EFUSE_BUFFER_MODE,
  the MAC registers (receive lengths, WTBL counters, TMAC/RMAC/MIB/DMA,
  RCPI; hardware de-aggregation and receive header translation left off
  - the 802.11 layer takes 802.11 frames and does A-MSDUs), PROTECT_CTRL,
  MAC_INIT_CTRL, the channel domain ("00"), SET_RX_PATH, the radio LED,
  the station interface (DEV_INFO_UPDATE and the BSS's basic record),
  deep sleep ("KeepFullPwr").
- `MediatekWireless.Commands`: the MCU commands byte for byte
  (mt76_connac_mcu.c, mt7921/mcu.c): the channel domain and channel
  information, DEV_INFO and BSS records (basic, QoS, RLM, power save,
  beacon filter), station records with the WTBL request nested (basic,
  HT, VHT, PHY, RA, state; generic, RX, header translation, HT, VHT,
  SMPS), STA_REC_KEY_V2, the hardware scan request and its done event,
  ROC and its grant, SET_BSS_CONNECTED/ABORT, the receive filter, EDCA.
- `MediatekWireless.MacDescriptors`: the data path's TXD
  (mt76_connac2_mac_write_txwi for 802.11 frames: queue, WTBL index,
  header length, TID, a fixed basic rate for management and group
  frames, protect) and TXP; the RXD (groups, padding, channel,
  decryption, IV, the RCPI signal); the transmit-free report.
- `MediatekWireless.Station` (the 802.11 layer's routines): hardware
  scans (one set of probe elements: the 2.4 GHz rates when 2.4 GHz is
  scanned, else the OFDM rates, then the layer's elements), the
  scan-done event's country as `WirelessRegulatoryHint`; joining
  (CHANNEL_SWITCH, the access point's station record, remain-on-channel
  "join" before each authentication or association frame as
  mt7921_mgd_prepare_tx does, held until the port is authorized);
  association (CHANNEL_SWITCH to the width, the BSS with its RLM record,
  the access point's record with the HT/VHT capabilities both sides
  have, the BSS's own entry, the beacon filter, default EDCA
  parameters); keys on the access point's entry (the IGTK only as mt76
  gives it, BIP-CMAC-128 with the CCMP key kept for it; the layer checks
  BIP and beacon protection); received frames with their CCMP/GCMP
  header rebuilt from the RXD's IV so the layer checks packet numbers;
  beacon loss from the firmware (`CapabilityReportsBeaconLoss`).
- `MediatekWireless.HighEfficiency`: HE - the capabilities offered
  (mt7921_init_he_caps for a station: MAC/PHY bits, MCS maps for the
  chip's streams, the MT7922's 160 MHz, mt76_connac_gen_ppe_thresh's PPE
  thresholds; one element for every band, carrying both bands' width
  bits) and the 6 GHz band capabilities; the access point's element read
  and intersected (mac80211's he_cap for the station); STA_REC_HE,
  STA_REC_HE_V2 and STA_REC_HE_6G; the BSS's HE basic record and colour
  (from the access point's HE operation).
- `MediatekWireless.PowerTables`, `MediatekWireless.Country`: the CLC
  tables of the RAM code (a region of FW_TYPE_CLC not downloaded; the
  power table matching MT_EE_HW_TYPE's encapsulation, read with
  EFUSE_ACCESS), SET_CLC with the country's rules ("00" indoor when it
  has none; with CLC_CAP_EVT_EN the answer's UNII-4..8 bands, whose
  channels are then left out), the channel domain with the country's
  flags (NO_IR, RADAR), SET_RATE_TX_POWER in mt76's batches of 8
  channels with 161 rate limits each from the regulatory maximum (twice
  the dBm, at most 127: mt76_connac_mcu_build_sku without device tree
  tables) and the PSE read after each batch. The world at bring-up;
  before each scan and join the country in force (`Wireless.Regulatory`:
  the firmware's hint, the user's, the access point's) when it changed.
  No ACPI SAR tables, no SET_REGD_CH, the 6 GHz power type unset.
- `MediatekWireless.BlockAck`, `.BlockAckCommands`, `.Reorder`: receive
  block-ack - ADDBA requests and DELBAs from the access point are taken
  out of the received frames; the worker starts the TID's reorder buffer
  (mt76's agg-rx.c: holes, old frames, the window moved by frames beyond
  it and by block-ack requests, 100/40 ms timeouts checked every 20 ms
  while frames are held), tells the firmware (the WTBL's block-ack
  entry, then STA_REC_BA) and answers (window up to 64, A-MSDU in
  A-MPDU) or refuses (delayed block ack). Transmit sessions are not
  started yet: frames to the access point go unaggregated.
- `MediatekWireless.Worker`: a thread per adapter ("mt76-work"):
  block-ack requests, the reorder timeouts, runtime power management.
- `MediatekWireless.PowerManagement`: runtime power management (mt792x's
  pm) - after 83 ms without a command, a frame or an interrupt, with no
  frame in flight, scan or remain-on-channel, the chip is handed to the
  firmware (LPCR set own); a command wakes it first, a frame to send is
  refused until the worker has woken it (the layer is told to try
  again), an interrupt while asleep stays masked and wakes it; waking is
  LPCR clear own, the WFDMA set up again when the firmware flags it, the
  rings serviced. The deferred routine holds the service lock to its end
  so the chip is never handed over mid-service.
- `MediatekWireless.Suspend`, `.SuspendCommands`: suspend to RAM
  (mt7921_pci_suspend/resume) and Wake-on-WLAN - with a connection and
  `mt7921.wowlan=on|magic|disconnect` the firmware keeps it (suspend
  mode with the WoW DTIM; the WoW control waking PCIe on a magic packet,
  disconnection, beacon loss) and it goes on after waking; else it ends.
  Then the radio LED off, HIF_CTRL suspend, deep sleep, the WFDMA
  stopped, the chip the firmware's; resuming reverses it and sends the
  country again. No GTK rekey, ARP/NS offload or WoW patterns.
- `MediatekWireless.AccessPoint`, `.AccessPointCommands`:
  `TWirelessDriverExtensions` - SetMode (station, P2P client, AP, P2P GO:
  the BSS and peer records take mt76's connection types),
  StartAccessPoint (CHANNEL_SWITCH, the BSS active as AP/GO with its RLM
  record, SET_BSS_ABORT/CONNECTED, the BSS's own broadcast entry, the
  beacon offloaded behind its TXD on MT_LMAC_BCN0 with the TIM's
  position, EDCA), UpdateBeacon, AddStation (WTBL entries 2-17, the
  client's record with its HT/VHT), RemoveStation, RemainOnChannel (ROC
  of the remain-on-channel kind), SetChannel; frames and keys routed as
  an AP. Not done: HE for the AP's BSS, U-APSD (STA_REC_APPS), a GO's
  notice of absence (SET_P2P_OPPPS), the probe response offload.
- `MediatekWireless.Connac3Map`: the MT7925's address map
  (__mt7925_reg_addr: the fixed windows, the L1 window at 0x155024 /
  0x130000 for the 0x18, 0x70 and 0x7c ranges, the L2 window through
  0x120); chip registers go through it on the MT7925.
- Options: `mt7921.disable=1`, `mt7921.stage=1..5` (stop after the
  probe, the WFDMA, the ROM patch, the RAM code, the initialisation;
  nothing is registered before stage 5 completes), `mt7925.stage=1..2`
  (the probe, the WFSYS reset), `mt7921.powersave=off` (also no runtime
  power management), `mt7921.runtimepm=off`, `mt7921.ht=off`,
  `mt7921.vht=off`, `mt7921.he=off`, `mt7921.ap=off`,
  `mt7921.wowlan=on|magic|disconnect`, `mt7921.fwlog=1`.

The host test checks every message against mt76's own structure
layouts: `tools/WirelessTest/make-mt76-layouts.py` copies the
structures out of Linux's mt76 sources (the named ones from the
headers, the anonymous requests from the functions that build them),
compiles them and writes `WirelessTest.MediatekLayouts.inc`
(committed; run it again after a Linux update). The test also walks the
station record's TLV nesting, builds and parses TXD/TXP, RXDs and
transmit-free reports, and plans the downloads of linux-firmware's
files (each region's start command and chunks). This found and fixed a
scan request of the wrong size and the channel domain's and channel
information's layouts.

Later checks: the HE records and the BSS's HE request,
linux-firmware's CLC tables (both MT7922 power tables, the US and world
rules), SET_CLC, the CLC answer, the rate power batches, the block-ack
commands, the ADDBA/DELBA frames and the reorder buffer's cases, the
suspend commands, the beacon offload, a client's capabilities and the
MT7925's address map (878 checks with the other drivers').

Diagnostics for the risks seen in the code: the packets of each receive
ring are counted and logged after the ROM patch, after the RAM code, at
the bring-up's end and after an MCU timeout (which event ring the
firmware answers on before and after the download); the join's
remain-on-channel is logged when granted (after how long, for how long)
with the time left as each SAE commit and confirm goes out.

Not done yet: transmit block-ack sessions (ADDBA from the driver with
the hardware's sequence numbers), hardware A-MSDU de-aggregation and
receive header translation, ACPI SAR and SET_REGD_CH, GTK rekey/ARP
offload for Wake-on-WLAN, HE and U-APSD for the AP, a GO's NoA; the
MT7925 beyond its probe: its WFDMA layout (data ring 0, commands 15,
download 16, events on receive ring 0, data on 2, their interrupt bits,
mt792x_dma_prefetch's connac3 branch), the connac3 commands of
mt7925/mcu.c (NIC capabilities through UNI CHIP_CONFIG, the BSS/STA
records, keys, scans) and the connac3 TXD/RXD (mt76_connac3_mac.h). Its
downloads use the connac2 patch and RAM formats already done.

Qualcomm Atheros QCA9377/QCA6174 (ath10k): see [wireless-ath10k.md](wireless-ath10k.md).

### Realtek and MediaTek on real hardware

The Realtek driver registers the RTL8852BE as wlan0 (the RTL8852AE
stops after its PHY tables); the MediaTek driver runs the MT7921/MT7922
as a station. What to look for:

1. `make wifi-firmware` (the list has `rtw89/*` and `mediatek/*`), then
   the usual image. Boot the machine with the card.
2. Expected lines (RTL8852BE; the RTL8852AE alike with its own firmware
   name, image 1 and no secure-boot line variation). Each stage ends in
   `stage N (...) done`; boot with `rtw89.stage=N` to stop after one:

   ```
   [rtw89] 02:00.0 10ec:b852: Realtek RTL8852BE, chip version 1 (CV B), subsystem ....
   [rtw89] ... efuse 0x5EC: ff ff - no secure boot
   [rtw89] ... efuse: MAC address xx:xx:xx:xx:xx:xx, RFE type N
   [rtw89] ... efuse: thermal xx/xx, RX gain offsets programmed, power calibration done, thermal trim yes
   [firmware] loaded /lib/firmware/rtw89/rtw8852b_fw-2.bin, ... bytes
   [rtw89] ... firmware rtw89/rtw8852b_fw-2.bin: image 5 for CV 1, version 0.29.29.x, 3 sections, N elements
   [rtw89] ... register table 2: 1018 pairs, ... writes for RFE N   (and 3, 4 (RF path 0), 5 (RF path 1), 8)
   [rtw89] ... TX power tables for RFE N: by rate 1, limits 2.4/5 GHz 1/1, RU limits 1/1
   [rtw89] ... MAC powered on
   [rtw89] ... stage 1 (power-on) done
   [rtw89] ... stage 2 (DLE/HFC) done
   [rtw89] ... stage 3 (PCIe) done
   [rtw89] ... downloading the firmware: NNN pieces of up to 2020 bytes
   [rtw89] ... firmware running (attempt 1)
   [rtw89] ... stage 4 (firmware) done
   [rtw89] ... stage 5 (MAC) done
   [rtw89] ... PHY: BB table written, NNNN registers
   [rtw89] ... PHY: BB gain table written, NNN registers   (kept for the channels)
   [rtw89] ... PHY: RF table written, NNN registers        (twice: paths A and B)
   [rtw89] ... PHY: NCTL table written, NNN registers
   [rtw89] ... tuned to channel 1 (RF 0x18 path A 0x....., synthesizer locked)
   [rtw89] ... stage 6 (PHY) done
   [rtw89] ... up to the PHY tables: N interrupts, N C2H packets, N packets received so far
   [rtw89] ... calibration: ...                            (one line per calibration: RCK, DACK, RX DCK)
   [rtw89] ... stage 7 (calibration) done
   [rtw89] ... station role created (MAC ID 0, port 0, address CAM 0)
   [rtw89] ... stage 8 (registered) done
   ```

   Then `wifi scan` lists the networks around (the firmware scans: no
   per-channel lines), and joining one logs the channel's calibrations
   (IQK, TSSI, DPK per path) and

   ```
   [rtw89] ... associated, AID N, channel C at 20/40/80 MHz, rate mask 0x..., modes 0x12
   ```

   after which the wireless service's handshake and DHCP follow as on
   any adapter (`wifi status` shows the signal from the PPDU reports).

   What the lines tell: a failure names its step - "DLE: the WDE did
   not become ready", "PCIe: the DMA did not go idle", "firmware
   download: the H2C path did not become ready" / "the header was not
   taken" (the PCIe rings or the command channel), "download failed:
   WCPU_FW_CTRL ... (checksum failed / security check failed / image
   not for this chip version)" with the CPU's program counter, "MAC:
   the STA scheduler did not initialise", "PHY: the NCTL block did not
   answer", "H2C ... no done acknowledgement" (the firmware is not
   taking commands), "the firmware does not take register messages" /
   "did not pause the scheduler for the channel switch" (H2CREG),
   "RF: the synthesizer did not lock" (channel), "the firmware refused
   the station role", "scan: the firmware did not take the channel
   list" / "did not start the scan" / "did not take a probe request".
   The interrupt and C2H counts after stage 6 show whether interrupts
   arrive (0 interrupts but packets counted: the 20 ms poll is doing
   the work) and whether the firmware talks back. A scan that finds
   nothing while the C2H count grows points at the RX side (filters,
   PPDU status); found networks but no association points at the TX
   side (rates, TX power, calibration): send the `[rtw89]` lines of the
   attempt. `rtw89.stage=6` or `=7` leaves the adapter unregistered.

   MT7922:

   ```
   [mt76] 03:00.0 14c3:0616: MediaTek MT7922, subsystem ....
   [mt76] ... driver owns the chip; ASIC revision 0x79220010 (or similar)
   [mt76] ... WFDMA up: MSI, 256 data, 32 command, 16 download descriptors
   [mt76] ... ROM patch version 0x..., hardware/software 0x..., built ..., 1 regions
   [mt76] ... RAM code ____000000, built ..., chip 0x10 ECO 0, 6 regions
   [mt76] ... ROM patch downloaded: 1 regions, version 0x...
   [mt76] ... RAM code running: ____000000, built ...
   [mt76] ... after the ROM patch: packets on event ring 0 N, event ring WA 0, data ring 0; ...
   [mt76] ... after the RAM code: packets on event ring 0 N, event ring WA M, ...
   [mt76] ... MAC address xx:xx:xx:xx:xx:xx, 2 streams, bands 2.4 5 6 GHz, HE
   [mt76] ... CLC tables: 2 (power table for encapsulation N)
   [mt76] ... country 00 given to the firmware (CLC, channels, power limits)
   [mt76] ... ready: MediaTek MT7922, firmware ____000000
   [wireless] wlan0: MediaTek MT7922, address ...
   ```

   Then `wifi scan`, `wifi connect "NETWORK"` and `ping`, as for the
   Intel card. A join logs "joining on channel N", "remain-on-channel
   (join) granted after N ms ...", for WPA3 "SAE commit/confirm sent;
   remain-on-channel N ms left", "associated, AID ..., channel ..., width
   ... MHz, HE" and "key installed: pairwise/group"; then usually
   "block-ack session: TID 0, window 64" and, idle, "runtime power save: the
   chip was handed to the firmware while idle". With `mt7921.wowlan=on`,
   suspend and wake the machine: "Wake-on-WLAN armed", then "awake again".
   The MT7925 logs "driver owns the chip (connac3 map); ASIC revision
   0x7925...." (and with `mt7925.stage=2` "WFSYS reset done").
3. Send back the `[rtw89]` / `[mt76]` lines - above all the MAC address
   (compare it with the sticker or another OS: it checks the power-on,
   the efuse decode and, for MediaTek, the firmware's NIC capabilities),
   the RFE type, the chip version and revision, for Realtek the last
   `stage N ... done` line and the line after it (`rtw89.stage=N` stops
   after stage N), the calibration lines, the `associated` line, whether
   `wifi scan` lists networks with plausible signal, and any "did not
   complete", "did not answer", "handshake failed", "no answer to MCU
   command 0x...", "the WFDMA stayed busy", "refused" or "not granted"
   line. If the machine hangs at the driver, boot with
   `rtw89.poweron=0` (or `rtw89.disable=1`, `mt7921.disable=1`). For
   MediaTek, `mt7921.stage=1` stops after the probe, `2` after the
   WFDMA, `3` after the ROM patch, `4` after the RAM code and `5` before
   registering: the highest stage that still boots says where to look.
   `mt7921.powersave=off`, `mt7921.runtimepm=off`, `mt7921.he=off`,
   `mt7921.vht=off` and `mt7921.ap=off` take pieces out. Send the
   event-ring lines (which ring the answers came on) and the
   remain-on-channel/SAE lines above all.

### The wireless service and libwireless

`/bin/wireless` (`userland/system/wireless`, started by the service
manager: `/etc/services/wireless.service`) is the supplicant, written
for this system after wpa_supplicant's behaviour.

- **Choosing the security** of a network from its access point and the
  adapter: OWE where the AKM is 18; SAE (WPA3-Personal, MFP) where it
  is offered and a password is known, also on WPA2/WPA3 transition
  networks; PSK-SHA256, else PSK (WPA2-Personal); none for open
  networks; WPA2/WPA3-Enterprise (802.1X: AKM 1, 802.1X-SHA256 AKM 5,
  Suite B 192 AKM 12 with GCMP-256) where the profile has an EAP
  method; the FT form of the AKM (FT-PSK 4, FT-SAE 9, FT-802.1X 3) where
  the access point has a mobility domain. TKIP, WEP and WPA version 1
  are refused with a message.
- **WPA2/WPA3-Enterprise.** After association the service sends
  EAPOL-Start and answers the authenticator's EAP (`Wpa.EapPeer`):
  EAP-PEAP version 0 with EAP-MSCHAPv2 inside and the result TLV,
  EAP-TTLS with PAP or MS-CHAPv2 (the challenge from the tunnel's keys),
  EAP-TLS with a client certificate; the outer identity is the anonymous
  one when given. The TLS is libtls's, TLS 1.2 (its exporter gives the
  MSK: "client EAP encryption", "ttls keying material"), run on a thread
  of its own over EAP messages (`Wpa.TlsTunnel`): the server's
  certificate checked against the profile's CA certificate and its name
  against the profile's server name. PMK = the MSK's first 256 bits
  (384 for Suite B 192); the 4-way handshake follows. The profile keeps
  the method, identities, server name and the CA certificate, client
  certificate and key themselves (read from the files given when the
  network is joined), in the root-only networks file. `wifi connect SSID
  --eap peap|ttls|tls --identity NAME [--anonymous NAME] [--phase2
  mschapv2|pap] [--ca FILE] [--server-name NAME] [--cert FILE --key
  FILE]`; the Control Panel's Wi-Fi tab shows the method, identity,
  server and files for an enterprise network, the taskbar's popup the
  identity beside the password (PEAP). Written after wpa_supplicant's
  eap_peer (BSD). Not done: EAP over TLS 1.3 (RFC 9190/9427), PEAP's
  crypto binding, EAP-FAST/TEAP, smart cards.
- **Fast transition (802.11r).** The initial association to a network
  with a mobility domain carries the MDE; the access point's FTE names
  its R0KH-ID and R1KH-ID; PMK-R0 comes from the XXKey (the PSK, SAE's
  PMK or the MSK's second half), PMK-R1 from it, and the 4-way
  handshake's PTK from PMK-R1 (`Wpa.FastTransition`, after hostapd's
  wpa_common.c, BSD). Moving to another access point of the domain
  (`WirelessConnectFastTransition`): the kernel asks for FT
  authentication (algorithm 2, carried like SAE), the service sends
  RSNE (PMKR0Name), MDE and FTE (SNonce, R0KH-ID), derives PMK-R1 and
  the PTK from the answer, reassociates with an FTE whose MIC proves
  the PTK, checks the access point's MIC and takes the GTK and IGTK
  wrapped in its FTE: the keys go in with no 4-way handshake. Over the
  air only (over-the-DS FT action frames are not sent); FT with
  SAE-EXT-KEY and the SHA-384 FT AKMs are not done.
- **SAE** (`Wpa.Sae`, groups 19, 20 and 21 - P-256, P-384, P-521):
  hash to element when the access point's RSN extension offers it
  (status 126), else hunting and pecking (at least 40 rounds whatever
  finds the element); commit, confirm, KCK, PMK and PMKID; groups are
  tried in turn (one refused with status 77 is named in the rejected
  groups of the next commit, which salt the keyseed); a commit refused
  with status 76 goes again with the access point's anti-clogging token
  (raw, or in its container element with hash to element). SAE-EXT-KEY
  (AKM 24, chosen where offered with hash to element): the commit names
  the AKM, the PMK is as long as the group's hash (48 bytes on P-384, 64
  on P-521) and the 4-way handshake's MIC with it (HMAC-SHA384-192,
  HMAC-SHA512-256). Everything that touches the password or the secret
  scalars is constant time (`Crypto.SecretCurves` in libcryptography:
  fixed-width Montgomery arithmetic ending in masked subtractions,
  Fermat inverses, square roots and Legendre symbols by public
  exponents, masked selections, Renes-Costello-Batina complete addition,
  a Montgomery ladder over every bit of the order). Checked against IEEE
  802.11-2020 Annex J.10 and, for groups 20 and 21 and SAE-EXT-KEY,
  against `tools/WirelessTest/make-sae-vectors.py`, an independent
  Python model that checks itself against J.10 first. Parts derived
  from hostapd's `sae.c` (BSD).
  A network's password is stored only once the join worked; a network
  whose password was refused is not joined by itself again until the
  user asks.
- **OWE** (`Wpa.Owe`, RFC 8110, group 19): our DH element in the
  association request, the access point's from the response, PMK by
  HKDF-SHA256.
- **The 4-way and group handshakes** (`Wpa.Handshake`, `Wpa.EapolKeys`,
  `Wpa.Keys`): the PTK by PRF-SHA1 (PSK) or KDF-SHA256 (PSK-SHA256, SAE,
  OWE), MICs by HMAC-SHA1-128, AES-128-CMAC or HMAC-SHA256-128, the key
  data unwrapped with the KEK (AES key wrap); message 3 must repeat the
  ANonce and the RSN element of the beacon; GTK, IGTK (with the access
  point's group management cipher: BIP-CMAC-128/256, BIP-GMAC-128/256)
  and BIGTK installed with their sequence numbers; group rekeys answered.
  The EAPOL-Key MIC is 16 bytes, or 24/32 for the HMAC-SHA384/512 AKMs
  (SAE-EXT-KEY and OWE with long PMKs, 802.1X Suite B 192).
- **PMKSA caching**: an SAE PMK is kept 12 hours per access point and
  offered (open system, its PMKID in the RSN element); refused (status
  53), SAE runs again.
- **Stored networks**: `/etc/wireless/networks` (mode 600 in a 700
  folder: the passwords), one line each - SSID and password in
  hexadecimal, security, priority, flags (automatic, hidden) - and the
  country. Known networks are joined by themselves after a scan
  (highest priority, then strongest signal; hidden ones probed by
  name), joined again after losing them (pauses of 2, 4, 6... s, six
  times); a wrong password (an SAE confirm that does not match, a bad
  MIC in message 3, an access point that keeps sending message 1 or
  ends the handshake with reason 15) stops the retries.
- **The log**: joins on the System channel; authentication failures
  ("could not join "X": wrong password ...") on the Security channel.
- **Its port** "wireless" (`Sys.WirelessService`): connect, disconnect,
  scan, radio, status (with why the last attempt failed) and the profile
  list for anyone at the machine; forgetting a network, changing a
  profile and the country for root or an administrator's password.
  Passwords never come back out.

libwireless (`userland/lib/wireless`, `libwireless.so`) holds the
`Wpa.*` units for both sides, so the simulated access points use the
same code from the other end. libcryptography gained PBKDF2, AES key
wrap, AES-CMAC and `ReduceModulo`.

The network service treats `wlan0` like any interface: its section in
`/etc/settings/Network.settings` (DHCP by default) applies when the
link (the authorized port) comes up.

### The simulated radio and wifisim

With the boot option `simradio`, `Drivers.SimulatedRadio` registers a
station adapter ("Simulated radio", 02:00:00:00:01:00, 2.4/5/6 GHz,
HT/VHT/HE, SAE and MFP capable) and a medium shared with up to eight
access points played by a user-mode program through the simulator
requests (add, remove, transmit, keys, signal) and the simulator's
event queue. The station hears an access point's beacons and probe
responses while it scans that channel or is joined to it, its other
frames when joined; its probe requests go to every access point on the
channels scanned. The radio stands in for hardware crypto: once keys
are installed a data frame passes only if the receiver holds the same
key (pairwise, or the group key), so each side's handshake is checked
against the other's on every frame. It has a multicast filter as the
firmware has (`SetMulticastFilter`): once the stack gave its group
addresses, group-addressed data to any other group than those and
broadcast is dropped (all pass before that, or when the stack asks for
all), so a group the stack forgets to hand the driver is lost in QEMU
as on the AX210.

`wifisim` (`userland/tests/wifisim`) plays the access points:
`wifisim "ssid=Home,security=wpa3,password=...,channel=36,signal=-55"
...` with security open, owe, wpa2, wpa3 or transition, `hidden=1`,
`h2e=0`, `subnet=N`. It sends beacons, answers probes (hidden ones only
by name), open system and SAE authentication, association (checking the
RSN element, answering OWE), runs the access point's side of the 4-way
handshake with libwireless, gives the keys to the radio, and is a
router for 192.168.N.0/24 (ARP, ping, DHCP handing out .100) - one
router per SSID, so roaming keeps the address. Its IPv6 side
(`WifiSim.Ipv6Router`) advertises 2001:db8:0:N::/64 (on the link and
for SLAAC, no DHCPv6) from fe80::ff:fe00:99NN when solicited, answers
neighbour solicitations for its addresses, ping to 2001:db8:0:N::1 and
to 2001:db8:ffff::1 (a host beyond it, through the default route) and
TCP to port 7 (an echo service). It learns a station's address only
from the advertisement that answers its own multicast solicitation to
the address's solicited-node group, never from the station's own
solicitations, so every answer it sends depends on the station's
multicast filter holding that group. Lines in
`/tmp/wifisim.control` change it while it runs: `signal N DBM`, `remove
N`, `deauth N`.

### Statistics

`wifi stats` prints the adapter's counters (`WirelessGetStatistics`,
`Sys.WirelessStatistics`), and the wireless service logs them as one
line ("statistics (connected): ...", at information level through the
system log: on its standard output the words "failed" and "errors"
made the service manager file it as an error) every 30 seconds while
connected, and when the connection ends. Read them from the radio up:

- driver `received unicast data` grows: unicast frames reach the host;
  if not, the firmware is not passing them (station, key, filters).
- driver drops: `bad MIC` (the pairwise key is wrong in the firmware),
  `unknown security`, `duplicates`, the reorder buffer's `dropped`,
  `held now` stuck above 0 with no `frame releases` (a hole the
  firmware never releases).
- layer `handed to the stack` against `replays` and `not decrypted`:
  frames the driver passed up that the packet numbers or the keys
  stopped (the December 2026 padding bug showed as replays growing
  with every unicast frame).
- layer `dropped: unprotected with a key in place` (mac80211's
  ieee80211_drop_unencrypted) and `EAPOL to another address`
  (ieee80211_frame_allowed); `fragments: frames put together,
  fragments refused` (Wireless.Defragment: a lost or out-of-order
  fragment, a packet number not one above the last, a group-addressed
  fragment, or one older than 2 seconds).
- ARP `requests sent` with `replies received` 0 and `unanswered`
  growing: nothing comes back from the router (look at the lines
  above); replies received but no traffic: above IP.
- driver `multicast filter: N group addresses (given to the hardware M
  times)`: what MCAST_FILTER_CMD last gave the firmware ("every group
  passes" when the stack asked for all, gave more than 64, or none
  yet). It must match the stack's filter on the MLD line: all-nodes,
  all-hosts, the solicited-node group of every IPv6 address and the
  groups programs joined.
- IPv6 neighbor discovery: `solicitations received` 0 while IPv6
  traffic goes out means the router's solicitations for our addresses
  (to their solicited-node groups) never arrive (the filter); our own
  `solicitations sent` with `advertisements received` and `unanswered`
  say whether the router answers us; `MLD: reports sent` that the
  groups were announced. `ndp -s` shows the same per interface.
- transmit: layer `unicast sent` and driver `data handed over` against
  `acknowledged` and `failed (last status 0x..)` (iwl_tx_status: 0x01
  success, 0x8x failures such as 0x83 too many retries) and aggregates
  acknowledged from the compressed BA.

### Capturing the data path

For a fault that only shows on real hardware, the Intel driver can keep
a capture of its data path (`IntelWireless.Capture`), off by default:
`wifi capture on` (or `iwl.capture=on` on the kernel command line, to
catch the join from boot) starts it, `wifi capture save [FILE]` writes
it, by default to `FreePascalOS/logs/wifi-capture-DATE.bin` on the boot
volume (else `/var/log`), and `wifi capture off` stops it. It needs
root. It keeps, in a 96 KiB buffer, every RX MPDU's descriptor with the
first 64 bytes of its frame, and the first 128 bytes of TX responses,
compressed BA notifications, frame and BAR releases and command errors;
when the buffer is full further packets are counted, not kept. Keys
are not in it, but frame headers and the first bytes of data are, so
treat a capture like a packet trace.

The file: "IWLCAP01", a 32-bit version (1) and record count, then
records of a 16-byte header (u16 record bytes, group, command, u16
sequence, u16 packet length, u32 milliseconds since boot, u32 reserved)
and the kept bytes. `tools/WirelessTest/WirelessTest.IntelCapture.pas`
replays a capture through the driver's own receive checks
(`IntelWireless.MpduChecks`, the part of iwl_mvm_rx_mpdu_mq up to the
frame mac80211 gets) and the TX response and BA decoders; `make
wireless-test` replays `tools/WirelessTest/captures/intel-sample.bin`,
built from the iwlwifi layouts by `make-intel-capture-sample.py`. To
look at a capture from a machine, call `ReplayCaptureFile` on it from
the test. The audit of the data path against Linux is in
[wireless-intel-audit.md](wireless-intel-audit.md).

### The programs

- `wifi` (`userland/commands/networking/wifi.pas`): `status`,
  `adapters`, `scan`, `list` (SSID, BSSID, signal with bars, security,
  band, channel, standard), `connect SSID [PASSWORD] [--hidden] [--once]
  [--no-auto] [--security ...]` (asks for the password when the network
  needs one and none is stored, then follows the join), `disconnect`,
  `forget`, `networks`, `country [XX]`, `radio on|off` (rfkill),
  `regulatory`, `stats` (the counters, see Statistics), `capture
  on|off|save [FILE]` (see Capturing the data path); `-i wlanN`
  chooses the adapter.
- The Control Panel's Network page has a Wi-Fi tab
  (`ControlPanel.WirelessTab`): the radio, the networks (signal,
  security, band and channel), joining with a password and "Connect
  automatically", disconnecting, forgetting, and the connection's
  properties (access point, band, channel and width, standard, security,
  link rate, signal, address).
- The taskbar shows a Wi-Fi icon while there is an adapter
  (`Desktop.WirelessIndicator`, notification icon 3): bars of signal, a
  grey fan with dots while joining, crossed out with the radio off; its
  tooltip names the network and the signal; a failed join is told in a
  balloon. A click opens `Desktop.WirelessPopup`: the radio switch, the
  networks (bars, name, "Secured, WPA3-Personal - 5 GHz", the joined one
  first and marked Connected), a password box and "Connect
  automatically" for the chosen network, Connect or Disconnect, and the
  Control Panel's network settings. It asks for a scan as it opens and,
  until the user picks a network or types, opens again each time the
  scan has found more networks than it shows (12 s at most). The pictures are drawn by the shell
  (`Desktop.SmallPictures`; theme icons `status-wireless-*` replace them
  when a theme has them).

### Tests

- `make wireless-test` (host, part of `make test`): PBKDF2 (802.11 J.4,
  RFC 6070), AES key wrap (RFC 3394), AES-CMAC (RFC 4493), PRF-SHA1
  (802.11 J.3), the 4-way handshake between libwireless's station and
  access point for PSK, PSK-SHA256, SAE and OWE AKMs (IGTK too) and a
  wrong password, SAE against IEEE 802.11-2020 Annex J.10 (commit, KCK,
  PMK, PMKID, the H2E password element) and both sides agreeing (both
  derivations, a wrong password failing the confirm), OWE, the kernel's
  channels, elements of a beacon (RSN, RSNXE, HT, country, WMM, a
  reduced neighbour report), data frames to and from Ethernet (A-MSDU),
  the BSS table's choice and expiry, the regulatory table, and the Intel
  driver's firmware files (below).
- `scripts/test-wireless.py` (`make wireless-qemu-test`, part of `make
  test`): boots with `simradio`, starts wifisim with eight access points
  and drives everything with `wifi` on the serial console: the adapter,
  a scan with the security of each network and the hidden one unnamed,
  joining open, WPA2, WPA3 (H2E), transition (hunting and pecking), OWE
  and hidden networks with an address by DHCP and a ping to the router,
  wrong WPA2 and WPA3 passwords (and the Security channel), roaming on
  signal (reassociation and a new handshake, the address kept) and on
  beacon loss, the stored networks root only, forgetting, the radio off
  and on. `WIRELESS_TEST_ONLY=SSID,...` limits the joins. After the
  WPA2 join `wifi stats` must show unicast frames handed to the stack
  and sent, no replays and nothing undecrypted, and ARP replies from
  the router received; then IPv6 on it: a SLAAC address in
  2001:db8:0:48::/64, `ping -6` to the router and to the host beyond
  it, `nc` over TCP to the router's echo port, the router's
  solicitations for the global addresses answered, `ndp -s` showing
  solicitations received, and the stack's and the driver's multicast
  filters equal with the solicited-node groups in them.
- `WirelessTest.IntelReceive` (in `make wireless-test`): the RX MPDU
  descriptor's offsets and status bits, the TX flags and statuses
  against iwlwifi's headers, the padding after the IV (the CCMP header
  read back intact; the old cut shown to break it), the MIC/CRC trim,
  the security status cases, the duplicate check and A-MSDU subframes,
  the same packet number allowed once for a later subframe, the reorder
  buffer (in order, held behind a hole, the frame release of the
  firmware's timer, an old frame, a lagging NSSN, A-MSDU subframes, a
  BAR's release, the pool overflowing), and the bytes of the pairwise
  SEC_KEY_CMD, SCD_QUEUE_CONFIG_CMD of the data TID and the TX_CMD of a
  unicast QoS data frame.
- Screenshots: `docs/screenshots/plans/wifi.json` (`wifi-popup.png`,
  `wifi-control-panel.png`: the pop-up and the Control Panel's Wi-Fi
  tab on wifisim's networks, boot options `autologin=user simradio`).

### Limits

Not done (see TODO.md): WPA2/WPA3-Enterprise (802.1X/EAP: PEAP,
EAP-TTLS, EAP-TLS with libtls), fast transition (802.11r), SAE groups
other than 19, SAE-PK, anti-clogging tokens, WEP/TKIP (refused), the
replay counters of received frames checked in software (left to the
hardware), BIP checked in software, constant-time big number
arithmetic for SAE, several adapters at once in the taskbar and Control
Panel (the first is shown), Wi-Fi Direct, access point mode.
