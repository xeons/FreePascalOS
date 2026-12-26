{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  Intel I225 and I226 Ethernet (Linux 7.3.7): the MAC (igc_mac.c), the
  PHY (igc_phy.c: MDIC and the GPY's MMD access, reset, the
  autonegotiation with the 2.5G advertisement, forced speeds, the link),
  EEE and LTR (igc_i225.c's igc_set_eee_i225 and igc_set_ltr_i225) and
  the board's routines (igc_base.c: igc_get_invariants_base, reset,
  init_hw, the copper link set-up, the receive FIFO flush).

  Linux reaches these through hw->mac.ops and hw->phy.ops; igc has one
  board (igc_base_info), so each op is called directly here. Pure, like
  Drivers.Igc.Hardware.
}
unit Drivers.Igc.Mac;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Igc.Registers,
  Drivers.Igc.Hardware;

{ igc_mac.c. }
function IgcDisablePcieMaster(var Hardware: TIgcHardware): LongInt;
procedure IgcInitializeReceiveAddresses(var Hardware: TIgcHardware; RarCount: Word);
function IgcSetupLink(var Hardware: TIgcHardware): LongInt;
function IgcForceMacFlowControl(var Hardware: TIgcHardware): LongInt;
procedure IgcClearHardwareCountersBase(var Hardware: TIgcHardware);
procedure IgcRarSet(var Hardware: TIgcHardware; const Address: array of Byte; Index: LongWord);
function IgcCheckForCopperLink(var Hardware: TIgcHardware): LongInt;
procedure IgcConfigureCollisionDistance(var Hardware: TIgcHardware);
function IgcConfigureFlowControlAfterLinkUp(var Hardware: TIgcHardware): LongInt;
function IgcGetAutoReadDone(var Hardware: TIgcHardware): LongInt;
function IgcGetSpeedAndDuplex(var Hardware: TIgcHardware; out Speed, Duplex: Word): LongInt;
function IgcEnableManageabilityPassThrough(var Hardware: TIgcHardware): Boolean;
{ igc_update_mc_addr_list: Count addresses of six bytes at Addresses. }
procedure IgcUpdateMulticastAddressList(var Hardware: TIgcHardware; Addresses: PByte; Count: LongWord);

{ igc_phy.c. }
function IgcCheckResetBlock(var Hardware: TIgcHardware): LongInt;
function IgcGetPhyId(var Hardware: TIgcHardware): LongInt;
function IgcPhyHasLink(var Hardware: TIgcHardware; Iterations, IntervalMicroseconds: LongWord;
  out Success: Boolean): LongInt;
procedure IgcPowerUpPhyCopper(var Hardware: TIgcHardware);
procedure IgcPowerDownPhyCopper(var Hardware: TIgcHardware);
procedure IgcCheckDownshift(var Hardware: TIgcHardware);
function IgcPhyHardwareReset(var Hardware: TIgcHardware): LongInt;
function IgcSetupCopperLink(var Hardware: TIgcHardware): LongInt;
{ igc_read_phy_reg_gpy, igc_write_phy_reg_gpy (phy.ops.read_reg and
  write_reg): an MMD address in bits 16 and up (GPY_MMD_MASK) goes
  through the MMD access registers. }
function IgcReadPhyRegister(var Hardware: TIgcHardware; Offset: LongWord; out Data: Word): LongInt;
function IgcWritePhyRegister(var Hardware: TIgcHardware; Offset: LongWord; Data: Word): LongInt;
{ igc_read_phy_fw_version: the GPY's firmware version word. }
function IgcReadPhyFirmwareVersion(var Hardware: TIgcHardware): Word;
function IgcForceSpeedDuplex(var Hardware: TIgcHardware): LongInt;

{ igc_i225.c. }
function IgcSetEeeI225(var Hardware: TIgcHardware; Advertise2500, Advertise1000, Advertise100: Boolean): LongInt;
function IgcSetLtrI225(var Hardware: TIgcHardware; Link: Boolean): LongInt;

{ igc_base.c. }
function IgcGetInvariantsBase(var Hardware: TIgcHardware): LongInt;
function IgcResetHardwareBase(var Hardware: TIgcHardware): LongInt;
function IgcInitializeHardwareBase(var Hardware: TIgcHardware): LongInt;
procedure IgcPowerDownPhyCopperBase(var Hardware: TIgcHardware);
procedure IgcReceiveFifoFlushBase(var Hardware: TIgcHardware);
function IgcIsDeviceIdI225(DeviceId: Word): Boolean;
function IgcIsDeviceIdI226(DeviceId: Word): Boolean;
{ Every ID of igc_main.c's igc_pci_tbl (igc_get_invariants_base's
  list). }
function IgcIsKnownDeviceId(DeviceId: Word): Boolean;

implementation

uses
  Runtime.Memory;

{ igc_setup_copper_link_base (mac.ops.setup_physical_interface). }
function SetupCopperLinkBase(var Hardware: TIgcHardware): LongInt; forward;

{ --- igc_mac.c ---------------------------------------------------------------- }

function IgcDisablePcieMaster(var Hardware: TIgcHardware): LongInt;
var
  Timeout: LongInt;
  Control: LongWord;
begin
  Timeout := MasterDisableTimeout;
  Control := IgcRead(Hardware, IgcCtrl);
  Control := Control or IgcCtrlGioMasterDisable;
  IgcWrite(Hardware, IgcCtrl, Control);
  while Timeout <> 0 do
  begin
    if (IgcRead(Hardware, IgcStatus) and IgcStatusGioMasterEnable) = 0 then
      Break;
    IgcWait(Hardware, IgcWaitSleepRange, 2000, 3000);
    Dec(Timeout);
  end;
  if Timeout = 0 then
    Exit(-IgcErrMasterRequestsPending);
  Result := 0;
end;

procedure IgcInitializeReceiveAddresses(var Hardware: TIgcHardware; RarCount: Word);
const
  Zero: array[0..5] of Byte = (0, 0, 0, 0, 0, 0);
var
  Index: Integer;
begin
  { Setup the receive address. }
  IgcRarSet(Hardware, Hardware.Mac.Address, 0);
  { Zero out the other (rar_entry_count - 1) receive addresses. }
  for Index := 1 to Integer(RarCount) - 1 do
    IgcRarSet(Hardware, Zero, Index);
end;

{ igc_set_fc_watermarks. }
function SetFlowControlWatermarks(var Hardware: TIgcHardware): LongInt;
var
  Fcrtl: LongWord;
  Fcrth: LongWord;
begin
  Fcrtl := 0;
  Fcrth := 0;
  { Set the flow control receive threshold registers. Normally, these
    registers will be set to a default threshold that may be adjusted
    later by the driver's runtime code. However, if the ability to
    transmit pause frames is not enabled, then these registers will be
    set to 0. }
  if (Ord(Hardware.FlowControl.CurrentMode) and Ord(IgcFcTxPause)) <> 0 then
  begin
    { We need to set up the Receive Threshold high and low water marks
      as well as (optionally) enabling the transmission of XON frames. }
    Fcrtl := Hardware.FlowControl.LowWater;
    if Hardware.FlowControl.SendXon then
      Fcrtl := Fcrtl or IgcFcrtlXone;
    Fcrth := Hardware.FlowControl.HighWater;
  end;
  IgcWrite(Hardware, IgcFcrtl, Fcrtl);
  IgcWrite(Hardware, IgcFcrth, Fcrth);
  Result := 0;
end;

function IgcSetupLink(var Hardware: TIgcHardware): LongInt;
begin
  Result := 0;
  { In the case of the phy reset being blocked, we already have a link.
    We do not need to set it up again. }
  if IgcCheckResetBlock(Hardware) <> 0 then
    Exit;
  { If requested flow control is set to default, set flow control to
    both 'rx' and 'tx' pause frames. }
  if Hardware.FlowControl.RequestedMode = IgcFcDefault then
    Hardware.FlowControl.RequestedMode := IgcFcFull;
  { We want to save off the original Flow Control configuration just in
    case we get disconnected and then reconnected into a different hub
    or switch with different Flow Control capabilities. }
  Hardware.FlowControl.CurrentMode := Hardware.FlowControl.RequestedMode;
  { Call the necessary media_type subroutine to configure the link. }
  Result := SetupCopperLinkBase(Hardware);
  if Result <> 0 then
    Exit;
  { Initialize the flow control address, type, and PAUSE timer
    registers to their default values. This is done even if flow
    control is disabled, because it does not hurt anything to
    initialize these registers. }
  IgcWrite(Hardware, IgcFct, FlowControlType);
  IgcWrite(Hardware, IgcFcah, FlowControlAddressHigh);
  IgcWrite(Hardware, IgcFcal, FlowControlAddressLow);
  IgcWrite(Hardware, IgcFcttv, Hardware.FlowControl.PauseTime);
  Result := SetFlowControlWatermarks(Hardware);
end;

function IgcForceMacFlowControl(var Hardware: TIgcHardware): LongInt;
var
  Control: LongWord;
begin
  Control := IgcRead(Hardware, IgcCtrl);
  { Because we didn't get link via the internal auto-negotiation
    mechanism, we have to force flow control by writing CTRL.TFCE and
    CTRL.RFCE as the configuration asks. }
  case Hardware.FlowControl.CurrentMode of
    IgcFcNone:
      Control := Control and not (IgcCtrlTfce or IgcCtrlRfce);
    IgcFcRxPause:
      begin
        Control := Control and not IgcCtrlTfce;
        Control := Control or IgcCtrlRfce;
      end;
    IgcFcTxPause:
      begin
        Control := Control and not IgcCtrlRfce;
        Control := Control or IgcCtrlTfce;
      end;
    IgcFcFull:
      Control := Control or IgcCtrlTfce or IgcCtrlRfce;
  else
    Exit(-IgcErrConfig);
  end;
  IgcWrite(Hardware, IgcCtrl, Control);
  Result := 0;
end;

procedure IgcClearHardwareCountersBase(var Hardware: TIgcHardware);
const
  Counters: array[0..65] of LongWord = (IgcCrcerrs, IgcMpc, IgcScc, IgcEcol, IgcMcc, IgcLatecol, IgcColc,
    IgcRerc, IgcDc, IgcRlec, IgcXonrxc, IgcXontxc, IgcXoffrxc, IgcXofftxc, IgcFcruc, IgcGprc, IgcBprc, IgcMprc,
    IgcGptc, IgcGorcl, IgcGorch, IgcGotcl, IgcGotch, IgcRnbc, IgcRuc, IgcRfc, IgcRoc, IgcRjc, IgcTorl, IgcTorh,
    IgcTotl, IgcToth, IgcTpr, IgcTpt, IgcMptc, IgcBptc, IgcPrc64, IgcPrc127, IgcPrc255, IgcPrc511,
    IgcPrc1023, IgcPrc1522, IgcPtc64, IgcPtc127, IgcPtc255, IgcPtc511, IgcPtc1023, IgcPtc1522, IgcAlgnerrc,
    IgcRxerrc, IgcTncrs, IgcHtdpmc, IgcTsctc, IgcMgtprc, IgcMgtpdc, IgcMgtptc, IgcIac, IgcRpthc, IgcTlpic,
    IgcRlpic, IgcHgptc, IgcRxdmtc, IgcHgorcl, IgcHgorch, IgcHgotcl, IgcHgotch);
var
  Index: Integer;
begin
  for Index := Low(Counters) to High(Counters) do
    IgcRead(Hardware, Counters[Index]);
  IgcRead(Hardware, IgcLenerrs);
end;

procedure IgcRarSet(var Hardware: TIgcHardware; const Address: array of Byte; Index: LongWord);
var
  RarLow: LongWord;
  RarHigh: LongWord;
begin
  { HW expects these in little endian so we reverse the byte order from
    network order (big endian) to little endian. }
  RarLow := LongWord(Address[0]) or (LongWord(Address[1]) shl 8) or (LongWord(Address[2]) shl 16) or
    (LongWord(Address[3]) shl 24);
  RarHigh := LongWord(Address[4]) or (LongWord(Address[5]) shl 8);
  { If MAC address zero, no need to set the AV bit. }
  if (RarLow <> 0) or (RarHigh <> 0) then
    RarHigh := RarHigh or IgcRahAv;
  { Some bridges will combine consecutive 32-bit writes into a single
    burst write, which will malfunction on some parts. The flushes avoid
    this. }
  IgcWrite(Hardware, IgcRal(Index), RarLow);
  IgcFlush(Hardware);
  IgcWrite(Hardware, IgcRah(Index), RarHigh);
  IgcFlush(Hardware);
end;

function IgcCheckForCopperLink(var Hardware: TIgcHardware): LongInt;
var
  Link: Boolean;
begin
  Link := False;
  Result := 0;
  { We only want to go out to the PHY registers to see if Auto-Neg has
    completed and/or if our link status has changed. The get_link_status
    flag is set upon receiving a Link Status Change or Rx Sequence
    Error interrupt. }
  if Hardware.Mac.GetLinkStatus then
  begin
    { First we want to see if the MII Status Register reports link. If
      so, then we want to get the current speed/duplex of the PHY. }
    Result := IgcPhyHasLink(Hardware, 1, 0, Link);
    if (Result = 0) and Link then
    begin
      Hardware.Mac.GetLinkStatus := False;
      { Check if there was DownShift, must be checked immediately after
        link-up. }
      IgcCheckDownshift(Hardware);
      { We have a M88E1000 PHY and Auto-Neg is enabled. If we have a
        link, configure the collision distance and flow control. }
      IgcConfigureCollisionDistance(Hardware);
      IgcConfigureFlowControlAfterLinkUp(Hardware);
    end;
  end;
  { Now that we are aware of our link settings, we can set the LTR
    thresholds. }
  Result := IgcSetLtrI225(Hardware, Link);
end;

procedure IgcConfigureCollisionDistance(var Hardware: TIgcHardware);
var
  Tctl: LongWord;
begin
  Tctl := IgcRead(Hardware, IgcTctl);
  Tctl := Tctl and not IgcTctlCold;
  Tctl := Tctl or (IgcCollisionDistance shl IgcColdShift);
  IgcWrite(Hardware, IgcTctl, Tctl);
  IgcFlush(Hardware);
end;

function IgcConfigureFlowControlAfterLinkUp(var Hardware: TIgcHardware): LongInt;
var
  MiiStatus: Word;
  NwayAdvertisement: Word;
  NwayPartnerAbility: Word;
  Speed: Word;
  Duplex: Word;
begin
  { In auto-neg, we need to check and see if Auto-Neg has completed,
    and if so, how the PHY and link partner have flow control
    configured; forced links set flow control by hand. }
  if Hardware.Mac.AutonegEnabled then
  begin
    { Read the MII Status Register and check to see if AutoNeg has
      completed. We read this twice because this reg has some "sticky"
      (latched) bits. }
    Result := IgcReadPhyRegister(Hardware, PhyStatus, MiiStatus);
    if Result <> 0 then
      Exit;
    Result := IgcReadPhyRegister(Hardware, PhyStatus, MiiStatus);
    if Result <> 0 then
      Exit;
    if (MiiStatus and MiiSrAutonegComplete) = 0 then
      Exit;
    { The AutoNeg process has completed, so we now need to read both the
      Auto Negotiation Advertisement Register (Address 4) and the Auto
      Negotiation Base Page Ability Register (Address 5) to determine
      how flow control was negotiated. }
    Result := IgcReadPhyRegister(Hardware, PhyAutonegAdv, NwayAdvertisement);
    if Result <> 0 then
      Exit;
    Result := IgcReadPhyRegister(Hardware, PhyLpAbility, NwayPartnerAbility);
    if Result <> 0 then
      Exit;
    { Two bits in the Auto Negotiation Advertisement Register (Address 4)
      and two bits in the Auto Negotiation Base Page Ability Register
      (Address 5) determine flow control for both the PHY and the link
      partner (IEEE 802.3, Annex 28B). }
    if ((NwayAdvertisement and NwayArPause) <> 0) and ((NwayPartnerAbility and NwayLparPause) <> 0) then
    begin
      { Now we need to check if the user selected RX ONLY of pause
        frames. In this case, we had to advertise FULL flow control
        because we could not advertise RX ONLY. Hence, we must now check
        to see if we need to turn OFF the TRANSMISSION of PAUSE
        frames. }
      if Hardware.FlowControl.RequestedMode = IgcFcFull then
        Hardware.FlowControl.CurrentMode := IgcFcFull
      else
        Hardware.FlowControl.CurrentMode := IgcFcRxPause;
    end
    { For receiving PAUSE frames ONLY. }
    else if ((NwayAdvertisement and NwayArPause) = 0) and ((NwayAdvertisement and NwayArAsmDir) <> 0) and
      ((NwayPartnerAbility and NwayLparPause) <> 0) and ((NwayPartnerAbility and NwayLparAsmDir) <> 0) then
      Hardware.FlowControl.CurrentMode := IgcFcTxPause
    { For transmitting PAUSE frames ONLY. }
    else if ((NwayAdvertisement and NwayArPause) <> 0) and ((NwayAdvertisement and NwayArAsmDir) <> 0) and
      ((NwayPartnerAbility and NwayLparPause) = 0) and ((NwayPartnerAbility and NwayLparAsmDir) <> 0) then
      Hardware.FlowControl.CurrentMode := IgcFcRxPause
    { Per the IEEE spec, at this point flow control should be disabled.
      However, we want to consider that we could be connected to a
      legacy switch that doesn't advertise desired flow control, but can
      be forced on the link partner. So if we advertised no flow
      control, that is what we will resolve to. If we advertised some
      kind of receive capability (Rx Pause Only or Full Flow Control)
      and the link partner advertised none, we will configure ourselves
      to enable Rx Flow Control only. }
    else if (Hardware.FlowControl.RequestedMode = IgcFcNone) or
      (Hardware.FlowControl.RequestedMode = IgcFcTxPause) or Hardware.FlowControl.StrictIeee then
      Hardware.FlowControl.CurrentMode := IgcFcNone
    else
      Hardware.FlowControl.CurrentMode := IgcFcRxPause;
    { Now we do one more check: if we are in half duplex, then we must
      disable flow control as the IEEE spec says we're not supposed to
      do flow control in half duplex. }
    Result := IgcGetSpeedAndDuplex(Hardware, Speed, Duplex);
    if Result <> 0 then
      Exit;
    if Duplex = HalfDuplex then
      Hardware.FlowControl.CurrentMode := IgcFcNone;
  end
  else if (Hardware.Mac.ForcedSpeedDuplex = IgcForced10H) or (Hardware.Mac.ForcedSpeedDuplex = IgcForced100H) then
    Hardware.FlowControl.CurrentMode := IgcFcNone;
  { Now we call a subroutine to actually force the MAC controller to
    use the correct flow control settings. }
  Result := IgcForceMacFlowControl(Hardware);
end;

function IgcGetAutoReadDone(var Hardware: TIgcHardware): LongInt;
var
  Index: LongInt;
begin
  Index := 0;
  while Index < AutoReadDoneTimeout do
  begin
    if (IgcRead(Hardware, IgcEecd) and IgcEecdAutoRd) <> 0 then
      Break;
    IgcWait(Hardware, IgcWaitSleepRange, 1000, 2000);
    Inc(Index);
  end;
  if Index = AutoReadDoneTimeout then
    Exit(-IgcErrReset);
  Result := 0;
end;

function IgcGetSpeedAndDuplex(var Hardware: TIgcHardware; out Speed, Duplex: Word): LongInt;
var
  Status: LongWord;
begin
  Status := IgcRead(Hardware, IgcStatus);
  if (Status and IgcStatusSpeed1000) <> 0 then
  begin
    { For I225, STATUS will indicate 1G speed in both 1 Gbps and 2.5
      Gbps link modes. An additional bit is used to differentiate
      between 1 Gbps and 2.5 Gbps. }
    if Hardware.Mac.IsI225 and ((Status and IgcStatusSpeed2500) <> 0) then
      Speed := Speed2500
    else
      Speed := Speed1000;
  end
  else if (Status and IgcStatusSpeed100) <> 0 then
    Speed := Speed100
  else
    Speed := Speed10;
  if (Status and IgcStatusFd) <> 0 then
    Duplex := FullDuplex
  else
    Duplex := HalfDuplex;
  Result := 0;
end;

function IgcEnableManageabilityPassThrough(var Hardware: TIgcHardware): Boolean;
var
  Fwsm: LongWord;
  Factps: LongWord;
  Manc: LongWord;
begin
  Result := False;
  if not Hardware.Mac.AsfFirmwarePresent then
    Exit;
  Manc := IgcRead(Hardware, IgcManc);
  if (Manc and IgcMancRcvTcoEn) = 0 then
    Exit;
  if Hardware.Mac.ArcSubsystemValid then
  begin
    Fwsm := IgcRead(Hardware, IgcFwsm);
    Factps := IgcRead(Hardware, IgcFactps);
    if ((Factps and IgcFactpsMngcg) = 0) and
      ((Fwsm and IgcFwsmModeMask) = (IgcMngModePt shl IgcFwsmModeShift)) then
      Result := True;
  end
  else if ((Manc and IgcMancSmbusEn) <> 0) and ((Manc and IgcMancAsfEn) = 0) then
    Result := True;
end;

{ igc_hash_mc_addr. }
function HashMulticastAddress(var Hardware: TIgcHardware; Address: PByte): LongWord;
var
  HashMask: LongWord;
  BitShift: Byte;
begin
  BitShift := 0;
  { Register count multiplied by bits per register. }
  HashMask := (LongWord(Hardware.Mac.MtaRegisterCount) * 32) - 1;
  { For a mc_filter_type of 0, bit_shift is the number of left-shifts
    where 0xFF would still fall within the hash mask. }
  while (HashMask shr BitShift) <> $FF do
    Inc(BitShift);
  { The portion of the address that is used for the hash table is
    determined by the mc_filter_type setting. }
  case Hardware.Mac.McFilterType of
    1: Inc(BitShift, 1);
    2: Inc(BitShift, 2);
    3: Inc(BitShift, 4);
  end;
  Result := HashMask and ((LongWord(Address[4]) shr (8 - BitShift)) or (LongWord(Address[5]) shl BitShift));
end;

procedure IgcUpdateMulticastAddressList(var Hardware: TIgcHardware; Addresses: PByte; Count: LongWord);
var
  HashValue: LongWord;
  HashBit: LongWord;
  HashRegister: LongWord;
  Index: LongInt;
begin
  { Clear the mta_shadow. }
  ZeroMemory(@Hardware.Mac.MtaShadow, SizeOf(Hardware.Mac.MtaShadow));
  { Update the mta_shadow. }
  for Index := 0 to LongInt(Count) - 1 do
  begin
    HashValue := HashMulticastAddress(Hardware, Addresses);
    HashRegister := (HashValue shr 5) and (LongWord(Hardware.Mac.MtaRegisterCount) - 1);
    HashBit := HashValue and $1F;
    Hardware.Mac.MtaShadow[HashRegister] := Hardware.Mac.MtaShadow[HashRegister] or (LongWord(1) shl HashBit);
    Inc(Addresses, 6);
  end;
  { Replace the entire MTA table. }
  for Index := LongInt(Hardware.Mac.MtaRegisterCount) - 1 downto 0 do
    IgcWriteArray(Hardware, IgcMta, Index, Hardware.Mac.MtaShadow[Index]);
  IgcFlush(Hardware);
end;

{ --- igc_phy.c ---------------------------------------------------------------- }

function IgcCheckResetBlock(var Hardware: TIgcHardware): LongInt;
begin
  if (IgcRead(Hardware, IgcManc) and IgcMancBlkPhyRstOnIde) <> 0 then
    Result := IgcErrBlkPhyReset
  else
    Result := 0;
end;

function IgcGetPhyId(var Hardware: TIgcHardware): LongInt;
var
  PhyId: Word;
begin
  Result := IgcReadPhyRegister(Hardware, PhyId1, PhyId);
  if Result <> 0 then
    Exit;
  Hardware.Phy.Id := LongWord(PhyId) shl 16;
  IgcWait(Hardware, IgcWaitSleepRange, 200, 500);
  Result := IgcReadPhyRegister(Hardware, PhyId2, PhyId);
  if Result <> 0 then
    Exit;
  Hardware.Phy.Id := Hardware.Phy.Id or (PhyId and PhyRevisionMask);
  Hardware.Phy.Revision := PhyId and not PhyRevisionMask;
end;

procedure WaitInterval(var Hardware: TIgcHardware; IntervalMicroseconds: LongWord);
begin
  if IntervalMicroseconds >= 1000 then
    IgcWait(Hardware, IgcWaitMilliseconds, IntervalMicroseconds div 1000)
  else
    IgcWait(Hardware, IgcWaitMicroseconds, IntervalMicroseconds);
end;

function IgcPhyHasLink(var Hardware: TIgcHardware; Iterations, IntervalMicroseconds: LongWord;
  out Success: Boolean): LongInt;
var
  Index: Word;
  PhyStatusValue: Word;
begin
  Result := 0;
  Index := 0;
  while Index < Iterations do
  begin
    { Some PHYs require the PHY_STATUS register to be read twice due to
      the link bit being sticky. No harm doing it across the board. }
    Result := IgcReadPhyRegister(Hardware, PhyStatus, PhyStatusValue);
    if (Result <> 0) and (IntervalMicroseconds > 0) then
      { If the first read fails, another entity may have ownership of
        the resources, wait and try again to see if they have
        relinquished the resources. }
      WaitInterval(Hardware, IntervalMicroseconds);
    Result := IgcReadPhyRegister(Hardware, PhyStatus, PhyStatusValue);
    if Result <> 0 then
      Break;
    if (PhyStatusValue and MiiSrLinkStatus) <> 0 then
      Break;
    WaitInterval(Hardware, IntervalMicroseconds);
    Inc(Index);
  end;
  Success := Index < Iterations;
end;

procedure IgcPowerUpPhyCopper(var Hardware: TIgcHardware);
var
  MiiRegister: Word;
begin
  { The PHY will retain its settings across a power down/up cycle. }
  MiiRegister := 0;
  IgcReadPhyRegister(Hardware, PhyControl, MiiRegister);
  MiiRegister := MiiRegister and not MiiCrPowerDown;
  IgcWritePhyRegister(Hardware, PhyControl, MiiRegister);
end;

procedure IgcPowerDownPhyCopper(var Hardware: TIgcHardware);
var
  MiiRegister: Word;
begin
  { The PHY will retain its settings across a power down/up cycle. }
  MiiRegister := 0;
  IgcReadPhyRegister(Hardware, PhyControl, MiiRegister);
  MiiRegister := MiiRegister or MiiCrPowerDown;
  IgcWritePhyRegister(Hardware, PhyControl, MiiRegister);
  IgcWait(Hardware, IgcWaitSleepRange, 1000, 2000);
end;

procedure IgcCheckDownshift(var Hardware: TIgcHardware);
begin
  { speed downshift not supported }
  Hardware.Phy.SpeedDowngraded := False;
end;

function IgcPhyHardwareReset(var Hardware: TIgcHardware): LongInt;
var
  Phpm: LongWord;
  Timeout: LongWord;
  Control: LongWord;
begin
  Timeout := 10000;
  Result := IgcCheckResetBlock(Hardware);
  if Result <> 0 then
    Exit(0);
  Result := IgcAcquireSwFwSync(Hardware, IgcSwfwPhy0Sm);
  if Result <> 0 then
    Exit;
  Phpm := IgcRead(Hardware, IgcI225Phpm);
  Control := IgcRead(Hardware, IgcCtrl);
  IgcWrite(Hardware, IgcCtrl, Control or IgcCtrlPhyRst);
  IgcFlush(Hardware);
  IgcWait(Hardware, IgcWaitMicroseconds, Hardware.Phy.ResetDelayMicroseconds);
  IgcWrite(Hardware, IgcCtrl, Control);
  IgcFlush(Hardware);
  { SW should guarantee 100us for the completion of the PHY reset. }
  IgcWait(Hardware, IgcWaitSleepRange, 100, 150);
  repeat
    Phpm := IgcRead(Hardware, IgcI225Phpm);
    Dec(Timeout);
    IgcWait(Hardware, IgcWaitMicroseconds, 1);
  until ((Phpm and IgcPhyRstComp) <> 0) or (Timeout = 0);
  IgcWait(Hardware, IgcWaitSleepRange, 100, 150);
  IgcReleaseSwFwSync(Hardware, IgcSwfwPhy0Sm);
end;

const
  { (STANDARD_AN_REG_MASK << MMD_DEVADDR_SHIFT) | IGC_ANEG_MULTIGBT_AN_CTRL. }
  MultiGigabitAutonegControl = (StandardAnRegMask shl MmdDevaddrShift) or IgcAnegMultigbtAnCtrl;

{ igc_phy_setup_autoneg. }
function PhySetupAutoneg(var Hardware: TIgcHardware): LongInt;
var
  MultiGigabitControl: Word;
  Mii1000tControl: Word;
  MiiAutonegAdvertisement: Word;
begin
  MultiGigabitControl := 0;
  Mii1000tControl := 0;
  Hardware.Phy.AutonegAdvertised := Hardware.Phy.AutonegAdvertised and Hardware.Phy.AutonegMask;
  { Read the MII Auto-Neg Advertisement Register (Address 4). }
  Result := IgcReadPhyRegister(Hardware, PhyAutonegAdv, MiiAutonegAdvertisement);
  if Result <> 0 then
    Exit;
  if (Hardware.Phy.AutonegMask and Advertise1000Full) <> 0 then
  begin
    { Read the MII 1000Base-T Control Register (Address 9). }
    Result := IgcReadPhyRegister(Hardware, Phy1000tCtrl, Mii1000tControl);
    if Result <> 0 then
      Exit;
  end;
  if (Hardware.Phy.AutonegMask and Advertise2500Full) <> 0 then
  begin
    { Read the MULTI GBT AN Control Register - reg 7.32. }
    Result := IgcReadPhyRegister(Hardware, MultiGigabitAutonegControl, MultiGigabitControl);
    if Result <> 0 then
      Exit;
  end;
  { First we clear all the 10/100 mb speed bits in the Auto-Neg
    Advertisement Register (Address 4) and the 1000 mb speed bits in the
    1000Base-T Control Register (Address 9). }
  MiiAutonegAdvertisement := MiiAutonegAdvertisement and not (NwayAr100txFdCaps or NwayAr100txHdCaps or
    NwayAr10tFdCaps or NwayAr10tHdCaps);
  Mii1000tControl := Mii1000tControl and not (Cr1000tHdCaps or Cr1000tFdCaps);
  { Do we want to advertise 10 Mb Half Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise10Half) <> 0 then
    MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayAr10tHdCaps;
  { Do we want to advertise 10 Mb Full Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise10Full) <> 0 then
    MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayAr10tFdCaps;
  { Do we want to advertise 100 Mb Half Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise100Half) <> 0 then
    MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayAr100txHdCaps;
  { Do we want to advertise 100 Mb Full Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise100Full) <> 0 then
    MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayAr100txFdCaps;
  { We do not allow the Phy to advertise 1000 Mb Half Duplex. }
  { Do we want to advertise 1000 Mb Full Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise1000Full) <> 0 then
    Mii1000tControl := Mii1000tControl or Cr1000tFdCaps;
  { We do not allow the Phy to advertise 2500 Mb Half Duplex. }
  { Do we want to advertise 2500 Mb Full Duplex? }
  if (Hardware.Phy.AutonegAdvertised and Advertise2500Full) <> 0 then
    MultiGigabitControl := MultiGigabitControl or Cr2500tFdCaps
  else
    MultiGigabitControl := MultiGigabitControl and not Cr2500tFdCaps;
  { Check for a software override of the flow control settings, and
    setup the PHY advertisement registers accordingly. }
  case Hardware.FlowControl.CurrentMode of
    IgcFcNone:
      { Flow control (Rx & Tx) is completely disabled by a software
        over-ride. }
      MiiAutonegAdvertisement := MiiAutonegAdvertisement and not (NwayArAsmDir or NwayArPause);
    IgcFcRxPause:
      { Rx Flow control is enabled, and Tx Flow control is disabled, by
        a software over-ride. Since there really isn't a way to
        advertise that we are capable of Rx Pause ONLY, we will
        advertise that we support both symmetric and asymmetric Rx
        PAUSE. }
      MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayArAsmDir or NwayArPause;
    IgcFcTxPause:
      begin
        { Tx Flow control is enabled, and Rx Flow control is disabled, by
          a software over-ride. }
        MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayArAsmDir;
        MiiAutonegAdvertisement := MiiAutonegAdvertisement and not NwayArPause;
      end;
    IgcFcFull:
      { Flow control (both Rx and Tx) is enabled by a software
        over-ride. }
      MiiAutonegAdvertisement := MiiAutonegAdvertisement or NwayArAsmDir or NwayArPause;
  else
    Exit(-IgcErrConfig);
  end;
  Result := IgcWritePhyRegister(Hardware, PhyAutonegAdv, MiiAutonegAdvertisement);
  if Result <> 0 then
    Exit;
  if (Hardware.Phy.AutonegMask and Advertise1000Full) <> 0 then
    Result := IgcWritePhyRegister(Hardware, Phy1000tCtrl, Mii1000tControl);
  if (Hardware.Phy.AutonegMask and Advertise2500Full) <> 0 then
    Result := IgcWritePhyRegister(Hardware, MultiGigabitAutonegControl, MultiGigabitControl);
end;

{ igc_wait_autoneg. }
function WaitAutoneg(var Hardware: TIgcHardware): LongInt;
var
  Index: Integer;
  PhyStatusValue: Word;
begin
  Result := 0;
  { Break after autoneg completes or PHY_AUTO_NEG_LIMIT expires. }
  for Index := PhyAutoNegLimit downto 1 do
  begin
    Result := IgcReadPhyRegister(Hardware, PhyStatus, PhyStatusValue);
    if Result <> 0 then
      Break;
    Result := IgcReadPhyRegister(Hardware, PhyStatus, PhyStatusValue);
    if Result <> 0 then
      Break;
    if (PhyStatusValue and MiiSrAutonegComplete) <> 0 then
      Break;
    IgcWait(Hardware, IgcWaitSleepMilliseconds, 100);
  end;
end;

{ igc_copper_link_autoneg. }
function CopperLinkAutoneg(var Hardware: TIgcHardware): LongInt;
var
  PhyControlValue: Word;
begin
  { Perform some bounds checking on the autoneg advertisement
    parameter. }
  Hardware.Phy.AutonegAdvertised := Hardware.Phy.AutonegAdvertised and Hardware.Phy.AutonegMask;
  { If autoneg_advertised is zero, we assume it was not defaulted by
    the calling code so we set to advertise full capability. }
  if Hardware.Phy.AutonegAdvertised = 0 then
    Hardware.Phy.AutonegAdvertised := Hardware.Phy.AutonegMask;
  Result := PhySetupAutoneg(Hardware);
  if Result <> 0 then
    Exit;
  { Restart auto-negotiation by setting the Auto Neg Enable bit and the
    Auto Neg Restart bit in the PHY control register. }
  Result := IgcReadPhyRegister(Hardware, PhyControl, PhyControlValue);
  if Result <> 0 then
    Exit;
  PhyControlValue := PhyControlValue or MiiCrAutoNegEn or MiiCrRestartAutoNeg;
  Result := IgcWritePhyRegister(Hardware, PhyControl, PhyControlValue);
  if Result <> 0 then
    Exit;
  { Does the user want to wait for Auto-Neg to complete here, or check
    at a later time (for example, callback routine). }
  if Hardware.Phy.AutonegWaitToComplete then
  begin
    Result := WaitAutoneg(Hardware);
    if Result <> 0 then
      Exit;
  end;
  Hardware.Mac.GetLinkStatus := True;
end;

function IgcSetupCopperLink(var Hardware: TIgcHardware): LongInt;
var
  Link: Boolean;
begin
  if Hardware.Mac.AutonegEnabled then
  begin
    { Setup autoneg and flow control advertisement and perform
      autonegotiation. }
    Result := CopperLinkAutoneg(Hardware);
    if Result <> 0 then
      Exit;
  end
  else
  begin
    { PHY will be set to 10H, 10F, 100H or 100F depending on user
      settings. }
    Result := IgcForceSpeedDuplex(Hardware);
    if Result <> 0 then
      Exit;
  end;
  { Check link status. Wait up to 100 microseconds for link to become
    valid. }
  Result := IgcPhyHasLink(Hardware, CopperLinkUpLimit, 10, Link);
  if Result <> 0 then
    Exit;
  if Link then
  begin
    IgcConfigureCollisionDistance(Hardware);
    Result := IgcConfigureFlowControlAfterLinkUp(Hardware);
  end;
end;

{ igc_read_phy_reg_mdic. }
function ReadPhyRegisterMdic(var Hardware: TIgcHardware; Offset: LongWord; out Data: Word): LongInt;
var
  Index: Integer;
  Mdic: LongWord;
begin
  Data := 0;
  if Offset > MaxPhyRegAddress then
    Exit(-IgcErrParam);
  { Set up Op-code, Phy Address, and register offset in the MDI Control
    register. The MAC will take care of interfacing with the PHY to
    retrieve the desired data. }
  Mdic := (Offset shl IgcMdicRegShift) or (Hardware.Phy.Address shl IgcMdicPhyShift) or IgcMdicOpRead;
  IgcWrite(Hardware, IgcMdic, Mdic);
  { Poll the ready bit to see if the MDI read completed. Increasing the
    time out as testing showed failures with the lower time out. }
  for Index := 0 to IgcGenPollTimeout - 1 do
  begin
    IgcWait(Hardware, IgcWaitMicroseconds, 50);
    Mdic := IgcRead(Hardware, IgcMdic);
    if (Mdic and IgcMdicReady) <> 0 then
      Break;
  end;
  if (Mdic and IgcMdicReady) = 0 then
    Exit(-IgcErrPhy);
  if (Mdic and IgcMdicError) <> 0 then
    Exit(-IgcErrPhy);
  Data := Word(Mdic);
  Result := 0;
end;

{ igc_write_phy_reg_mdic. }
function WritePhyRegisterMdic(var Hardware: TIgcHardware; Offset: LongWord; Data: Word): LongInt;
var
  Index: Integer;
  Mdic: LongWord;
begin
  if Offset > MaxPhyRegAddress then
    Exit(-IgcErrParam);
  Mdic := LongWord(Data) or (Offset shl IgcMdicRegShift) or (Hardware.Phy.Address shl IgcMdicPhyShift) or
    IgcMdicOpWrite;
  IgcWrite(Hardware, IgcMdic, Mdic);
  for Index := 0 to IgcGenPollTimeout - 1 do
  begin
    IgcWait(Hardware, IgcWaitMicroseconds, 50);
    Mdic := IgcRead(Hardware, IgcMdic);
    if (Mdic and IgcMdicReady) <> 0 then
      Break;
  end;
  if (Mdic and IgcMdicReady) = 0 then
    Exit(-IgcErrPhy);
  if (Mdic and IgcMdicError) <> 0 then
    Exit(-IgcErrPhy);
  Result := 0;
end;

{ __igc_access_xmdio_reg: through phy.ops.write_reg and read_reg (MDIC,
  each under the PHY's sync). }
function AccessXmdioRegister(var Hardware: TIgcHardware; Address: Word; DeviceAddress: Byte; var Data: Word;
  IsRead: Boolean): LongInt;
begin
  Result := IgcWritePhyRegister(Hardware, IgcMmdac, DeviceAddress);
  if Result <> 0 then
    Exit;
  Result := IgcWritePhyRegister(Hardware, IgcMmdaad, Address);
  if Result <> 0 then
    Exit;
  Result := IgcWritePhyRegister(Hardware, IgcMmdac, IgcMmdacFuncData or DeviceAddress);
  if Result <> 0 then
    Exit;
  if IsRead then
    Result := IgcReadPhyRegister(Hardware, IgcMmdaad, Data)
  else
    Result := IgcWritePhyRegister(Hardware, IgcMmdaad, Data);
  if Result <> 0 then
    Exit;
  { Recalibrate the device back to 0. }
  Result := IgcWritePhyRegister(Hardware, IgcMmdac, 0);
end;

function IgcWritePhyRegister(var Hardware: TIgcHardware; Offset: LongWord; Data: Word): LongInt;
var
  DeviceAddress: Byte;
begin
  DeviceAddress := Byte((Offset and GpyMmdMask) shr GpyMmdShift);
  Offset := Offset and GpyRegMask;
  if DeviceAddress = 0 then
  begin
    Result := IgcAcquireSwFwSync(Hardware, IgcSwfwPhy0Sm);
    if Result <> 0 then
      Exit;
    Result := WritePhyRegisterMdic(Hardware, Offset, Data);
    IgcReleaseSwFwSync(Hardware, IgcSwfwPhy0Sm);
  end
  else
    Result := AccessXmdioRegister(Hardware, Word(Offset), DeviceAddress, Data, False);
end;

function IgcReadPhyRegister(var Hardware: TIgcHardware; Offset: LongWord; out Data: Word): LongInt;
var
  DeviceAddress: Byte;
begin
  Data := 0;
  DeviceAddress := Byte((Offset and GpyMmdMask) shr GpyMmdShift);
  Offset := Offset and GpyRegMask;
  if DeviceAddress = 0 then
  begin
    Result := IgcAcquireSwFwSync(Hardware, IgcSwfwPhy0Sm);
    if Result <> 0 then
      Exit;
    Result := ReadPhyRegisterMdic(Hardware, Offset, Data);
    IgcReleaseSwFwSync(Hardware, IgcSwfwPhy0Sm);
  end
  else
    Result := AccessXmdioRegister(Hardware, Word(Offset), DeviceAddress, Data, True);
end;

function IgcReadPhyFirmwareVersion(var Hardware: TIgcHardware): Word;
var
  GphyVersion: Word;
begin
  GphyVersion := 0;
  { NVM image version is reported as firmware version for i225 device. }
  IgcReadPhyRegister(Hardware, IgcGphyVersion, GphyVersion);
  Result := GphyVersion;
end;

function IgcForceSpeedDuplex(var Hardware: TIgcHardware): LongInt;
var
  PhyControlValue: Word;
begin
  Result := IgcReadPhyRegister(Hardware, PhyControl, PhyControlValue);
  if Result <> 0 then
    Exit;
  PhyControlValue := PhyControlValue and not (MiiCrSpeedMask or MiiCrDuplexEn or MiiCrAutoNegEn or
    MiiCrRestartAutoNeg);
  case Hardware.Mac.ForcedSpeedDuplex of
    IgcForced10H:
      PhyControlValue := PhyControlValue or MiiCrSpeed10;
    IgcForced10F:
      PhyControlValue := PhyControlValue or MiiCrSpeed10 or MiiCrDuplexEn;
    IgcForced100H:
      PhyControlValue := PhyControlValue or MiiCrSpeed100;
    IgcForced100F:
      PhyControlValue := PhyControlValue or MiiCrSpeed100 or MiiCrDuplexEn;
  else
    Exit(-IgcErrConfig);
  end;
  Result := IgcWritePhyRegister(Hardware, PhyControl, PhyControlValue);
  if Result <> 0 then
    Exit;
  Hardware.Mac.GetLinkStatus := True;
  Result := 0;
end;

{ --- igc_i225.c: EEE and LTR ---------------------------------------------------- }

function IgcSetEeeI225(var Hardware: TIgcHardware; Advertise2500, Advertise1000, Advertise100: Boolean): LongInt;
var
  Ipcnfg: LongWord;
  Eeer: LongWord;
begin
  Ipcnfg := IgcRead(Hardware, IgcIpcnfg);
  Eeer := IgcRead(Hardware, IgcEeer);
  { Enable or disable per user setting. }
  if Hardware.EeeEnable then
  begin
    IgcRead(Hardware, IgcEeeSu);
    if Advertise100 then
      Ipcnfg := Ipcnfg or IgcIpcnfgEee100mAn
    else
      Ipcnfg := Ipcnfg and not IgcIpcnfgEee100mAn;
    if Advertise1000 then
      Ipcnfg := Ipcnfg or IgcIpcnfgEee1gAn
    else
      Ipcnfg := Ipcnfg and not IgcIpcnfgEee1gAn;
    if Advertise2500 then
      Ipcnfg := Ipcnfg or IgcIpcnfgEee25gAn
    else
      Ipcnfg := Ipcnfg and not IgcIpcnfgEee25gAn;
    Eeer := Eeer or IgcEeerTxLpiEn or IgcEeerRxLpiEn or IgcEeerLpiFc;
    { This bit should not be set in normal operation; Linux only logs
      it (eee_su's IGC_EEE_SU_LPI_CLK_STP). }
  end
  else
  begin
    Ipcnfg := Ipcnfg and not (IgcIpcnfgEee25gAn or IgcIpcnfgEee1gAn or IgcIpcnfgEee100mAn);
    Eeer := Eeer and not (IgcEeerTxLpiEn or IgcEeerRxLpiEn or IgcEeerLpiFc);
  end;
  IgcWrite(Hardware, IgcIpcnfg, Ipcnfg);
  IgcWrite(Hardware, IgcEeer, Eeer);
  IgcRead(Hardware, IgcIpcnfg);
  IgcRead(Hardware, IgcEeer);
  Result := IgcSuccess;
end;

function IgcSetLtrI225(var Hardware: TIgcHardware; Link: Boolean): LongInt;
var
  TwSystem: LongWord;
  Ltrc: LongWord;
  Ltrv: LongWord;
  LtrMinimum: LongWord;
  LtrMaximum: LongWord;
  ScaleMinimum: LongWord;
  ScaleMaximum: LongWord;
  Speed: Word;
  Duplex: Word;
  Size: LongInt;
begin
  Result := IgcSuccess;
  { If we do not have link, LTR thresholds are zero. }
  if not Link then
    Exit;
  IgcGetSpeedAndDuplex(Hardware, Speed, Duplex);
  { Check if using copper interface with EEE enabled or if the link
    speed is 10 Mbps. }
  if Hardware.EeeEnable and (Speed <> Speed10) then
  begin
    { EEE enabled, so send LTRMAX threshold. }
    Ltrc := IgcRead(Hardware, IgcLtrc) or IgcLtrcEeemsEn;
    IgcWrite(Hardware, IgcLtrc, Ltrc);
    { Calculate tw_system (nsec). }
    if Speed = Speed100 then
      TwSystem := ((IgcRead(Hardware, IgcEeeSu) and IgcTwSystem100Mask) shr IgcTwSystem100Shift) * 500
    else
      TwSystem := (IgcRead(Hardware, IgcEeeSu) and IgcTwSystem1000Mask) * 500;
  end
  else
    TwSystem := 0;
  { Get the Rx packet buffer size. }
  Size := LongInt(IgcRead(Hardware, IgcRxpbs) and IgcRxpbsSizeI225Mask);
  { Convert size to bytes, subtract the MTU, and then convert the size
    to bits. }
  Size := Size * 1024;
  Size := Size * 8;
  if Size < 0 then
    Exit(-IgcErrConfig);
  { Calculate the thresholds. Since speed is in Mbps, simplify the
    calculation by multiplying size/speed by 1000 for result to be in
    nsec before dividing by the scale in nsec. Set the scale such that
    the LTR threshold fits in the register. }
  LtrMinimum := (1000 * LongWord(Size)) div Speed;
  LtrMaximum := LtrMinimum + TwSystem;
  if (LtrMinimum div 1024) < 1024 then
    ScaleMinimum := IgcLtrminvScale1024
  else
    ScaleMinimum := IgcLtrminvScale32768;
  if (LtrMaximum div 1024) < 1024 then
    ScaleMaximum := IgcLtrmaxvScale1024
  else
    ScaleMaximum := IgcLtrmaxvScale32768;
  if ScaleMinimum = IgcLtrminvScale1024 then
    LtrMinimum := LtrMinimum div 1024
  else
    LtrMinimum := LtrMinimum div 32768;
  { u32 arithmetic: a threshold of 0 wraps, as in C. }
  {$push}{$rangechecks off}{$overflowchecks off}
  LtrMinimum := LtrMinimum - 1;
  {$pop}
  if ScaleMaximum = IgcLtrmaxvScale1024 then
    LtrMaximum := LtrMaximum div 1024
  else
    LtrMaximum := LtrMaximum div 32768;
  { u32 arithmetic: a threshold of 0 wraps, as in C. }
  {$push}{$rangechecks off}{$overflowchecks off}
  LtrMaximum := LtrMaximum - 1;
  {$pop}
  { Only write the LTR thresholds if they differ from before. }
  Ltrv := IgcRead(Hardware, IgcLtrminv);
  if LtrMinimum <> (Ltrv and IgcLtrminvLtrvMask) then
  begin
    Ltrv := IgcLtrminvLsnpReq or LtrMinimum or (ScaleMinimum shl IgcLtrminvScaleShift);
    IgcWrite(Hardware, IgcLtrminv, Ltrv);
  end;
  Ltrv := IgcRead(Hardware, IgcLtrmaxv);
  if LtrMaximum <> (Ltrv and IgcLtrmaxvLtrvMask) then
  begin
    Ltrv := IgcLtrmaxvLsnpReq or LtrMaximum or (ScaleMaximum shl IgcLtrmaxvScaleShift);
    IgcWrite(Hardware, IgcLtrmaxv, Ltrv);
  end;
end;

{ --- igc_base.c ----------------------------------------------------------------- }

function IgcResetHardwareBase(var Hardware: TIgcHardware): LongInt;
var
  Control: LongWord;
begin
  { Prevent the PCI-E bus from sticking if there is no TLP connection on
    the last TLP read/write transaction when MAC is reset. }
  IgcDisablePcieMaster(Hardware);
  IgcWrite(Hardware, IgcImc, $FFFFFFFF);
  IgcWrite(Hardware, IgcRctl, 0);
  IgcWrite(Hardware, IgcTctl, IgcTctlPsp);
  IgcFlush(Hardware);
  IgcWait(Hardware, IgcWaitSleepRange, 10000, 20000);
  Control := IgcRead(Hardware, IgcCtrl);
  IgcWrite(Hardware, IgcCtrl, Control or IgcCtrlRst);
  Result := IgcGetAutoReadDone(Hardware);
  { When auto config read does not complete, do not return with an
    error. This can happen in situations where there is no eeprom and
    prevents getting link. }
  { Clear any pending interrupt events. }
  IgcWrite(Hardware, IgcImc, $FFFFFFFF);
  IgcRead(Hardware, IgcIcr);
end;

{ igc_init_nvm_params_base. }
function InitializeNvmParametersBase(var Hardware: TIgcHardware): LongInt;
var
  Eecd: LongWord;
  Size: Word;
begin
  Eecd := IgcRead(Hardware, IgcEecd);
  if Eecd = $FFFFFFFF then
    Exit(-6);
  Size := Word((Eecd and IgcEecdSizeExMask) shr IgcEecdSizeExShift);
  { Added to a constant, "size" becomes the left-shift value for
    setting word_size. }
  Size := Size + NvmWordSizeBaseShift;
  { Just in case size is out of range, cap it to the largest EEPROM
    size supported. }
  if Size > 15 then
    Size := 15;
  Hardware.Nvm.WordSize := Word(1 shl Size);
  Hardware.Nvm.OpcodeBits := 8;
  Hardware.Nvm.DelayMicroseconds := 1;
  if (Eecd and IgcEecdAddrBits) <> 0 then
  begin
    Hardware.Nvm.PageSize := 32;
    Hardware.Nvm.AddressBits := 16;
  end
  else
  begin
    Hardware.Nvm.PageSize := 8;
    Hardware.Nvm.AddressBits := 8;
  end;
  if Hardware.Nvm.WordSize = (1 shl 15) then
    Hardware.Nvm.PageSize := 128;
  Result := 0;
end;

function SetupCopperLinkBase(var Hardware: TIgcHardware): LongInt;
var
  Control: LongWord;
begin
  Control := IgcRead(Hardware, IgcCtrl);
  Control := Control and not (IgcCtrlFrcspd or IgcCtrlFrcdpx or IgcCtrlSpeedMask or IgcCtrlFd);
  if Hardware.Mac.AutonegEnabled then
  begin
    Control := Control or IgcCtrlSlu;
    IgcWrite(Hardware, IgcCtrl, Control);
    Result := IgcSetupCopperLink(Hardware);
  end
  else
  begin
    Control := Control or IgcCtrlSlu or IgcCtrlFrcspd or IgcCtrlFrcdpx;
    case Hardware.Mac.ForcedSpeedDuplex of
      IgcForced10H:
        Control := Control or IgcCtrlSpeed10;
      IgcForced10F:
        Control := Control or IgcCtrlSpeed10 or IgcCtrlFd;
      IgcForced100H:
        Control := Control or IgcCtrlSpeed100;
      IgcForced100F:
        Control := Control or IgcCtrlSpeed100 or IgcCtrlFd;
    else
      Exit(-IgcErrConfig);
    end;
    IgcWrite(Hardware, IgcCtrl, Control);
    Result := IgcSetupCopperLink(Hardware);
  end;
end;

{ igc_init_mac_params_base. }
procedure InitializeMacParametersBase(var Hardware: TIgcHardware);
begin
  { Set mta register count. }
  Hardware.Mac.MtaRegisterCount := 128;
  Hardware.Mac.RarEntryCount := IgcRarEntries;
  { Allow a single clear of the SW semaphore on I225. }
  if Hardware.Mac.IsI225 then
    Hardware.ClearSemaphoreOnce := True;
end;

{ igc_init_phy_params_base. }
function InitializePhyParametersBase(var Hardware: TIgcHardware): LongInt;
begin
  Hardware.Phy.AutonegMask := AutonegAdvertiseSpeedDefault2500;
  Hardware.Phy.ResetDelayMicroseconds := 100;
  { Make sure the PHY is in a good state. Several people have reported
    firmware leaving the PHY's page select register set to something
    other than the default of zero, which causes the PHY ID read to
    access something other than the intended register. }
  Hardware.BusFunction := Word((IgcRead(Hardware, IgcStatus) and IgcStatusFuncMask) shr IgcStatusFuncShift);
  Result := IgcPhyHardwareReset(Hardware);
  if Result <> 0 then
    Exit;
  Result := IgcGetPhyId(Hardware);
  if Result <> 0 then
    Exit;
  IgcCheckForCopperLink(Hardware);
end;

function IgcIsKnownDeviceId(DeviceId: Word): Boolean;
begin
  case DeviceId of
    IgcDevIdI225Lm, IgcDevIdI225V, IgcDevIdI225I, IgcDevIdI220V, IgcDevIdI225K, IgcDevIdI225K2,
    IgcDevIdI226K, IgcDevIdI225Lmvp, IgcDevIdI226Lmvp, IgcDevIdI225It, IgcDevIdI226Lm, IgcDevIdI226V,
    IgcDevIdI226It, IgcDevIdI221V, IgcDevIdI226BlankNvm, IgcDevIdI225BlankNvm:
      Result := True;
  else
    Result := False;
  end;
end;

function IgcGetInvariantsBase(var Hardware: TIgcHardware): LongInt;
begin
  if not IgcIsKnownDeviceId(Hardware.DeviceId) then
    Exit(-IgcErrMacInit);
  Hardware.Mac.IsI225 := True;
  { MAC initialization and operations. }
  InitializeMacParametersBase(Hardware);
  { NVM initialization. }
  Result := InitializeNvmParametersBase(Hardware);
  if Result <> 0 then
    Exit;
  IgcInitializeNvmParametersI225(Hardware);
  { Setup PHY parameters. }
  Result := InitializePhyParametersBase(Hardware);
end;

function IgcInitializeHardwareBase(var Hardware: TIgcHardware): LongInt;
var
  Index: Integer;
begin
  { Setup the receive address. }
  IgcInitializeReceiveAddresses(Hardware, Hardware.Mac.RarEntryCount);
  { Zero out the Multicast HASH table. }
  for Index := 0 to Integer(Hardware.Mac.MtaRegisterCount) - 1 do
    IgcWriteArray(Hardware, IgcMta, Index, 0);
  { Zero out the Unicast HASH table. }
  for Index := 0 to Integer(Hardware.Mac.UtaRegisterCount) - 1 do
    IgcWriteArray(Hardware, IgcUta, Index, 0);
  { Setup link and flow control. }
  Result := IgcSetupLink(Hardware);
  { Clear all of the statistics registers (clear on read). It is
    important that we do this after we have tried to establish link
    because the symbol error count will increment wildly if there is no
    link. }
  IgcClearHardwareCountersBase(Hardware);
end;

procedure IgcPowerDownPhyCopperBase(var Hardware: TIgcHardware);
begin
  { If the management interface is not enabled, then power down. }
  if not (IgcEnableManageabilityPassThrough(Hardware) or (IgcCheckResetBlock(Hardware) <> 0)) then
    IgcPowerDownPhyCopper(Hardware);
end;

procedure IgcReceiveFifoFlushBase(var Hardware: TIgcHardware);
var
  Rctl: LongWord;
  Rlpml: LongWord;
  ReceiveControls: array[0..3] of LongWord;
  Rfctl: LongWord;
  TemporaryRctl: LongWord;
  ReceiveEnabled: LongWord;
  Index: Integer;
  Waited: Integer;
begin
  { disable IPv6 options as per hardware errata }
  Rfctl := IgcRead(Hardware, IgcRfctl);
  Rfctl := Rfctl or IgcRfctlIpv6ExDis;
  IgcWrite(Hardware, IgcRfctl, Rfctl);
  if (IgcRead(Hardware, IgcManc) and IgcMancRcvTcoEn) = 0 then
    Exit;
  { Disable all Rx queues. }
  for Index := 0 to 3 do
  begin
    ReceiveControls[Index] := IgcRead(Hardware, IgcRxdctl(Index));
    IgcWrite(Hardware, IgcRxdctl(Index), ReceiveControls[Index] and not IgcRxdctlQueueEnable);
  end;
  { Poll all queues to verify they have shut down. }
  Waited := 0;
  while Waited < 10 do
  begin
    IgcWait(Hardware, IgcWaitSleepRange, 1000, 2000);
    ReceiveEnabled := 0;
    for Index := 0 to 3 do
      ReceiveEnabled := ReceiveEnabled or IgcRead(Hardware, IgcRxdctl(Index));
    if (ReceiveEnabled and IgcRxdctlQueueEnable) = 0 then
      Break;
    Inc(Waited);
  end;
  { Clear RLPML, RCTL.SBP, RFCTL.LEF, and set RCTL.LPE so that all
    incoming packets are rejected. Set enable and wait 2ms so that any
    packet that was coming in as RCTL.EN was set is flushed. }
  IgcWrite(Hardware, IgcRfctl, Rfctl and not IgcRfctlLef);
  Rlpml := IgcRead(Hardware, IgcRlpml);
  IgcWrite(Hardware, IgcRlpml, 0);
  Rctl := IgcRead(Hardware, IgcRctl);
  TemporaryRctl := Rctl and not (IgcRctlEn or IgcRctlSbp);
  TemporaryRctl := TemporaryRctl or IgcRctlLpe;
  IgcWrite(Hardware, IgcRctl, TemporaryRctl);
  IgcWrite(Hardware, IgcRctl, TemporaryRctl or IgcRctlEn);
  IgcFlush(Hardware);
  IgcWait(Hardware, IgcWaitSleepRange, 2000, 3000);
  { Enable Rx queues that were previously enabled and restore our
    previous state. }
  for Index := 0 to 3 do
    IgcWrite(Hardware, IgcRxdctl(Index), ReceiveControls[Index]);
  IgcWrite(Hardware, IgcRctl, Rctl);
  IgcFlush(Hardware);
  IgcWrite(Hardware, IgcRlpml, Rlpml);
  IgcWrite(Hardware, IgcRfctl, Rfctl);
  { Flush receive errors generated by workaround. }
  IgcRead(Hardware, IgcRoc);
  IgcRead(Hardware, IgcRnbc);
  IgcRead(Hardware, IgcMpc);
end;

function IgcIsDeviceIdI225(DeviceId: Word): Boolean;
begin
  case DeviceId of
    IgcDevIdI225Lm, IgcDevIdI225V, IgcDevIdI225I, IgcDevIdI225K, IgcDevIdI225K2, IgcDevIdI225Lmvp,
    IgcDevIdI225It:
      Result := True;
  else
    Result := False;
  end;
end;

function IgcIsDeviceIdI226(DeviceId: Word): Boolean;
begin
  case DeviceId of
    IgcDevIdI226Lm, IgcDevIdI226V, IgcDevIdI226K, IgcDevIdI226It:
      Result := True;
  else
    Result := False;
  end;
end;

end.
