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
  UCSI's alternate modes (Linux 7.3.7's drivers/usb/typec/ucsi/ucsi.c,
  the alternate mode half, and ucsi/displayport.c):

    ucsi_register_altmodes     GET_ALTERNATE_MODES one offset at a
                               time (two answers taken when a PPM gives
                               them), for the connector and the partner
                               (SOP), with ucsi_altmode_is_duplicate's
                               rules and each SVID's mode numbers
                               counted from 1; only with the
                               capability's ALT_MODE_DETAILS;
    ucsi_register_displayport  the connector's DisplayPort mode with its
                               VDO completed (receptacle, pin
                               assignments C, D and E both ways) and the
                               operations that answer the DP driver as
                               the partner would: Enter (GET_CURRENT_CAM
                               first; a mode already in use answers 0
                               or busy, nothing more), Exit
                               (SET_NEW_CAM leave), Status Update (DFP_D
                               or UFP_D connected, multi-function
                               preferred with pin assignment D),
                               Configure (SET_NEW_CAM enter with the
                               configuration when the PPM lets the OS
                               override modes); the answers go back as
                               ACK or NAK VDMs from the port's work;
    ucsi_altmode_update_active GET_CURRENT_CAM: the partner mode bound
                               to that port mode active, the others not.

  The connector's owner (Drivers.UcsiAcpi) gives the command routine and
  runs the port's work; plain Pascal.
}
unit Io.UcsiAltModes;

{$mode objfpc}

interface

uses
  Io.TypecAltModes,
  Io.TypecDisplayPort;

const
  UcsiSetNewCam = $0F;
  UcsiCommandGetAlternateModes = $0C;
  UcsiCommandGetCurrentCam = $0E;
  UcsiRecipientConnectorModes = 0;
  UcsiRecipientPartnerModes = 1;
  UcsiCapabilityAltModeDetails = $0004;
  UcsiCapabilityAltModeOverride = $0008;
  UcsiAltModeSlots = 8;
  { MODE_DISCOVERY_MAX. }
  UcsiModeDiscoveryMaximum = 6;

type
  { ucsi_send_command: the answer's length, or below 0 an error (the
    owner's UcsiRunCommand codes). }
  TUcsiSendCommand = function(Context: Pointer; Command: QWord; Data: PByte; Size: LongWord): LongInt;

  PUcsiDisplayPort = ^TUcsiDisplayPort;
  PUcsiAltConnector = ^TUcsiAltConnector;

  { struct ucsi_dp. }
  TUcsiDisplayPort = record
    Data: TTypecDisplayPortData;
    Connector: PUcsiAltConnector;
    Mode: PTypecAltMode;
    Work: TTypecWork;
    Offset: LongInt;
    Override: Boolean;
    Initialized: Boolean;
    Header: LongWord;
    VdoData: PLongWord;
    VdoSize: LongInt;
  end;

  TUcsiAltConnector = record
    Context: Pointer;
    SendCommand: TUcsiSendCommand;
    Number: LongWord;
    { The PPM's UCSI version (BCD) and capability features. }
    Version: Word;
    Features: Word;
    { The capability's number of alternate modes (for the connector). }
    ModeCount: LongInt;
    Port: TTypecAltPort;
    PortModes: array[0..UcsiAltModeSlots - 1] of TTypecAltMode;
    PortModeUsed: array[0..UcsiAltModeSlots - 1] of Boolean;
    PartnerModes: array[0..UcsiAltModeSlots - 1] of TTypecAltMode;
    PartnerModeUsed: array[0..UcsiAltModeSlots - 1] of Boolean;
    DisplayPorts: array[0..UcsiAltModeSlots - 1] of TUcsiDisplayPort;
    { The last failing VDM header the work met (dev_err's), 0 if none. }
    FailedHeader: LongWord;
  end;

procedure InitializeUcsiAltConnector(out Connector: TUcsiAltConnector; Context: Pointer;
  SendCommand: TUcsiSendCommand; Number: LongWord; Version, Features: Word; ModeCount: LongInt);
{ ucsi_register_altmodes(con, CON) and (con, SOP); 0 or below 0. }
function UcsiRegisterPortModes(Connector: PUcsiAltConnector): LongInt;
function UcsiRegisterPartnerModes(Connector: PUcsiAltConnector): LongInt;
{ ucsi_unregister_altmodes(con, SOP): the DP state cleared first. }
procedure UcsiUnregisterPartnerModes(Connector: PUcsiAltConnector);
procedure UcsiUnregisterPortModes(Connector: PUcsiAltConnector);
{ ucsi_check_altmodes: the partner's modes, then which is active. }
function UcsiCheckAltModes(Connector: PUcsiAltConnector): LongInt;
procedure UcsiAltModeUpdateActive(Connector: PUcsiAltConnector);
function UcsiPartnerModeCount(Connector: PUcsiAltConnector): LongInt;
function UcsiPortModeCount(Connector: PUcsiAltConnector): LongInt;
{ UCSI_CMD_SET_NEW_CAM. }
function UcsiSetNewCamCommand(Connector: LongWord; Enter: Boolean; Cam: LongWord; AltMode: LongWord): QWord;

implementation

uses
  Runtime.Memory,
  Io.UsbPdVdo;

var
  DisplayPortOperations: TTypecAltModeOperations;
  TablesReady: Boolean;

function UcsiSetNewCamCommand(Connector: LongWord; Enter: Boolean; Cam: LongWord; AltMode: LongWord): QWord;
begin
  Result := UcsiSetNewCam or (QWord(Connector) shl 16) or (QWord(Ord(Enter)) shl 23) or (QWord(Cam and $FF) shl 24) or
    (QWord(AltMode) shl 32);
end;

function CurrentCam(Connector: PUcsiAltConnector; out Current: Byte): LongInt;
begin
  Current := $FF;
  Result := Connector^.SendCommand(Connector^.Context, UcsiCommandGetCurrentCam or (QWord(Connector^.Number) shl 16),
    @Current, 1);
end;

function PortModeIndex(Connector: PUcsiAltConnector; Mode: PTypecAltMode): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PortModeUsed[Index] and (@Connector^.PortModes[Index] = Mode) then
      Exit(Index);
  Result := -1;
end;

{ ucsi_displayport_enter. }
function DpEnter(Mode: PTypecAltMode; Vdo: PLongWord): LongInt;
var
  Dp: PUcsiDisplayPort;
  Current: Byte;
  Version: LongInt;
begin
  Dp := PUcsiDisplayPort(Mode^.OwnerData);
  if not Dp^.Override and Dp^.Initialized then
    Exit(TypecErrorNotSupported);
  Result := CurrentCam(Dp^.Connector, Current);
  if (Result < 0) and (Dp^.Connector^.Version > $0100) then
    Exit;
  if Current <> $FF then
  begin
    if Current < UcsiAltModeSlots then
    begin
      if PortModeIndex(Dp^.Connector, Mode) = Current then
        Result := 0
      else
        Result := TypecErrorBusy;
    end
    else
      Result := TypecErrorInvalid;
    Exit;
  end;
  { SET_NEW_CAM needs the configuration too: the mode counts as entered
    and the DP driver goes on. }
  Version := TypecAltModeSvdmVersion(Mode);
  if Version < 0 then
    Exit(Version);
  Dp^.Header := MakeSvdmHeader(TypecDisplayPortSvid, LongWord(Version), CommandEnterMode, TypecDisplayPortMode,
    CommandTypeAck);
  Dp^.VdoData := nil;
  Dp^.VdoSize := 1;
  ScheduleTypecWork(@Dp^.Connector^.Port, @Dp^.Work);
  Result := 0;
end;

{ ucsi_displayport_exit. }
function DpExit(Mode: PTypecAltMode): LongInt;
var
  Dp: PUcsiDisplayPort;
  Version: LongInt;
begin
  Dp := PUcsiDisplayPort(Mode^.OwnerData);
  if not Dp^.Override then
    Exit(TypecErrorNotSupported);
  Result := Dp^.Connector^.SendCommand(Dp^.Connector^.Context,
    UcsiSetNewCamCommand(Dp^.Connector^.Number, False, LongWord(Dp^.Offset), 0), nil, 0);
  if Result < 0 then
    Exit;
  Version := TypecAltModeSvdmVersion(Mode);
  if Version < 0 then
    Exit(Version);
  Dp^.Header := MakeSvdmHeader(TypecDisplayPortSvid, LongWord(Version), CommandExitMode, TypecDisplayPortMode,
    CommandTypeAck);
  Dp^.VdoData := nil;
  Dp^.VdoSize := 1;
  ScheduleTypecWork(@Dp^.Connector^.Port, @Dp^.Work);
  Result := 0;
end;

{ ucsi_displayport_status_update: the PPM's word for the partner. }
procedure DpStatusUpdate(Dp: PUcsiDisplayPort);
var
  Capability: LongWord;
begin
  Capability := Dp^.Mode^.Vdo;
  Dp^.Data.Status := DpStatusEnabled;
  { Multi-function preferred whenever pin assignment D is there. }
  if (DpCapabilityRoles(Capability) and DpCapabilityUfpD) <> 0 then
  begin
    Dp^.Data.Status := Dp^.Data.Status or DpStatusConnectionDfpD;
    if (DpCapabilityUfpDPins(Capability) and (1 shl DpPinAssignmentD)) <> 0 then
      Dp^.Data.Status := Dp^.Data.Status or DpStatusPreferMultiFunction;
  end
  else
  begin
    Dp^.Data.Status := Dp^.Data.Status or DpStatusConnectionUfpD;
    if (DpCapabilityDfpDPins(Capability) and (1 shl DpPinAssignmentD)) <> 0 then
      Dp^.Data.Status := Dp^.Data.Status or DpStatusPreferMultiFunction;
  end;
  Dp^.VdoData := @Dp^.Data.Status;
  Dp^.VdoSize := 2;
end;

{ ucsi_displayport_configure. }
function DpConfigure(Dp: PUcsiDisplayPort): LongInt;
begin
  if not Dp^.Override then
    Exit(0);
  Result := Dp^.Connector^.SendCommand(Dp^.Connector^.Context,
    UcsiSetNewCamCommand(Dp^.Connector^.Number, True, LongWord(Dp^.Offset), Dp^.Data.Configuration), nil, 0);
  if Result > 0 then
    Result := 0;
end;

{ ucsi_displayport_vdm. }
function DpVdm(Mode: PTypecAltMode; HeaderValue: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
var
  Dp: PUcsiDisplayPort;
  Version: LongInt;
  Command: LongWord;
begin
  Dp := PUcsiDisplayPort(Mode^.OwnerData);
  if not Dp^.Override and Dp^.Initialized then
    Exit(TypecErrorNotSupported);
  Version := TypecAltModeSvdmVersion(Mode);
  if Version < 0 then
    Exit(Version);
  if VdoCommandType(HeaderValue) = CommandTypeInitiator then
  begin
    if LongInt(VdoSvdmVersion(HeaderValue)) < Version then
    begin
      Mode^.Port^.SvdmVersion := LongInt(VdoSvdmVersion(HeaderValue));
      Version := Mode^.Port^.SvdmVersion;
    end;
    Command := VdoCommand(HeaderValue);
    Dp^.Header := MakeSvdmHeader(TypecDisplayPortSvid, LongWord(Version), Command, TypecDisplayPortMode, 0);
    case Command of
      DpCommandStatusUpdate:
        begin
          DpStatusUpdate(Dp);
          Dp^.Header := Dp^.Header or (CommandTypeAck shl 6);
        end;
      DpCommandConfigure:
        if Count < 2 then
          Dp^.Header := Dp^.Header or (CommandTypeNak shl 6)
        else
        begin
          Dp^.Data.Configuration := Vdos^;
          if DpConfigure(Dp) <> 0 then
            Dp^.Header := Dp^.Header or (CommandTypeNak shl 6)
          else
          begin
            Dp^.Header := Dp^.Header or (CommandTypeAck shl 6);
            if Dp^.Initialized then
              UcsiAltModeUpdateActive(Dp^.Connector)
            else
              Dp^.Initialized := True;
          end;
        end;
    else
      Dp^.Header := Dp^.Header or (CommandTypeAck shl 6);
    end;
    ScheduleTypecWork(@Dp^.Connector^.Port, @Dp^.Work);
  end;
  Result := 0;
end;

{ ucsi_displayport_work: the answer to the DP driver. }
procedure DpWork(Context: Pointer);
var
  Dp: PUcsiDisplayPort;
begin
  Dp := PUcsiDisplayPort(Context);
  if TypecAltModeVdm(Dp^.Mode, Dp^.Header, Dp^.VdoData, Dp^.VdoSize) <> 0 then
    Dp^.Connector^.FailedHeader := Dp^.Header;
  Dp^.VdoData := nil;
  Dp^.VdoSize := 0;
  Dp^.Header := 0;
end;

procedure SetUpTables;
begin
  if TablesReady then
    Exit;
  DisplayPortOperations.Enter := @DpEnter;
  DisplayPortOperations.Leave := @DpExit;
  DisplayPortOperations.Vdm := @DpVdm;
  TablesReady := True;
end;

procedure InitializeUcsiAltConnector(out Connector: TUcsiAltConnector; Context: Pointer;
  SendCommand: TUcsiSendCommand; Number: LongWord; Version, Features: Word; ModeCount: LongInt);
begin
  SetUpTables;
  ZeroMemory(@Connector, SizeOf(Connector));
  Connector.Context := Context;
  Connector.SendCommand := SendCommand;
  Connector.Number := Number;
  Connector.Version := Version;
  Connector.Features := Features;
  Connector.ModeCount := ModeCount;
  InitializeTypecAltPort(Connector.Port);
end;

function UcsiPartnerModeCount(Connector: PUcsiAltConnector): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PartnerModeUsed[Index] then
      Inc(Result);
end;

function UcsiPortModeCount(Connector: PUcsiAltConnector): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PortModeUsed[Index] then
      Inc(Result);
end;

function CountSvid(Connector: PUcsiAltConnector; Partner: Boolean; Svid: Word): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Partner then
    begin
      if Connector^.PartnerModeUsed[Index] and (Connector^.PartnerModes[Index].Svid = Svid) then
        Inc(Result);
    end
    else if Connector^.PortModeUsed[Index] and (Connector^.PortModes[Index].Svid = Svid) then
      Inc(Result);
end;

type
  TUcsiAltEntry = record
    Svid: Word;
    Vdo: LongWord;
  end;

{ ucsi_altmode_is_duplicate. }
function IsDuplicate(Connector: PUcsiAltConnector; Recipient: LongWord; const Batch: array of TUcsiAltEntry;
  BatchIndex: LongInt): Boolean;
var
  Index: LongInt;
  PortCount: LongInt;
  PartnerCount: LongInt;
  Svid: Word;
  Vdo: LongWord;
begin
  Result := True;
  Svid := Batch[BatchIndex].Svid;
  Vdo := Batch[BatchIndex].Vdo;
  for Index := 0 to BatchIndex - 1 do
    if (Batch[Index].Svid = Svid) and (Batch[Index].Vdo = Vdo) then
      Exit;
  if Recipient = UcsiRecipientPartnerModes then
  begin
    { No more partner modes of an SVID than the port has. }
    PortCount := CountSvid(Connector, False, Svid);
    PartnerCount := CountSvid(Connector, True, Svid);
    Result := (PortCount <> 0) and (PartnerCount >= PortCount);
    Exit;
  end;
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PortModeUsed[Index] and (Connector^.PortModes[Index].Svid = Svid) and
      (Connector^.PortModes[Index].Vdo = Vdo) then
      Exit;
  Result := False;
end;

{ ucsi_altmode_next_mode. }
function NextModeNumber(Connector: PUcsiAltConnector; Partner: Boolean; Svid: Word): LongInt;
var
  Index: LongInt;
  Seen: LongInt;
begin
  Result := 1;
  Seen := 0;
  for Index := 0 to UcsiAltModeSlots - 1 do
    if (Partner and Connector^.PartnerModeUsed[Index]) or (not Partner and Connector^.PortModeUsed[Index]) then
    begin
      if Seen > UcsiModeDiscoveryMaximum then
        Exit(TypecErrorRange);
      Inc(Seen);
      if Partner then
      begin
        if Connector^.PartnerModes[Index].Svid = Svid then
          Inc(Result);
      end
      else if Connector^.PortModes[Index].Svid = Svid then
        Inc(Result);
    end;
end;

function NextSlot(const Used: array of Boolean): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Used) do
    if not Used[Index] then
      Exit(Index);
  Result := TypecErrorRange;
end;

{ ucsi_register_displayport. }
procedure RegisterDisplayPort(Connector: PUcsiAltConnector; Slot: LongInt; Svid: Word; ModeNumber: LongWord;
  Vdo: LongWord);
const
  AllAssignments = (1 shl DpPinAssignmentC) or (1 shl DpPinAssignmentD) or (1 shl DpPinAssignmentE);
var
  Dp: PUcsiDisplayPort;
  Mode: PTypecAltMode;
begin
  { The firmware's capabilities are not trusted. }
  Vdo := Vdo or DpCapabilityReceptacle;
  Vdo := Vdo or (AllAssignments shl 8) or (AllAssignments shl 16);
  Mode := @Connector^.PortModes[Slot];
  RegisterTypecPortMode(@Connector^.Port, Mode, Svid, ModeNumber, Vdo, False);
  Dp := @Connector^.DisplayPorts[Slot];
  ZeroMemory(Dp, SizeOf(Dp^));
  InitializeTypecWork(Dp^.Work, @DpWork, Dp);
  Dp^.Override := (Connector^.Features and UcsiCapabilityAltModeOverride) <> 0;
  Dp^.Offset := Slot;
  Dp^.Connector := Connector;
  Dp^.Mode := Mode;
  Mode^.Operations := @DisplayPortOperations;
  Mode^.OwnerData := Dp;
end;

{ ucsi_register_altmode. }
function RegisterMode(Connector: PUcsiAltConnector; Recipient: LongWord; Svid: Word; Vdo: LongWord): LongInt;
var
  Slot: LongInt;
  ModeNumber: LongInt;
begin
  if Recipient = UcsiRecipientConnectorModes then
  begin
    Slot := NextSlot(Connector^.PortModeUsed);
    if Slot < 0 then
      Exit(Slot);
    ModeNumber := NextModeNumber(Connector, False, Svid);
    if ModeNumber < 0 then
      Exit(ModeNumber);
    if (Svid = TypecDisplayPortSvid) or (Svid = TypecNvidiaVirtualLinkSvid) then
      RegisterDisplayPort(Connector, Slot, Svid, LongWord(ModeNumber), Vdo)
    else
      RegisterTypecPortMode(@Connector^.Port, @Connector^.PortModes[Slot], Svid, LongWord(ModeNumber), Vdo, False);
    Connector^.PortModeUsed[Slot] := True;
  end
  else
  begin
    Slot := NextSlot(Connector^.PartnerModeUsed);
    if Slot < 0 then
      Exit(Slot);
    ModeNumber := NextModeNumber(Connector, True, Svid);
    if ModeNumber < 0 then
      Exit(ModeNumber);
    Connector^.PartnerModeUsed[Slot] := True;
    { desc.mode_selection: ucsi_acpi has no add_partner_altmodes. }
    RegisterTypecPartnerMode(@Connector^.Port, @Connector^.PartnerModes[Slot], Svid, LongWord(ModeNumber), Vdo, False);
  end;
  Result := 0;
end;

function RegisterModes(Connector: PUcsiAltConnector; Recipient: LongWord): LongInt;
var
  Data: array[0..11] of Byte;
  Batch: array[0..1] of TUcsiAltEntry;
  Maximum: LongInt;
  Offset: LongInt;
  Length: LongInt;
  Count: LongInt;
  Entry: LongInt;
  Busy: LongInt;
begin
  Result := 0;
  if (Connector^.Features and UcsiCapabilityAltModeDetails) = 0 then
    Exit;
  if (Recipient = UcsiRecipientPartnerModes) and (UcsiPartnerModeCount(Connector) > 0) then
    Exit;
  Maximum := 30;
  if Recipient = UcsiRecipientConnectorModes then
    Maximum := Connector^.ModeCount;
  Offset := 0;
  Busy := 0;
  while Offset < Maximum do
  begin
    ZeroMemory(@Data, SizeOf(Data));
    Length := Connector^.SendCommand(Connector^.Context, UcsiCommandGetAlternateModes or (QWord(Recipient) shl 16) or
      (QWord(Connector^.Number) shl 24) or (QWord(Offset) shl 32), @Data[0], SizeOf(Data));
    { -EBUSY: again (bounded here). }
    if Length = TypecErrorBusy then
    begin
      Inc(Busy);
      if Busy > 16 then
        Exit(Length);
      Continue;
    end;
    if Length <= 0 then
      Exit(Length);
    { One asked for; some PPMs give two. }
    Count := Length div 6;
    if Count > 2 then
      Count := 2;
    Inc(Offset, Count);
    for Entry := 0 to Count - 1 do
    begin
      Batch[Entry].Svid := Data[Entry * 6] or (Word(Data[Entry * 6 + 1]) shl 8);
      Batch[Entry].Vdo := LongWord(Data[Entry * 6 + 2]) or (LongWord(Data[Entry * 6 + 3]) shl 8) or
        (LongWord(Data[Entry * 6 + 4]) shl 16) or (LongWord(Data[Entry * 6 + 5]) shl 24);
    end;
    for Entry := 0 to Count - 1 do
    begin
      if Batch[Entry].Svid = 0 then
        Exit(0);
      if IsDuplicate(Connector, Recipient, Batch[0 .. Count - 1], Entry) then
        Continue;
      Result := RegisterMode(Connector, Recipient, Batch[Entry].Svid, Batch[Entry].Vdo);
      if Result <> 0 then
        Exit;
    end;
    if Count = 0 then
      Exit(0);
  end;
end;

function UcsiRegisterPortModes(Connector: PUcsiAltConnector): LongInt;
begin
  Result := RegisterModes(Connector, UcsiRecipientConnectorModes);
end;

function UcsiRegisterPartnerModes(Connector: PUcsiAltConnector): LongInt;
begin
  Connector^.Port.PartnerPresent := True;
  if Connector^.Port.SvdmVersion < 0 then
    Connector^.Port.SvdmVersion := SvdmVersion2_0;
  Result := RegisterModes(Connector, UcsiRecipientPartnerModes);
end;

{ ucsi_displayport_remove_partner. }
procedure RemovePartnerState(Connector: PUcsiAltConnector; PortMode: PTypecAltMode);
var
  Dp: PUcsiDisplayPort;
begin
  if PortMode = nil then
    Exit;
  Dp := PUcsiDisplayPort(PortMode^.OwnerData);
  if Dp = nil then
    Exit;
  CancelTypecWork(@Connector^.Port, @Dp^.Work);
  Dp^.Data.Configuration := 0;
  Dp^.Data.Status := 0;
  Dp^.Initialized := False;
end;

procedure UcsiUnregisterPartnerModes(Connector: PUcsiAltConnector);
var
  Index: LongInt;
  PortMode: PTypecAltMode;
begin
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PartnerModeUsed[Index] then
    begin
      PortMode := TypecAltModeGetPartner(@Connector^.PartnerModes[Index]);
      if (Connector^.PartnerModes[Index].Svid = TypecDisplayPortSvid) or
        (Connector^.PartnerModes[Index].Svid = TypecNvidiaVirtualLinkSvid) then
        RemovePartnerState(Connector, PortMode);
      UnregisterTypecMode(@Connector^.PartnerModes[Index]);
      Connector^.PartnerModeUsed[Index] := False;
    end;
  Connector^.Port.PartnerPresent := False;
  Connector^.Port.SvdmVersion := -1;
  Connector^.Port.ActiveSvid := 0;
end;

procedure UcsiUnregisterPortModes(Connector: PUcsiAltConnector);
var
  Index: LongInt;
begin
  UcsiUnregisterPartnerModes(Connector);
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PortModeUsed[Index] then
    begin
      CancelTypecWork(@Connector^.Port, @Connector^.DisplayPorts[Index].Work);
      UnregisterTypecMode(@Connector^.PortModes[Index]);
      Connector^.PortModeUsed[Index] := False;
    end;
end;

procedure UcsiAltModeUpdateActive(Connector: PUcsiAltConnector);
var
  Current: Byte;
  Active: PTypecAltMode;
  Index: LongInt;
begin
  if CurrentCam(Connector, Current) < 0 then
  begin
    if Connector^.Version > $0100 then
      Exit;
    Current := $FF;
  end;
  Active := nil;
  if (Current < UcsiAltModeSlots) and Connector^.PortModeUsed[Current] then
    Active := TypecAltModeGetPartner(@Connector^.PortModes[Current]);
  for Index := 0 to UcsiAltModeSlots - 1 do
    if Connector^.PartnerModeUsed[Index] then
      TypecAltModeUpdateActive(@Connector^.PartnerModes[Index], @Connector^.PartnerModes[Index] = Active);
  if Active <> nil then
    Connector^.Port.ActiveSvid := Active^.Svid
  else
    Connector^.Port.ActiveSvid := 0;
end;

function UcsiCheckAltModes(Connector: PUcsiAltConnector): LongInt;
begin
  Result := UcsiRegisterPartnerModes(Connector);
  if UcsiPartnerModeCount(Connector) > 0 then
  begin
    UcsiAltModeUpdateActive(Connector);
    Result := 0;
  end;
end;

end.
