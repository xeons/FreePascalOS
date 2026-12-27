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
  The DisplayPort alternate mode driver (Linux 7.3.7's drivers/usb/
  typec/altmodes/displayport.c), bound to a partner's DisplayPort mode
  (SVID ff01) on the alternate mode bus (Io.TypecAltModes):

    probe        the port must be the data host and the two ends must
                 share a pin assignment (DFP_D's against UFP_D's either
                 way round); a valid capability VDO; then Enter Mode
                 (through SOP' first when the cable plug has the mode),
                 unless the class's mode selection enters it;
    Enter ACK    the mode active, then Status Update (VDO 1: "DFP_D
                 connected");
    status       Switch to USB (configured): Configure with 0; Exit DP
                 mode: Exit Mode; a new connection: Configure with the
                 signalling both ends (and the plug) share and the pin
                 assignment chosen as Linux does (multi-function when
                 the sink prefers it and one is common, else the DP-only
                 ones, C when it is there), HPD held until configured;
                 otherwise HPD (and IRQ_HPD) reported to the connector;
    Configure    the mux to the safe state, then the VDM; its ACK
                 reports a held HPD and tells the mux the pin state
                 (TYPEC_DP_STATE_C..E); a NAK goes back to USB;
    Attention    a Status Update's object from the partner;
    Exit ACK     everything cleared, HPD low reported.

  HPD goes to the graphics side through TypecDisplayPortHotplugSink
  (drm_connector_oob_hotplug_event): the connector's firmware node is
  the port's "displayport" reference, else the port's own node. The
  sysfs words (configuration, pin_assignment, hpd, irq_hpd) are made by
  TypecDpConfigurationText and TypecDpPinAssignmentText, and the two
  writable ones by TypecDpSetConfiguration and TypecDpSetPinAssignment.
}
unit Io.TypecDisplayPort;

{$mode objfpc}

interface

uses
  Io.TypecAltModes;

const
  { enum dp_state. }
  DpStateIdle = 0;
  DpStateEnter = 1;
  DpStateEnterPrime = 2;
  DpStateUpdate = 3;
  DpStateConfigure = 4;
  DpStateConfigurePrime = 5;
  DpStateExit = 6;
  DpStateExitPrime = 7;
  MaximumDisplayPortModes = 8;

type
  { typec_displayport_data: what the mux is given with a DP state. }
  TTypecDisplayPortData = record
    Status: LongWord;
    Configuration: LongWord;
  end;
  PTypecDisplayPortData = ^TTypecDisplayPortData;

  PDpAltMode = ^TDpAltMode;
  TDpAltMode = record
    InUse: Boolean;
    Data: TTypecDisplayPortData;
    DataPrime: TTypecDisplayPortData;
    State: LongWord;
    Hpd: Boolean;
    PendingHpd: Boolean;
    PendingIrqHpd: Boolean;
    IrqHpdCount: LongWord;
    Work: TTypecWork;
    Mode: PTypecAltMode;
    PortMode: PTypecAltMode;
    PlugPrime: PTypecAltMode;
    ConnectorNode: Pointer;
    { The last error the work met (dev_err's), 0 if none. }
    LastError: LongInt;
  end;

  { drm_connector_oob_hotplug_event's side: FirmwareNode the connector's
    node (nil: none), Connected the HPD level. }
  TTypecHotplugSink = procedure(FirmwareNode: Pointer; Connected: Boolean);

var
  TypecDisplayPortHotplugSink: TTypecHotplugSink;

{ The driver on the bus (module_typec_altmode_driver). }
procedure RegisterTypecDisplayPortDriver;
procedure UnregisterTypecDisplayPortDriver;
function TypecDisplayPortDriver: PTypecAltModeDriver;
{ The driver's state of a partner mode (nil: not bound). }
function TypecDpState(Mode: PTypecAltMode): PDpAltMode;
{ configuration_store ("USB", "source", "sink") and pin_assignment_store
  ("A".."F"): 0 or a TypecError*. }
function TypecDpSetConfiguration(Mode: PTypecAltMode; Choice: PChar): LongInt;
function TypecDpSetPinAssignment(Mode: PTypecAltMode; Letter: PChar): LongInt;
{ configuration_show and pin_assignment_show (with the newline). }
procedure TypecDpConfigurationText(Mode: PTypecAltMode; Text: PChar; Capacity: LongInt);
procedure TypecDpPinAssignmentText(Mode: PTypecAltMode; Text: PChar; Capacity: LongInt);

implementation

uses
  Runtime.Memory,
  Io.UsbPdVdo;

var
  States: array[0..MaximumDisplayPortModes - 1] of TDpAltMode;
  Operations: TTypecAltModeOperations;
  CableOperations: TTypecCableOperations;
  Driver: TTypecAltModeDriver;

function TextEqual(A, B: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  { sysfs_match_string: a trailing newline is ignored. }
  while (A[Index] <> #0) and (A[Index] <> #10) and (B[Index] <> #0) and (A[Index] = B[Index]) do
    Inc(Index);
  Result := ((A[Index] = #0) or (A[Index] = #10)) and (B[Index] = #0);
end;

procedure Append(Text: PChar; Capacity: LongInt; var Length: LongInt; Part: PChar);
var
  Index: LongInt;
begin
  Index := 0;
  while (Part[Index] <> #0) and (Length < Capacity - 1) do
  begin
    Text[Length] := Part[Index];
    Inc(Length);
    Inc(Index);
  end;
  Text[Length] := #0;
end;

procedure ReportHotplug(Dp: PDpAltMode; Connected: Boolean);
begin
  if Assigned(TypecDisplayPortHotplugSink) then
    TypecDisplayPortHotplugSink(Dp^.ConnectorNode, Connected);
end;

procedure Schedule(Dp: PDpAltMode);
begin
  ScheduleTypecWork(Dp^.Mode^.Port, @Dp^.Work);
end;

function Header(Dp: PDpAltMode; Version, Command: LongWord): LongWord;
begin
  Result := MakeSvdmHeader(Dp^.Mode^.Svid, Version, Command, TypecDisplayPortMode, CommandTypeInitiator);
end;

{ dp_altmode_notify. }
function Notify(Dp: PDpAltMode): LongInt;
begin
  Result := TypecAltModeNotify(Dp^.Mode, DpConfigurationMuxState(Dp^.Data.Configuration), @Dp^.Data);
end;

{ dp_altmode_configure. }
function Configure(Dp: PDpAltMode; Connection: LongWord): LongInt;
var
  Pins: LongWord;
  Configuration: LongWord;
  Signalling: LongWord;
begin
  Pins := 0;
  Signalling := DpCapabilitySignalling(Dp^.PortMode^.Vdo) and DpCapabilitySignalling(Dp^.Mode^.Vdo);
  if Dp^.PlugPrime <> nil then
    Signalling := Signalling and DpCapabilitySignalling(Dp^.PlugPrime^.Vdo);
  Configuration := Signalling shl DpConfigurationSignallingShift;
  case Connection of
    DpStatusConnectionDisabled:
      Exit(0);
    DpStatusConnectionDfpD:
      begin
        Configuration := Configuration or DpConfigurationUfpUAsDfpD;
        Pins := DpCapabilityUfpDPins(Dp^.Mode^.Vdo) and DpCapabilityDfpDPins(Dp^.PortMode^.Vdo);
        if Dp^.PlugPrime <> nil then
          Pins := Pins and DpCapabilityDfpDPins(Dp^.PlugPrime^.Vdo);
      end;
    DpStatusConnectionUfpD, DpStatusConnectionBoth:
      begin
        { Both: first as the DP source. }
        Configuration := Configuration or DpConfigurationUfpUAsUfpD;
        Pins := DpCapabilityPinsAsUfpD(Dp^.Mode^.Vdo) and DpCapabilityPinsAsDfpD(Dp^.PortMode^.Vdo);
        if Dp^.PlugPrime <> nil then
          Pins := Pins and DpCapabilityUfpDPins(Dp^.PlugPrime^.Vdo);
      end;
  end;
  { The first pin assignment. }
  if DpConfigurationPins(Dp^.Data.Configuration) = 0 then
  begin
    if ((Dp^.Data.Status and DpStatusPreferMultiFunction) <> 0) and
      ((Pins and DpPinAssignmentMultiFunctionMask) <> 0) then
      Pins := Pins and DpPinAssignmentMultiFunctionMask
    else if (Pins and DpPinAssignmentDpOnlyMask) <> 0 then
    begin
      Pins := Pins and DpPinAssignmentDpOnlyMask;
      if (Pins and (1 shl DpPinAssignmentC)) <> 0 then
        Pins := 1 shl DpPinAssignmentC;
    end;
    if Pins = 0 then
      Exit(TypecErrorInvalid);
    Configuration := Configuration or DpConfigurationSetPins(Pins);
  end;
  Dp^.Data.Configuration := Configuration;
  if Dp^.PlugPrime <> nil then
    Dp^.DataPrime.Configuration := Configuration;
  Result := 0;
end;

function ConfigureState(Dp: PDpAltMode): LongWord;
begin
  if Dp^.PlugPrime <> nil then
    Result := DpStateConfigurePrime
  else
    Result := DpStateConfigure;
end;

{ dp_altmode_status_update. }
function StatusUpdate(Dp: PDpAltMode): LongInt;
var
  Configured: Boolean;
  Hpd: Boolean;
  IrqHpd: Boolean;
  Connection: LongWord;
begin
  Result := 0;
  Configured := DpConfigurationPins(Dp^.Data.Configuration) <> 0;
  Hpd := (Dp^.Data.Status and DpStatusHpdState) <> 0;
  IrqHpd := (Dp^.Data.Status and DpStatusIrqHpd) <> 0;
  Connection := DpStatusConnection(Dp^.Data.Status);
  if Configured and ((Dp^.Data.Status and DpStatusSwitchToUsb) <> 0) then
  begin
    Dp^.Data.Configuration := 0;
    Dp^.DataPrime.Configuration := 0;
    Dp^.State := ConfigureState(Dp);
  end
  else if (Dp^.Data.Status and DpStatusExitDpMode) <> 0 then
    Dp^.State := DpStateExit
  else if (Connection and DpConfigurationCurrently(Dp^.Data.Configuration)) = 0 then
  begin
    Result := Configure(Dp, Connection);
    if Result = 0 then
    begin
      Dp^.State := ConfigureState(Dp);
      if Dp^.Hpd <> Hpd then
      begin
        Dp^.Hpd := Hpd;
        Dp^.PendingHpd := True;
      end;
      if Dp^.Hpd and Dp^.PendingHpd and IrqHpd then
        Dp^.PendingIrqHpd := True;
    end;
  end
  else
  begin
    ReportHotplug(Dp, Hpd);
    Dp^.Hpd := Hpd;
    if Hpd and IrqHpd then
      Inc(Dp^.IrqHpdCount);
  end;
end;

{ dp_altmode_configured. }
function Configured(Dp: PDpAltMode): LongInt;
begin
  { An HPD change with the first status waits for the configuration. }
  if Dp^.PendingHpd then
  begin
    ReportHotplug(Dp, True);
    Dp^.PendingHpd := False;
    if Dp^.PendingIrqHpd then
    begin
      Inc(Dp^.IrqHpdCount);
      Dp^.PendingIrqHpd := False;
    end;
  end;
  Result := Notify(Dp);
end;

{ dp_altmode_configure_vdm. }
function ConfigureVdm(Dp: PDpAltMode; Configuration: LongWord): LongInt;
var
  Version: LongInt;
  Value: LongWord;
begin
  Version := TypecAltModeSvdmVersion(Dp^.Mode);
  if Version < 0 then
    Exit(Version);
  Result := TypecAltModeNotify(Dp^.Mode, TypecStateSafe, @Dp^.Data);
  if Result <> 0 then
    Exit;
  Value := Configuration;
  Result := TypecAltModeVdm(Dp^.Mode, Header(Dp, Version, DpCommandConfigure), @Value, 2);
  if Result <> 0 then
    Notify(Dp);
end;

function ConfigureVdmCable(Dp: PDpAltMode; Configuration: LongWord): LongInt;
var
  Version: LongInt;
  Value: LongWord;
begin
  Version := TypecAltModeCableSvdmVersion(Dp^.PlugPrime);
  if Version < 0 then
    Exit(Version);
  Value := Configuration;
  Result := TypecCableAltModeVdm(Dp^.PlugPrime, TypecPlugSopPrime, Header(Dp, Version, DpCommandConfigure),
    @Value, 2);
end;

procedure DisablePrime(Dp: PDpAltMode);
begin
  Dp^.PlugPrime := nil;
  Schedule(Dp);
end;

{ dp_altmode_work. }
procedure RunWork(Context: Pointer);
var
  Dp: PDpAltMode;
  Status: LongInt;
  Version: LongInt;
  Vdo: LongWord;
begin
  Dp := PDpAltMode(Context);
  case Dp^.State of
    DpStateEnter:
      begin
        Status := TypecAltModeEnter(Dp^.Mode, nil);
        if (Status <> 0) and (Status <> TypecErrorBusy) then
          Dp^.LastError := Status;
      end;
    DpStateEnterPrime:
      begin
        Status := TypecCableAltModeEnter(Dp^.Mode, TypecPlugSopPrime, nil);
        { The plug failed: without it. }
        if (Status <> 0) and (Status <> TypecErrorBusy) then
        begin
          Dp^.LastError := Status;
          Dp^.State := DpStateEnter;
          DisablePrime(Dp);
          Exit;
        end;
      end;
    DpStateUpdate:
      begin
        Version := TypecAltModeSvdmVersion(Dp^.Mode);
        if Version >= 0 then
        begin
          Vdo := 1;
          Status := TypecAltModeVdm(Dp^.Mode, Header(Dp, Version, DpCommandStatusUpdate), @Vdo, 2);
          if Status <> 0 then
            Dp^.LastError := Status;
        end;
      end;
    DpStateConfigure:
      begin
        Status := ConfigureVdm(Dp, Dp^.Data.Configuration);
        if Status <> 0 then
          Dp^.LastError := Status;
      end;
    DpStateConfigurePrime:
      begin
        Status := ConfigureVdmCable(Dp, Dp^.DataPrime.Configuration);
        if Status <> 0 then
        begin
          Dp^.LastError := Status;
          Dp^.State := DpStateConfigure;
          DisablePrime(Dp);
          Exit;
        end;
      end;
    DpStateExit:
      begin
        Status := TypecAltModeExit(Dp^.Mode);
        if Status <> 0 then
          Dp^.LastError := Status;
      end;
    DpStateExitPrime:
      begin
        Status := TypecCableAltModeExit(Dp^.PlugPrime, TypecPlugSopPrime);
        if Status <> 0 then
          Dp^.LastError := Status;
      end;
  end;
  Dp^.State := DpStateIdle;
end;

{ dp_altmode_attention. }
procedure Attention(Mode: PTypecAltMode; Vdo: LongWord);
var
  Dp: PDpAltMode;
  OldState: LongWord;
begin
  Dp := PDpAltMode(Mode^.DriverData);
  OldState := Dp^.State;
  Dp^.Data.Status := Vdo;
  StatusUpdate(Dp);
  Notify(Dp);
  if (OldState = DpStateIdle) and (Dp^.State <> DpStateIdle) then
    Schedule(Dp);
end;

{ dp_altmode_vdm: the port's answers. }
function Vdm(Mode: PTypecAltMode; HeaderValue: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
var
  Dp: PDpAltMode;
begin
  Dp := PDpAltMode(Mode^.DriverData);
  Result := 0;
  if Dp^.State <> DpStateIdle then
    Exit(TypecErrorBusy);
  case VdoCommandType(HeaderValue) of
    CommandTypeAck:
      case VdoCommand(HeaderValue) of
        CommandEnterMode:
          begin
            TypecAltModeUpdateActive(Mode, True);
            Dp^.State := DpStateUpdate;
          end;
        CommandExitMode:
          begin
            TypecAltModeUpdateActive(Mode, False);
            Dp^.Data.Status := 0;
            Dp^.Data.Configuration := 0;
            if Dp^.Hpd then
            begin
              ReportHotplug(Dp, False);
              Dp^.Hpd := False;
            end;
            if Dp^.PlugPrime <> nil then
              Dp^.State := DpStateExitPrime;
          end;
        DpCommandStatusUpdate:
          if Count >= 2 then
          begin
            Dp^.Data.Status := Vdos^;
            Result := StatusUpdate(Dp);
          end;
        DpCommandConfigure:
          Result := Configured(Dp);
      end;
    CommandTypeNak:
      case VdoCommand(HeaderValue) of
        DpCommandStatusUpdate:
          Dp^.State := DpStateExit;
        DpCommandConfigure:
          begin
            Dp^.Data.Configuration := 0;
            Result := Configured(Dp);
          end;
      end;
  end;
  if Dp^.State <> DpStateIdle then
    Schedule(Dp);
end;

{ dp_cable_altmode_vdm. }
function CableVdm(Mode: PTypecAltMode; Plug: LongInt; HeaderValue: LongWord; Vdos: PLongWord;
  Count: LongInt): LongInt;
var
  Dp: PDpAltMode;
begin
  Dp := PDpAltMode(Mode^.DriverData);
  Result := 0;
  if Dp^.State <> DpStateIdle then
    Exit(TypecErrorBusy);
  case VdoCommandType(HeaderValue) of
    CommandTypeAck:
      case VdoCommand(HeaderValue) of
        CommandEnterMode:
          begin
            TypecAltModeUpdateActive(Dp^.PlugPrime, True);
            Dp^.State := DpStateEnter;
          end;
        CommandExitMode:
          begin
            Dp^.DataPrime.Status := 0;
            Dp^.DataPrime.Configuration := 0;
            TypecAltModeUpdateActive(Dp^.PlugPrime, False);
          end;
        DpCommandConfigure:
          Dp^.State := DpStateConfigure;
      end;
    CommandTypeNak:
      if VdoCommand(HeaderValue) = DpCommandConfigure then
      begin
        Dp^.DataPrime.Configuration := 0;
        { Configure through SOP alone. }
        Dp^.PlugPrime := nil;
        Dp^.State := DpStateConfigure;
      end;
  end;
  if Dp^.State <> DpStateIdle then
    Schedule(Dp);
end;

{ dp_altmode_activate. }
function Activate(Mode: PTypecAltMode; Activating: Boolean): LongInt;
var
  Dp: PDpAltMode;
begin
  Dp := PDpAltMode(Mode^.DriverData);
  if not Activating then
    Exit(TypecAltModeExit(Mode));
  if Dp^.PlugPrime <> nil then
  begin
    Result := TypecCableAltModeEnter(Mode, TypecPlugSopPrime, nil);
    if Result >= 0 then
      Exit;
    Dp^.PlugPrime := nil;
  end;
  Result := TypecAltModeEnter(Mode, nil);
end;

function AllocateState: PDpAltMode;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumDisplayPortModes - 1 do
    if not States[Index].InUse then
    begin
      ZeroMemory(@States[Index], SizeOf(States[Index]));
      States[Index].InUse := True;
      Exit(@States[Index]);
    end;
  Result := nil;
end;

{ dp_altmode_probe. }
function Probe(Mode: PTypecAltMode): LongInt;
var
  PortMode: PTypecAltMode;
  Plug: PTypecAltMode;
  Dp: PDpAltMode;
  Capability: LongWord;
begin
  PortMode := TypecAltModeGetPartner(Mode);
  Plug := TypecAltModeGetPlug(Mode, TypecPlugSopPrime);
  Capability := DpCapabilityRoles(Mode^.Vdo);
  { The port can only be DFP_U. }
  if not TypecAltModeDataHost(Mode) then
    Exit(TypecErrorProtocol);
  { A pin assignment in common. }
  if ((DpCapabilityPinsAsDfpD(PortMode^.Vdo) and DpCapabilityPinsAsUfpD(Mode^.Vdo)) = 0) and
    ((DpCapabilityPinsAsUfpD(PortMode^.Vdo) and DpCapabilityPinsAsDfpD(Mode^.Vdo)) = 0) then
    Exit(TypecErrorNoDevice);
  { A capability with no pin assignment for it can never be configured. }
  if ((Capability = DpCapabilityDfpD) and (DpCapabilityPinsAsDfpD(Mode^.Vdo) = 0)) or
    ((Capability = DpCapabilityUfpD) and (DpCapabilityPinsAsUfpD(Mode^.Vdo) = 0)) then
    Exit(TypecErrorNoDevice);
  Dp := AllocateState;
  if Dp = nil then
    Exit(TypecErrorRange);
  InitializeTypecWork(Dp^.Work, @RunWork, Dp);
  Dp^.PortMode := PortMode;
  Dp^.Mode := Mode;
  Mode^.Description := 'DisplayPort';
  if Plug <> nil then
  begin
    Plug^.Description := 'Displayport';
    Plug^.CableOperations := @CableOperations;
  end;
  Dp^.PlugPrime := Plug;
  if Mode^.Port^.DisplayPortNode <> nil then
    Dp^.ConnectorNode := Mode^.Port^.DisplayPortNode
  else
    Dp^.ConnectorNode := Mode^.Port^.FirmwareNode;
  Mode^.DriverData := Dp;
  if Plug <> nil then
    Plug^.DriverData := Dp;
  if ((Mode^.Vdo and DpCapabilityReceptacle) <> 0) and TypecCableAltModeUnsupported(Mode) then
    Exit(0);
  Mode^.Operations := @Operations;
  if not Mode^.ModeSelection then
  begin
    if Plug <> nil then
      Dp^.State := DpStateEnterPrime
    else
      Dp^.State := DpStateEnter;
    Schedule(Dp);
  end;
  Result := 0;
end;

{ dp_altmode_remove. }
procedure Remove(Mode: PTypecAltMode);
var
  Dp: PDpAltMode;
begin
  Dp := PDpAltMode(Mode^.DriverData);
  if Dp = nil then
    Exit;
  CancelTypecWork(Mode^.Port, @Dp^.Work);
  Dp^.PlugPrime := nil;
  if Dp^.ConnectorNode <> nil then
    ReportHotplug(Dp, False);
  Dp^.InUse := False;
end;

function TypecDpState(Mode: PTypecAltMode): PDpAltMode;
begin
  if (Mode = nil) or (Mode^.Driver <> @Driver) then
    Exit(nil);
  Result := PDpAltMode(Mode^.DriverData);
end;

const
  ConfigurationWords: array[0..2] of PChar = ('USB', 'source', 'sink');
  PinLetters: array[0..DpPinAssignmentCount - 1] of PChar = ('A', 'B', 'C', 'D', 'E', 'F');

function TypecDpSetConfiguration(Mode: PTypecAltMode; Choice: PChar): LongInt;
var
  Dp: PDpAltMode;
  Connection: LongInt;
  Index: LongInt;
  Capability: LongWord;
  Configuration: LongWord;
begin
  Dp := TypecDpState(Mode);
  if Dp = nil then
    Exit(TypecErrorNoDevice);
  Connection := -1;
  for Index := 0 to High(ConfigurationWords) do
    if TextEqual(Choice, ConfigurationWords[Index]) then
      Connection := Index;
  if Connection < 0 then
    Exit(TypecErrorInvalid);
  if Dp^.State <> DpStateIdle then
    Exit(TypecErrorBusy);
  Capability := DpCapabilityRoles(Mode^.Vdo);
  if ((Connection = DpConfigurationDfpD) and ((Capability and DpCapabilityDfpD) = 0)) or
    ((Connection = DpConfigurationUfpD) and ((Capability and DpCapabilityUfpD) = 0)) then
    Exit(TypecErrorInvalid);
  Configuration := (Dp^.Data.Configuration and not LongWord(DpConfigurationDualD)) or LongWord(Connection);
  if Mode^.Active then
  begin
    Result := ConfigureVdm(Dp, Configuration);
    if Result <> 0 then
      Exit;
  end;
  Dp^.Data.Configuration := Configuration;
  Result := 0;
end;

{ get_current_pin_assignments. }
function CurrentPins(Dp: PDpAltMode): LongWord;
begin
  if DpConfigurationCurrently(Dp^.Data.Configuration) = DpConfigurationUfpUAsDfpD then
    Result := DpCapabilityPinsAsDfpD(Dp^.Mode^.Vdo)
  else
    Result := DpCapabilityPinsAsUfpD(Dp^.Mode^.Vdo);
end;

function TypecDpSetPinAssignment(Mode: PTypecAltMode; Letter: PChar): LongInt;
var
  Dp: PDpAltMode;
  Pin: LongInt;
  Index: LongInt;
  Configuration: LongWord;
begin
  Dp := TypecDpState(Mode);
  if Dp = nil then
    Exit(TypecErrorNoDevice);
  Pin := -1;
  for Index := 0 to DpPinAssignmentCount - 1 do
    if TextEqual(Letter, PinLetters[Index]) then
      Pin := Index;
  if Pin < 0 then
    Exit(TypecErrorInvalid);
  Configuration := DpConfigurationSetPins(LongWord(1) shl Pin);
  if (Configuration and Dp^.Data.Configuration) <> 0 then
    Exit(0);
  if Dp^.State <> DpStateIdle then
    Exit(TypecErrorBusy);
  if (DpConfigurationPins(Configuration) and CurrentPins(Dp)) = 0 then
    Exit(TypecErrorInvalid);
  Configuration := Configuration or (Dp^.Data.Configuration and not DpConfigurationPinAssignmentMask);
  { A Configure only once a configuration is set. }
  if Mode^.Active and (DpConfigurationCurrently(Dp^.Data.Configuration) <> 0) then
  begin
    Result := ConfigureVdm(Dp, Configuration);
    if Result <> 0 then
      Exit;
  end;
  Dp^.Data.Configuration := Configuration;
  Result := 0;
end;

procedure TypecDpConfigurationText(Mode: PTypecAltMode; Text: PChar; Capacity: LongInt);
var
  Dp: PDpAltMode;
  Length: LongInt;
  Capability: LongWord;
  Current: LongWord;
  Index: LongInt;
begin
  Length := 0;
  Text[0] := #0;
  Dp := TypecDpState(Mode);
  if Dp = nil then
    Exit;
  Capability := DpCapabilityRoles(Mode^.Vdo);
  Current := DpConfigurationCurrently(Dp^.Data.Configuration);
  if Current <> 0 then
    Append(Text, Capacity, Length, 'USB ')
  else
    Append(Text, Capacity, Length, '[USB] ');
  for Index := 1 to High(ConfigurationWords) do
    if LongWord(Index) = Current then
    begin
      Append(Text, Capacity, Length, '[');
      Append(Text, Capacity, Length, ConfigurationWords[Index]);
      Append(Text, Capacity, Length, '] ');
    end
    else if ((Index = DpConfigurationDfpD) and ((Capability and DpCapabilityDfpD) <> 0)) or
      ((Index = DpConfigurationUfpD) and ((Capability and DpCapabilityUfpD) <> 0)) then
    begin
      Append(Text, Capacity, Length, ConfigurationWords[Index]);
      Append(Text, Capacity, Length, ' ');
    end;
  if Length > 0 then
    Text[Length - 1] := #10;
end;

procedure TypecDpPinAssignmentText(Mode: PTypecAltMode; Text: PChar; Capacity: LongInt);
var
  Dp: PDpAltMode;
  Length: LongInt;
  Current: LongWord;
  Pins: LongWord;
  Index: LongInt;
begin
  Length := 0;
  Text[0] := #0;
  Dp := TypecDpState(Mode);
  if Dp = nil then
    Exit;
  Current := CountOrder(DpConfigurationPins(Dp^.Data.Configuration));
  Pins := CurrentPins(Dp);
  Index := 0;
  while (Pins <> 0) and (Index < DpPinAssignmentCount) do
  begin
    if (Pins and 1) <> 0 then
    begin
      if LongWord(Index) = Current then
      begin
        Append(Text, Capacity, Length, '[');
        Append(Text, Capacity, Length, PinLetters[Index]);
        Append(Text, Capacity, Length, '] ');
      end
      else
      begin
        Append(Text, Capacity, Length, PinLetters[Index]);
        Append(Text, Capacity, Length, ' ');
      end;
    end;
    Pins := Pins shr 1;
    Inc(Index);
  end;
  { No pin assignment in common: the newline alone. }
  if Length = 0 then
    Append(Text, Capacity, Length, ' ');
  Text[Length - 1] := #10;
end;

procedure SetUpTables;
begin
  Operations.Attention := @Attention;
  Operations.Vdm := @Vdm;
  Operations.Activate := @Activate;
  CableOperations.Vdm := @CableVdm;
  Driver.Name := 'typec_displayport';
  Driver.SvidCount := 1;
  Driver.Svids[0] := TypecDisplayPortSvid;
  Driver.Probe := @Probe;
  Driver.Remove := @Remove;
end;

procedure RegisterTypecDisplayPortDriver;
begin
  SetUpTables;
  RegisterTypecAltModeDriver(@Driver);
end;

procedure UnregisterTypecDisplayPortDriver;
begin
  UnregisterTypecAltModeDriver(@Driver);
end;

function TypecDisplayPortDriver: PTypecAltModeDriver;
begin
  Result := @Driver;
end;

end.
