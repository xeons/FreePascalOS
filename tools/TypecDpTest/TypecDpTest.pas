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
  The USB Type-C alternate mode bus, the DisplayPort alternate mode
  driver and UCSI's alternate modes against model partners
  (docs/architecture/usb-typec-displayport.md): the VDM encodings of
  pd_vdo.h and typec_dp.h, the pin assignment choices of
  dp_altmode_configure, the Enter / Status Update / Configure / Attention
  / Exit sequences with the mux states and the HPD reports, the probe's
  refusals, and UCSI's GET_ALTERNATE_MODES, GET_CURRENT_CAM and
  SET_NEW_CAM exchanges with a model PPM.
}
program TypecDpTest;

{$mode objfpc}

uses
  Io.UsbPdVdo,
  Io.TypecAltModes,
  Io.TypecDisplayPort,
  Io.UcsiAltModes;

var
  Checks: LongInt;
  Failures: LongInt;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name);
  end;
end;

procedure CheckValue(Actual, Expected: QWord; const Name: string);
begin
  Inc(Checks);
  if Actual <> Expected then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name, ': got $', HexStr(Actual, 8), ', expected $', HexStr(Expected, 8));
  end;
end;

{ --- What the connector side saw ------------------------------------- }

var
  HotplugReports: LongInt;
  LastHotplugNode: Pointer;
  LastHotplugConnected: Boolean;
  MuxStates: array[0..31] of LongWord;
  MuxCount: LongInt;

procedure NoteHotplug(FirmwareNode: Pointer; Connected: Boolean);
begin
  Inc(HotplugReports);
  LastHotplugNode := FirmwareNode;
  LastHotplugConnected := Connected;
end;

function NoteMux(Context: Pointer; constref State: TTypecSwitchState): LongInt;
begin
  if MuxCount <= High(MuxStates) then
    MuxStates[MuxCount] := State.State;
  Inc(MuxCount);
  Result := 0;
end;

procedure ResetNotes;
begin
  HotplugReports := 0;
  LastHotplugNode := nil;
  LastHotplugConnected := False;
  MuxCount := 0;
end;

{ --- A model port: answers the DP driver as a PD stack would ---------- }

type
  TModelPort = record
    Port: TTypecAltPort;
    PortMode: TTypecAltMode;
    PartnerMode: TTypecAltMode;
    Operations: TTypecAltModeOperations;
    { What the partner answers. }
    Status: LongWord;
    NakConfigure: Boolean;
    { What the port was asked. }
    Enters: LongInt;
    Exits: LongInt;
    VdmHeaders: array[0..15] of LongWord;
    VdmValues: array[0..15] of LongWord;
    VdmCount: LongInt;
    { The answer to send next (0: none). }
    ReplyHeader: LongWord;
    ReplyValue: LongWord;
    ReplyCount: LongInt;
  end;
  PModelPort = ^TModelPort;

var
  Model: TModelPort;
  ModelNode: LongInt;

function ModelEnter(Mode: PTypecAltMode; Vdo: PLongWord): LongInt;
begin
  Inc(Model.Enters);
  Model.ReplyHeader := MakeSvdmHeader(TypecDisplayPortSvid, 1, CommandEnterMode, 1, CommandTypeAck);
  Model.ReplyCount := 1;
  Result := 0;
end;

function ModelExit(Mode: PTypecAltMode): LongInt;
begin
  Inc(Model.Exits);
  Model.ReplyHeader := MakeSvdmHeader(TypecDisplayPortSvid, 1, CommandExitMode, 1, CommandTypeAck);
  Model.ReplyCount := 1;
  Result := 0;
end;

function ModelVdm(Mode: PTypecAltMode; Header: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
begin
  if Model.VdmCount <= High(Model.VdmHeaders) then
  begin
    Model.VdmHeaders[Model.VdmCount] := Header;
    if (Vdos <> nil) and (Count >= 2) then
      Model.VdmValues[Model.VdmCount] := Vdos^
    else
      Model.VdmValues[Model.VdmCount] := 0;
  end;
  Inc(Model.VdmCount);
  case VdoCommand(Header) of
    DpCommandStatusUpdate:
      begin
        Model.ReplyHeader := MakeSvdmHeader(TypecDisplayPortSvid, 1, DpCommandStatusUpdate, 1, CommandTypeAck);
        Model.ReplyValue := Model.Status;
        Model.ReplyCount := 2;
      end;
    DpCommandConfigure:
      begin
        if Model.NakConfigure then
          Model.ReplyHeader := MakeSvdmHeader(TypecDisplayPortSvid, 1, DpCommandConfigure, 1, CommandTypeNak)
        else
          Model.ReplyHeader := MakeSvdmHeader(TypecDisplayPortSvid, 1, DpCommandConfigure, 1, CommandTypeAck);
        Model.ReplyCount := 1;
      end;
  end;
  Result := 0;
end;

{ The work, then the partner's answers, until both are quiet. }
procedure Settle;
var
  Header: LongWord;
  Value: LongWord;
  Rounds: LongInt;
begin
  Rounds := 0;
  repeat
    RunTypecPortWork(@Model.Port);
    if Model.ReplyHeader = 0 then
      Break;
    Header := Model.ReplyHeader;
    Value := Model.ReplyValue;
    Model.ReplyHeader := 0;
    TypecAltModeVdm(@Model.PortMode, Header, @Value, Model.ReplyCount);
    Inc(Rounds);
  until Rounds > 20;
end;

const
  { A dock: UFP_D, a receptacle, pin assignments C, D and E as UFP_D. }
  DockVdo = DpCapabilityUfpD or DpCapabilityReceptacle or ($1C shl 16);
  { The port: DFP_D, a receptacle, C, D and E as DFP_D, HBR3. }
  PortVdo = DpCapabilityDfpD or DpCapabilityReceptacle or ($1C shl 8) or (1 shl 2);

procedure SetUpModel(DataHost: Boolean; PartnerVdo: LongWord);
begin
  FillChar(Model, SizeOf(Model), 0);
  InitializeTypecAltPort(Model.Port);
  Model.Port.DataHost := DataHost;
  Model.Port.PartnerPresent := True;
  Model.Port.SvdmVersion := SvdmVersion2_0;
  Model.Port.FirmwareNode := @ModelNode;
  Model.Port.Mux.SetState := @NoteMux;
  Model.Operations.Enter := @ModelEnter;
  Model.Operations.Leave := @ModelExit;
  Model.Operations.Vdm := @ModelVdm;
  RegisterTypecPortMode(@Model.Port, @Model.PortMode, TypecDisplayPortSvid, 1, PortVdo, False);
  Model.PortMode.Operations := @Model.Operations;
  ResetNotes;
  RegisterTypecPartnerMode(@Model.Port, @Model.PartnerMode, TypecDisplayPortSvid, 1, PartnerVdo, False);
end;

procedure TestEncodings;
begin
  CheckValue(MakeSvdmHeader($FF01, 1, CommandEnterMode, 1, CommandTypeInitiator), $FF01A104, 'Enter Mode header');
  CheckValue(MakeSvdmHeader($FF01, 1, DpCommandStatusUpdate, 1, 0), $FF01A110, 'Status Update header');
  CheckValue(MakeSvdmHeader($FF01, 1, DpCommandConfigure, 1, 0), $FF01A111, 'Configure header');
  CheckValue(MakeSvdmHeader($FF01, 0, CommandExitMode, 1, CommandTypeAck), $FF018145, 'Exit Mode ACK, SVDM 1.0');
  CheckValue(VdoCommandType($FF01A144), CommandTypeAck, 'command type of an ACK');
  CheckValue(VdoObjectPosition($FF01A144), 1, 'object position');
  CheckValue(VdoSvdmVersion($FF01A144), 1, 'SVDM version');
  CheckValue(DpCapabilityPinsAsUfpD(DockVdo), $1C, 'receptacle UFP_D pins');
  CheckValue(DpCapabilityPinsAsDfpD(DockVdo and not DpCapabilityReceptacle), $1C, 'plug: DFP_D read from UFP_D');
  CheckValue(CountOrder(1), 0, 'get_count_order(1)');
  CheckValue(CountOrder(4), 2, 'get_count_order(4)');
  CheckValue(CountOrder(8), 3, 'get_count_order(8)');
  CheckValue(CountOrder(6), 3, 'get_count_order(6)');
  CheckValue(DpConfigurationMuxState($0401), TypecDpStateC, 'pin C: TYPEC_DP_STATE_C');
  CheckValue(DpConfigurationMuxState($0801), TypecDpStateD, 'pin D: TYPEC_DP_STATE_D');
  CheckValue(DpConfigurationMuxState($1001), TypecDpStateE, 'pin E: TYPEC_DP_STATE_E');
  CheckValue(DpConfigurationMuxState(0), TypecStateUsb, 'no configuration: USB');
  CheckValue(UcsiSetNewCamCommand(1, True, 0, $0801), $000008010081000F, 'SET_NEW_CAM enter, pin D');
  CheckValue(UcsiSetNewCamCommand(2, False, 1, 0), $000000000102000F, 'SET_NEW_CAM leave');
end;

procedure TestEnterAndConfigure(PreferMultiFunction: Boolean; ExpectedConfiguration, ExpectedMux: LongWord;
  const Name: string);
var
  Dp: PDpAltMode;
begin
  SetUpModel(True, DockVdo);
  Check(Model.PartnerMode.Driver = TypecDisplayPortDriver, Name + ': driver bound');
  Model.Status := DpStatusConnectionDfpD or DpStatusEnabled or DpStatusHpdState;
  if PreferMultiFunction then
    Model.Status := Model.Status or DpStatusPreferMultiFunction;
  Settle;
  Dp := TypecDpState(@Model.PartnerMode);
  Check(Model.Enters = 1, Name + ': Enter Mode sent once');
  Check(Model.PartnerMode.Active, Name + ': the mode active after the ACK');
  CheckValue(Model.VdmHeaders[0], $FF01A110, Name + ': Status Update');
  CheckValue(Model.VdmValues[0], 1, Name + ': Status Update says DFP_D connected');
  CheckValue(Model.VdmHeaders[1], $FF01A111, Name + ': Configure');
  CheckValue(Model.VdmValues[1], ExpectedConfiguration, Name + ': the configuration');
  CheckValue(Dp^.Data.Configuration, ExpectedConfiguration, Name + ': kept');
  { Safe for Enter, safe for Configure, then the pin state. }
  Check(MuxCount >= 3, Name + ': mux told three times');
  CheckValue(MuxStates[0], TypecStateSafe, Name + ': safe before Enter');
  CheckValue(MuxStates[MuxCount - 1], ExpectedMux, Name + ': the pin state at the end');
  Check((HotplugReports = 1) and LastHotplugConnected, Name + ': HPD high once configured');
  Check(LastHotplugNode = @ModelNode, Name + ': reported to the port''s node');
  Check(Dp^.State = DpStateIdle, Name + ': idle at the end');
end;

procedure TestAttentionAndExit;
var
  Dp: PDpAltMode;
  Text: array[0..63] of Char;
begin
  SetUpModel(True, DockVdo);
  Model.Status := DpStatusConnectionDfpD or DpStatusEnabled;
  Settle;
  Dp := TypecDpState(@Model.PartnerMode);
  Check(HotplugReports = 0, 'no HPD: nothing reported');
  { The monitor comes: Attention with HPD high. }
  TypecAltModeAttention(@Model.PortMode, DpStatusConnectionDfpD or DpStatusEnabled or DpStatusHpdState);
  Settle;
  Check((HotplugReports = 1) and LastHotplugConnected, 'Attention HPD high reported');
  Check(Dp^.Hpd, 'hpd kept');
  { IRQ_HPD with HPD high. }
  TypecAltModeAttention(@Model.PortMode, DpStatusConnectionDfpD or DpStatusEnabled or DpStatusHpdState or
    DpStatusIrqHpd);
  Settle;
  CheckValue(Dp^.IrqHpdCount, 1, 'IRQ_HPD counted');
  TypecAltModeAttention(@Model.PortMode, DpStatusConnectionDfpD or DpStatusEnabled);
  Settle;
  Check((HotplugReports = 3) and not LastHotplugConnected, 'Attention HPD low reported');
  TypecDpConfigurationText(@Model.PartnerMode, @Text[0], SizeOf(Text));
  Check(string(PChar(@Text[0])) = 'USB [source] sink' + #10, 'configuration text: ' + PChar(@Text[0]));
  { Switch to USB: Configure with 0, the mux back to USB. }
  TypecAltModeAttention(@Model.PortMode, DpStatusConnectionDfpD or DpStatusEnabled or DpStatusSwitchToUsb);
  Settle;
  CheckValue(Model.VdmValues[Model.VdmCount - 1], 0, 'switch to USB: Configure 0');
  CheckValue(MuxStates[MuxCount - 1], TypecStateUsb, 'switch to USB: the mux in USB');
  { Exit DP mode asked by the partner. }
  TypecAltModeAttention(@Model.PortMode, DpStatusExitDpMode);
  Settle;
  Check(Model.Exits = 1, 'Exit Mode sent');
  Check(not Model.PartnerMode.Active, 'inactive after the Exit ACK');
  CheckValue(Dp^.Data.Status, 0, 'status cleared');
end;

procedure TestConfigureNak;
var
  Dp: PDpAltMode;
begin
  SetUpModel(True, DockVdo);
  Model.Status := DpStatusConnectionDfpD or DpStatusEnabled or DpStatusHpdState;
  Model.NakConfigure := True;
  Settle;
  Dp := TypecDpState(@Model.PartnerMode);
  CheckValue(Dp^.Data.Configuration, 0, 'Configure NAK: back to USB');
  CheckValue(MuxStates[MuxCount - 1], TypecStateUsb, 'Configure NAK: the mux in USB');
end;

procedure TestProbeRefusals;
begin
  SetUpModel(False, DockVdo);
  Check(Model.PartnerMode.Driver = nil, 'not the data host: not bound (EPROTO)');
  { No pin assignment in common: a plug-type partner with only A. }
  SetUpModel(True, DpCapabilityUfpD or DpCapabilityReceptacle or ($01 shl 16));
  Check(Model.PartnerMode.Driver = nil, 'no common pin assignment: not bound');
  { UFP_D claimed with no UFP_D pin assignment. }
  SetUpModel(True, DpCapabilityUfpD or DpCapabilityReceptacle or ($1C shl 8));
  Check(Model.PartnerMode.Driver = nil, 'UFP_D without its pins: not bound');
  { A receptacle partner behind a cable that is not e-marked. }
  FillChar(Model, SizeOf(Model), 0);
  InitializeTypecAltPort(Model.Port);
  Model.Port.DataHost := True;
  Model.Port.PartnerPresent := True;
  Model.Port.SvdmVersion := 1;
  Model.Port.Cable.Present := True;
  Model.Port.Cable.IdentityKnown := True;
  Model.Port.Cable.IdentityHeader := 0;
  Model.Operations.Enter := @ModelEnter;
  RegisterTypecPortMode(@Model.Port, @Model.PortMode, TypecDisplayPortSvid, 1, PortVdo, False);
  Model.PortMode.Operations := @Model.Operations;
  RegisterTypecPartnerMode(@Model.Port, @Model.PartnerMode, TypecDisplayPortSvid, 1, DockVdo, False);
  RunTypecPortWork(@Model.Port);
  Check((Model.PartnerMode.Driver <> nil) and (Model.Enters = 0), 'unsupported cable: bound, no Enter');
  { A USB2-only passive cable. }
  Model.Port.Cable.IdentityHeader := LongWord(3) shl 27;
  Model.Port.Cable.CableVdo := 0;
  Check(TypecCableAltModeUnsupported(@Model.PartnerMode), 'USB 2 passive cable: unsupported');
  Model.Port.Cable.CableVdo := 2;
  Check(not TypecCableAltModeUnsupported(@Model.PartnerMode), 'USB 3 passive cable: supported');
end;

procedure TestPinAssignmentStore;
var
  Text: array[0..63] of Char;
begin
  SetUpModel(True, DpCapabilityDfpDAndUfpD or DpCapabilityReceptacle or ($1C shl 16) or ($1C shl 8));
  Model.Status := DpStatusConnectionDfpD or DpStatusEnabled;
  Settle;
  CheckValue(TypecDpState(@Model.PartnerMode)^.Data.Configuration, $0401, 'C chosen by default');
  TypecDpPinAssignmentText(@Model.PartnerMode, @Text[0], SizeOf(Text));
  Check(string(PChar(@Text[0])) = '[C] D E' + #10, 'pin_assignment text: ' + PChar(@Text[0]));
  CheckValue(TypecDpSetPinAssignment(@Model.PartnerMode, 'D'), 0, 'pin_assignment D accepted');
  CheckValue(Model.VdmValues[Model.VdmCount - 1], $0801, 'Configure sent with D');
  Check(TypecDpSetPinAssignment(@Model.PartnerMode, 'G') = TypecErrorInvalid, 'G refused');
  Check(TypecDpSetConfiguration(@Model.PartnerMode, 'sink') = 0, 'configuration sink accepted');
end;

{ --- UCSI with a model PPM ---------------------------------------------- }

type
  TModelPpm = record
    PortSvid: Word;
    PortMid: LongWord;
    PartnerSvid: Word;
    PartnerMid: LongWord;
    PortModesGiven: LongInt;
    CurrentCam: Byte;
    Commands: array[0..63] of QWord;
    CommandCount: LongInt;
  end;

var
  Ppm: TModelPpm;
  Ucsi: TUcsiAltConnector;

function PpmCommand(Context: Pointer; Command: QWord; Data: PByte; Size: LongWord): LongInt;
var
  Recipient: LongWord;
  Offset: LongWord;
  Svid: Word;
  Mid: LongWord;
begin
  if Ppm.CommandCount <= High(Ppm.Commands) then
    Ppm.Commands[Ppm.CommandCount] := Command;
  Inc(Ppm.CommandCount);
  Result := 0;
  case Command and $FF of
    UcsiCommandGetAlternateModes:
      begin
        Recipient := (Command shr 16) and 7;
        Offset := (Command shr 32) and $FF;
        if Recipient = UcsiRecipientConnectorModes then
        begin
          Svid := Ppm.PortSvid;
          Mid := Ppm.PortMid;
        end
        else
        begin
          Svid := Ppm.PartnerSvid;
          Mid := Ppm.PartnerMid;
        end;
        FillChar(Data^, Size, 0);
        if Offset = 0 then
        begin
          Data[0] := Svid and $FF;
          Data[1] := Svid shr 8;
          PLongWord(@Data[2])^ := Mid;
        end;
        Result := 6;
      end;
    UcsiCommandGetCurrentCam:
      begin
        Data^ := Ppm.CurrentCam;
        Result := 1;
      end;
    UcsiSetNewCam:
      if ((Command shr 23) and 1) <> 0 then
        Ppm.CurrentCam := (Command shr 24) and $FF
      else
        Ppm.CurrentCam := $FF;
  end;
end;

function FindCommand(Code: Byte): QWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Ppm.CommandCount - 1 do
    if (Ppm.Commands[Index] and $FF) = Code then
      Result := Ppm.Commands[Index];
end;

procedure SetUpUcsi(Override: Boolean; CurrentCam: Byte);
var
  Features: Word;
begin
  FillChar(Ppm, SizeOf(Ppm), 0);
  Ppm.PortSvid := TypecDisplayPortSvid;
  Ppm.PortMid := $00000405;
  Ppm.PartnerSvid := TypecDisplayPortSvid;
  Ppm.PartnerMid := DockVdo;
  Ppm.CurrentCam := CurrentCam;
  Features := UcsiCapabilityAltModeDetails;
  if Override then
    Features := Features or UcsiCapabilityAltModeOverride;
  InitializeUcsiAltConnector(Ucsi, nil, @PpmCommand, 1, $0200, Features, 1);
  Ucsi.Port.DataHost := True;
  Ucsi.Port.FirmwareNode := @ModelNode;
  Ucsi.Port.Mux.SetState := @NoteMux;
  ResetNotes;
end;

procedure TestUcsi;
var
  Dp: PDpAltMode;
begin
  { The OS may override modes and nothing is entered yet. }
  SetUpUcsi(True, $FF);
  CheckValue(UcsiRegisterPortModes(@Ucsi), 0, 'UCSI: the port''s modes');
  CheckValue(UcsiPortModeCount(@Ucsi), 1, 'UCSI: one port mode');
  { ucsi_register_displayport's VDO: receptacle, C/D/E both ways. }
  CheckValue(Ucsi.PortModes[0].Vdo, $001C1C45, 'UCSI: the port mode''s VDO completed');
  CheckValue(UcsiCheckAltModes(@Ucsi), 0, 'UCSI: the partner''s modes');
  CheckValue(UcsiPartnerModeCount(@Ucsi), 1, 'UCSI: one partner mode');
  CheckValue(Ucsi.PartnerModes[0].Mode, 1, 'UCSI: mode number 1');
  RunTypecPortWork(@Ucsi.Port);
  Dp := TypecDpState(@Ucsi.PartnerModes[0]);
  Check(Dp <> nil, 'UCSI: the DP driver bound');
  Check(Ucsi.PartnerModes[0].Active, 'UCSI: the partner mode active');
  { The fake Status Update says DFP_D connected and prefers multi-function
    (pin D in the partner's UFP_D pins): D is configured. }
  CheckValue(Dp^.Data.Configuration, $0801, 'UCSI: configured with D');
  CheckValue(FindCommand(UcsiSetNewCam), UcsiSetNewCamCommand(1, True, 0, $0801), 'UCSI: SET_NEW_CAM sent');
  CheckValue(MuxStates[MuxCount - 1], TypecDpStateD, 'UCSI: the mux in DP state D');
  Check(HotplugReports = 0, 'UCSI: no HPD from the PPM''s status');
  CheckValue(Ucsi.FailedHeader, 0, 'UCSI: no VDM failed');
  { Unplugged. }
  UcsiUnregisterPartnerModes(@Ucsi);
  CheckValue(UcsiPartnerModeCount(@Ucsi), 0, 'UCSI: partner modes gone');
  Check(Ucsi.DisplayPorts[0].Data.Configuration = 0, 'UCSI: the DP state cleared');

  { The PPM entered DisplayPort itself (CAM 0): Enter answers 0, nothing more. }
  SetUpUcsi(False, 0);
  UcsiRegisterPortModes(@Ucsi);
  UcsiCheckAltModes(@Ucsi);
  RunTypecPortWork(@Ucsi.Port);
  Check(Ucsi.PartnerModes[0].Active, 'UCSI, PPM in DP: the partner mode active from GET_CURRENT_CAM');
  CheckValue(FindCommand(UcsiSetNewCam), 0, 'UCSI, PPM in DP: no SET_NEW_CAM');
  CheckValue(TypecDpState(@Ucsi.PartnerModes[0])^.Data.Configuration, 0, 'UCSI, PPM in DP: not configured by the OS');
  CheckValue(Ucsi.Port.ActiveSvid, TypecDisplayPortSvid, 'UCSI, PPM in DP: the partner''s active SVID');

  { No override and nothing entered: configured without SET_NEW_CAM. }
  SetUpUcsi(False, $FF);
  UcsiRegisterPortModes(@Ucsi);
  UcsiCheckAltModes(@Ucsi);
  RunTypecPortWork(@Ucsi.Port);
  CheckValue(TypecDpState(@Ucsi.PartnerModes[0])^.Data.Configuration, $0801, 'UCSI, no override: configured');
  CheckValue(FindCommand(UcsiSetNewCam), 0, 'UCSI, no override: no SET_NEW_CAM');
  Check(Ucsi.DisplayPorts[0].Initialized, 'UCSI, no override: initialized');

  { Without ALT_MODE_DETAILS nothing is asked. }
  InitializeUcsiAltConnector(Ucsi, nil, @PpmCommand, 1, $0200, 0, 1);
  Ppm.CommandCount := 0;
  CheckValue(UcsiRegisterPortModes(@Ucsi), 0, 'UCSI, no details: nothing');
  CheckValue(Ppm.CommandCount, 0, 'UCSI, no details: no command');
end;

begin
  TypecDisplayPortHotplugSink := @NoteHotplug;
  RegisterTypecDisplayPortDriver;
  TestEncodings;
  TestEnterAndConfigure(False, $0401, TypecDpStateC, 'pin C');
  TestEnterAndConfigure(True, $0801, TypecDpStateD, 'multi-function, pin D');
  TestAttentionAndExit;
  TestConfigureNak;
  TestProbeRefusals;
  TestPinAssignmentStore;
  TestUcsi;
  WriteLn('typec-dp-test: ', Checks - Failures, ' of ', Checks, ' checks passed');
  if Failures > 0 then
    Halt(1);
end.
