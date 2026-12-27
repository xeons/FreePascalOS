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
  The USB Type-C alternate mode bus (Linux 7.3.7's drivers/usb/typec/
  bus.c and class.c's alternate mode half): a port's own alternate
  modes, the partner's and the cable plug's, each partner or plug mode
  bound to the port mode of the same SVID (typec_altmode_set_partner),
  alternate mode drivers matched by SVID to partner modes
  (typec_match) and probed, and the protocol between the two ends:

    enter, exit   the port's (or partner's) mode asks its other end to
                  enter or leave, after putting the connector's mux and
                  retimer in the USB safe state (typec_altmode_enter,
                  typec_altmode_exit);
    vdm           a VDM header and its objects to the other end;
    attention     an Attention's object to the other end's driver;
    notify        a new connector state (TYPEC_STATE_*, the DP pin
                  states) to the mux and retimer, then to the other end.

  A port's owner (the UCSI or cros-ec thread) calls everything here and
  runs the drivers' deferred work (Linux's schedule_work) with
  RunTypecPortWork, so one thread at a time touches a port's modes; no
  locks, plain Pascal (the host tests drive it).

  Errors are Linux's negative errno values (TypecError*).
}
unit Io.TypecAltModes;

{$mode objfpc}

interface

const
  TypecErrorPermission = -1;
  TypecErrorNoDevice = -19;
  TypecErrorBusy = -16;
  TypecErrorInvalid = -22;
  TypecErrorRange = -34;
  TypecErrorProtocol = -71;
  TypecErrorNotSupported = -95;
  TypecErrorNotConnected = -107;
  TypecErrorTimedOut = -110;

  MaximumTypecPortModes = 8;
  MaximumTypecPartnerModes = 8;
  MaximumTypecPlugModes = 4;
  MaximumTypecWork = 8;
  MaximumTypecDrivers = 4;
  { The plugs (typec_plug_index). }
  TypecPlugSopPrime = 0;
  TypecPlugSopDoublePrime = 1;

type
  TTypecAltModeKind = (TypecModeOfPort, TypecModeOfPartner, TypecModeOfPlug);

  PTypecAltMode = ^TTypecAltMode;
  PTypecAltPort = ^TTypecAltPort;

  TTypecAltModeOperations = record
    Enter: function(Mode: PTypecAltMode; Vdo: PLongWord): LongInt;
    Leave: function(Mode: PTypecAltMode): LongInt;
    Attention: procedure(Mode: PTypecAltMode; Vdo: LongWord);
    Vdm: function(Mode: PTypecAltMode; Header: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
    Notify: function(Mode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt;
    Activate: function(Mode: PTypecAltMode; Activate: Boolean): LongInt;
  end;
  PTypecAltModeOperations = ^TTypecAltModeOperations;

  TTypecCableOperations = record
    Enter: function(Mode: PTypecAltMode; Plug: LongInt; Vdo: PLongWord): LongInt;
    Leave: function(Mode: PTypecAltMode; Plug: LongInt): LongInt;
    Vdm: function(Mode: PTypecAltMode; Plug: LongInt; Header: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
  end;
  PTypecCableOperations = ^TTypecCableOperations;

  { typec_mux_state / typec_retimer_state. }
  TTypecSwitchState = record
    Mode: PTypecAltMode;
    State: LongWord;
    Data: Pointer;
  end;

  { A mux or a retimer (typec_mux_set, typec_retimer_set). }
  TTypecSwitch = record
    Context: Pointer;
    SetState: function(Context: Pointer; constref State: TTypecSwitchState): LongInt;
  end;

  TTypecAltMode = record
    Kind: TTypecAltModeKind;
    Port: PTypecAltPort;
    Svid: Word;
    Mode: LongWord;
    Vdo: LongWord;
    Active: Boolean;
    Registered: Boolean;
    { desc->mode_selection: the class's mode selection enters it, not
      the driver's probe. }
    ModeSelection: Boolean;
    Description: PChar;
    { The plug a plug mode is on (TypecPlugSop*). }
    PlugIndex: LongInt;
    Operations: PTypecAltModeOperations;
    CableOperations: PTypecCableOperations;
    { A port mode: the partner mode bound to it and the plugs'; a
      partner or plug mode: its port mode. }
    Partner: PTypecAltMode;
    Plugs: array[0..1] of PTypecAltMode;
    { The driver bound to a partner mode, and its data. }
    Driver: Pointer;
    DriverData: Pointer;
    { The mode's own driver data on a port mode (the port driver's). }
    OwnerData: Pointer;
  end;

  TTypecWorkRoutine = procedure(Context: Pointer);
  { A driver's deferred work (Linux's work_struct). }
  PTypecWork = ^TTypecWork;
  TTypecWork = record
    Pending: Boolean;
    Routine: TTypecWorkRoutine;
    Context: Pointer;
  end;

  { What the class knows of the cable (typec_cable_check_altmode_support). }
  TTypecCableKnowledge = record
    Present: Boolean;
    IdentityKnown: Boolean;
    IdentityHeader: LongWord;
    CableVdo: LongWord;
  end;

  TTypecAltPort = record
    { The port's data role is host (TYPEC_HOST). }
    DataHost: Boolean;
    { The negotiated SVDM versions (partner's, cable's); -1: none
      registered (typec_get_negotiated_svdm_version's -ENODEV). }
    SvdmVersion: LongInt;
    CableSvdmVersion: LongInt;
    PartnerPresent: Boolean;
    Cable: TTypecCableKnowledge;
    { The firmware node of the port and its "displayport" reference
      (nil: none), for the connector a DP driver reports HPD to. }
    FirmwareNode: Pointer;
    DisplayPortNode: Pointer;
    Mux: TTypecSwitch;
    Retimer: TTypecSwitch;
    PortModes: array[0..MaximumTypecPortModes - 1] of PTypecAltMode;
    PartnerModes: array[0..MaximumTypecPartnerModes - 1] of PTypecAltMode;
    PlugModes: array[0..MaximumTypecPlugModes - 1] of PTypecAltMode;
    Work: array[0..MaximumTypecWork - 1] of PTypecWork;
    { typec_altmode_state_update: the SVID of the partner's active mode. }
    ActiveSvid: Word;
  end;

  { An alternate mode driver (typec_altmode_driver). }
  PTypecAltModeDriver = ^TTypecAltModeDriver;
  TTypecAltModeDriver = record
    Name: PChar;
    SvidCount: LongInt;
    Svids: array[0..3] of Word;
    Probe: function(Mode: PTypecAltMode): LongInt;
    Remove: procedure(Mode: PTypecAltMode);
  end;

procedure InitializeTypecAltPort(out Port: TTypecAltPort);
{ typec_register_altmode for a port (Inactive: desc->inactive, the
  port mode starts not active), a partner or a plug: Mode is the
  caller's storage. False when the port has no room. }
function RegisterTypecPortMode(Port: PTypecAltPort; Mode: PTypecAltMode; Svid: Word; ModeNumber, Vdo: LongWord;
  Inactive: Boolean): Boolean;
function RegisterTypecPartnerMode(Port: PTypecAltPort; Mode: PTypecAltMode; Svid: Word; ModeNumber,
  Vdo: LongWord; ModeSelection: Boolean): Boolean;
function RegisterTypecPlugMode(Port: PTypecAltPort; Mode: PTypecAltMode; Plug: LongInt; Svid: Word;
  ModeNumber, Vdo: LongWord): Boolean;
{ typec_unregister_altmode: the driver removed (typec_remove: the safe
  state if it was active), the binding undone. }
procedure UnregisterTypecMode(Mode: PTypecAltMode);

procedure RegisterTypecAltModeDriver(Driver: PTypecAltModeDriver);
procedure UnregisterTypecAltModeDriver(Driver: PTypecAltModeDriver);

{ The common API (bus.c). }
function TypecAltModeNotify(Mode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt;
function TypecAltModeEnter(Mode: PTypecAltMode; Vdo: PLongWord): LongInt;
function TypecAltModeExit(Mode: PTypecAltMode): LongInt;
function TypecAltModeAttention(Mode: PTypecAltMode; Vdo: LongWord): LongInt;
function TypecAltModeVdm(Mode: PTypecAltMode; Header: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
function TypecCableAltModeEnter(Mode: PTypecAltMode; Plug: LongInt; Vdo: PLongWord): LongInt;
function TypecCableAltModeExit(Mode: PTypecAltMode; Plug: LongInt): LongInt;
function TypecCableAltModeVdm(Mode: PTypecAltMode; Plug: LongInt; Header: LongWord; Vdos: PLongWord;
  Count: LongInt): LongInt;
{ typec_altmode_get_partner: the port mode a partner mode is bound to. }
function TypecAltModeGetPartner(Mode: PTypecAltMode): PTypecAltMode;
function TypecAltModeGetPlug(Mode: PTypecAltMode; Plug: LongInt): PTypecAltMode;
{ typec_altmode_update_active. }
procedure TypecAltModeUpdateActive(Mode: PTypecAltMode; Active: Boolean);
function TypecAltModeSvdmVersion(Mode: PTypecAltMode): LongInt;
function TypecAltModeCableSvdmVersion(Mode: PTypecAltMode): LongInt;
{ The port's data role is host (typec_altmode_get_data_role). }
function TypecAltModeDataHost(Mode: PTypecAltMode): Boolean;
{ typec_cable_altmode_unsupported. }
function TypecCableAltModeUnsupported(Mode: PTypecAltMode): Boolean;
{ typec_match_altmode over the port's own modes. }
function TypecFindPortMode(Port: PTypecAltPort; Svid: Word; ModeNumber: LongWord): PTypecAltMode;

{ Work: Schedule marks it pending (once); RunTypecPortWork runs what is
  pending until nothing is (the owner's thread). }
procedure InitializeTypecWork(out Work: TTypecWork; Routine: TTypecWorkRoutine; Context: Pointer);
procedure ScheduleTypecWork(Port: PTypecAltPort; Work: PTypecWork);
procedure CancelTypecWork(Port: PTypecAltPort; Work: PTypecWork);
procedure RunTypecPortWork(Port: PTypecAltPort);

implementation

uses
  Runtime.Memory;

var
  Drivers: array[0..MaximumTypecDrivers - 1] of PTypecAltModeDriver;

procedure InitializeTypecAltPort(out Port: TTypecAltPort);
begin
  ZeroMemory(@Port, SizeOf(Port));
  Port.SvdmVersion := -1;
  Port.CableSvdmVersion := -1;
end;

procedure ClearMode(Mode: PTypecAltMode);
begin
  ZeroMemory(Mode, SizeOf(Mode^));
end;

{ typec_altmode_set_partner: a partner or plug mode bound to the port
  mode of its SVID. }
procedure SetPartner(Mode: PTypecAltMode);
var
  Index: LongInt;
  PortMode: PTypecAltMode;
begin
  PortMode := nil;
  for Index := 0 to MaximumTypecPortModes - 1 do
    if (Mode^.Port^.PortModes[Index] <> nil) and (Mode^.Port^.PortModes[Index]^.Svid = Mode^.Svid) then
    begin
      PortMode := Mode^.Port^.PortModes[Index];
      Break;
    end;
  if PortMode = nil then
    Exit;
  Mode^.Partner := PortMode;
  if Mode^.Kind = TypecModeOfPlug then
    PortMode^.Plugs[Mode^.PlugIndex] := Mode
  else
    PortMode^.Partner := Mode;
end;

{ typec_altmode_put_partner. }
procedure PutPartner(Mode: PTypecAltMode);
var
  PortMode: PTypecAltMode;
begin
  PortMode := Mode^.Partner;
  if PortMode = nil then
    Exit;
  if Mode^.Kind = TypecModeOfPlug then
  begin
    if PortMode^.Plugs[Mode^.PlugIndex] = Mode then
      PortMode^.Plugs[Mode^.PlugIndex] := nil;
  end
  else if PortMode^.Partner = Mode then
    PortMode^.Partner := nil;
  Mode^.Partner := nil;
end;

function DriverMatches(Driver: PTypecAltModeDriver; Svid: Word): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to Driver^.SvidCount - 1 do
    if Driver^.Svids[Index] = Svid then
      Exit(True);
end;

{ typec_probe. }
procedure BindDriver(Mode: PTypecAltMode);
var
  Index: LongInt;
begin
  if (Mode^.Kind <> TypecModeOfPartner) or (Mode^.Driver <> nil) then
    Exit;
  for Index := 0 to MaximumTypecDrivers - 1 do
    if (Drivers[Index] <> nil) and DriverMatches(Drivers[Index], Mode^.Svid) then
    begin
      { No port mode for it: the port does not support the mode. }
      if Mode^.Partner = nil then
        Exit;
      if Drivers[Index]^.Probe(Mode) = 0 then
        Mode^.Driver := Drivers[Index];
      Exit;
    end;
end;

function SetSwitches(PortMode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt; forward;

{ typec_remove. }
procedure UnbindDriver(Mode: PTypecAltMode);
var
  Driver: PTypecAltModeDriver;
begin
  Driver := PTypecAltModeDriver(Mode^.Driver);
  if Driver = nil then
    Exit;
  if Assigned(Driver^.Remove) then
    Driver^.Remove(Mode);
  if Mode^.Active then
  begin
    if Mode^.Partner <> nil then
      SetSwitches(Mode^.Partner, 0, nil);
    TypecAltModeUpdateActive(Mode, False);
  end;
  Mode^.Description := nil;
  Mode^.Operations := nil;
  Mode^.Driver := nil;
  Mode^.DriverData := nil;
end;

function AddTo(var Slots: array of PTypecAltMode; Mode: PTypecAltMode): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to High(Slots) do
    if Slots[Index] = nil then
    begin
      Slots[Index] := Mode;
      Exit(True);
    end;
end;

procedure RemoveFrom(var Slots: array of PTypecAltMode; Mode: PTypecAltMode);
var
  Index: LongInt;
begin
  for Index := 0 to High(Slots) do
    if Slots[Index] = Mode then
      Slots[Index] := nil;
end;

function RegisterTypecPortMode(Port: PTypecAltPort; Mode: PTypecAltMode; Svid: Word; ModeNumber, Vdo: LongWord;
  Inactive: Boolean): Boolean;
var
  Index: LongInt;
begin
  ClearMode(Mode);
  Mode^.Kind := TypecModeOfPort;
  Mode^.Port := Port;
  Mode^.Svid := Svid;
  Mode^.Mode := ModeNumber;
  Mode^.Vdo := Vdo;
  { Port modes are enabled by default. }
  Mode^.Active := not Inactive;
  Result := AddTo(Port^.PortModes, Mode);
  if not Result then
    Exit;
  Mode^.Registered := True;
  { Partner and plug modes registered before it find it now. }
  for Index := 0 to MaximumTypecPartnerModes - 1 do
    if (Port^.PartnerModes[Index] <> nil) and (Port^.PartnerModes[Index]^.Partner = nil) and
      (Port^.PartnerModes[Index]^.Svid = Svid) then
      SetPartner(Port^.PartnerModes[Index]);
end;

function RegisterTypecPartnerMode(Port: PTypecAltPort; Mode: PTypecAltMode; Svid: Word; ModeNumber,
  Vdo: LongWord; ModeSelection: Boolean): Boolean;
begin
  ClearMode(Mode);
  Mode^.Kind := TypecModeOfPartner;
  Mode^.Port := Port;
  Mode^.Svid := Svid;
  Mode^.Mode := ModeNumber;
  Mode^.Vdo := Vdo;
  Mode^.ModeSelection := ModeSelection;
  Result := AddTo(Port^.PartnerModes, Mode);
  if not Result then
    Exit;
  Mode^.Registered := True;
  SetPartner(Mode);
  BindDriver(Mode);
end;

function RegisterTypecPlugMode(Port: PTypecAltPort; Mode: PTypecAltMode; Plug: LongInt; Svid: Word;
  ModeNumber, Vdo: LongWord): Boolean;
begin
  ClearMode(Mode);
  Mode^.Kind := TypecModeOfPlug;
  Mode^.Port := Port;
  Mode^.Svid := Svid;
  Mode^.Mode := ModeNumber;
  Mode^.Vdo := Vdo;
  Mode^.PlugIndex := Plug;
  Result := AddTo(Port^.PlugModes, Mode);
  if not Result then
    Exit;
  Mode^.Registered := True;
  SetPartner(Mode);
end;

procedure UnregisterTypecMode(Mode: PTypecAltMode);
var
  Index: LongInt;
  Port: PTypecAltPort;
begin
  if (Mode = nil) or not Mode^.Registered then
    Exit;
  Port := Mode^.Port;
  case Mode^.Kind of
    TypecModeOfPartner:
      begin
        UnbindDriver(Mode);
        PutPartner(Mode);
        RemoveFrom(Port^.PartnerModes, Mode);
      end;
    TypecModeOfPlug:
      begin
        PutPartner(Mode);
        RemoveFrom(Port^.PlugModes, Mode);
      end;
    TypecModeOfPort:
      begin
        if Mode^.Partner <> nil then
        begin
          UnbindDriver(Mode^.Partner);
          Mode^.Partner^.Partner := nil;
          Mode^.Partner := nil;
        end;
        for Index := 0 to 1 do
          if Mode^.Plugs[Index] <> nil then
          begin
            Mode^.Plugs[Index]^.Partner := nil;
            Mode^.Plugs[Index] := nil;
          end;
        RemoveFrom(Port^.PortModes, Mode);
      end;
  end;
  Mode^.Registered := False;
end;

procedure RegisterTypecAltModeDriver(Driver: PTypecAltModeDriver);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumTypecDrivers - 1 do
    if Drivers[Index] = Driver then
      Exit;
  for Index := 0 to MaximumTypecDrivers - 1 do
    if Drivers[Index] = nil then
    begin
      Drivers[Index] := Driver;
      Exit;
    end;
end;

procedure UnregisterTypecAltModeDriver(Driver: PTypecAltModeDriver);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumTypecDrivers - 1 do
    if Drivers[Index] = Driver then
      Drivers[Index] := nil;
end;

{ typec_altmode_set_switches: the retimer, then the mux. }
function SetSwitches(PortMode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt;
var
  SwitchState: TTypecSwitchState;
begin
  Result := 0;
  SwitchState.Mode := PortMode;
  SwitchState.State := State;
  SwitchState.Data := Data;
  if Assigned(PortMode^.Port^.Retimer.SetState) then
  begin
    Result := PortMode^.Port^.Retimer.SetState(PortMode^.Port^.Retimer.Context, SwitchState);
    if Result <> 0 then
      Exit;
  end;
  if Assigned(PortMode^.Port^.Mux.SetState) then
    Result := PortMode^.Port^.Mux.SetState(PortMode^.Port^.Mux.Context, SwitchState);
end;

{ typec_altmode_set_state: the port end's switches. }
function SetState(Mode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt;
begin
  if Mode^.Kind = TypecModeOfPort then
    Result := SetSwitches(Mode, State, Data)
  else if Mode^.Partner <> nil then
    Result := SetSwitches(Mode^.Partner, State, Data)
  else
    Result := 0;
end;

function TypecAltModeNotify(Mode: PTypecAltMode; State: LongWord; Data: Pointer): LongInt;
var
  Other: PTypecAltMode;
begin
  if Mode = nil then
    Exit(0);
  Other := Mode^.Partner;
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if Mode^.Kind = TypecModeOfPort then
    Result := SetSwitches(Mode, State, Data)
  else
    Result := SetSwitches(Other, State, Data);
  if Result <> 0 then
    Exit;
  if (Other^.Operations <> nil) and Assigned(Other^.Operations^.Notify) then
    Result := Other^.Operations^.Notify(Other, State, Data);
end;

function TypecAltModeEnter(Mode: PTypecAltMode; Vdo: PLongWord): LongInt;
var
  Other: PTypecAltMode;
begin
  if (Mode = nil) or Mode^.Active then
    Exit(0);
  Other := Mode^.Partner;
  if (Other = nil) or (Other^.Operations = nil) or not Assigned(Other^.Operations^.Enter) then
    Exit(TypecErrorNotSupported);
  if (Other^.Kind = TypecModeOfPort) and not Other^.Active then
    Exit(TypecErrorPermission);
  { The USB safe state first. }
  Result := SetState(Mode, 0, nil);
  if Result <> 0 then
    Exit;
  Result := Other^.Operations^.Enter(Other, Vdo);
end;

function TypecAltModeExit(Mode: PTypecAltMode): LongInt;
var
  Other: PTypecAltMode;
begin
  if (Mode = nil) or not Mode^.Active then
    Exit(0);
  Other := Mode^.Partner;
  if (Other = nil) or (Other^.Operations = nil) or not Assigned(Other^.Operations^.Leave) then
    Exit(TypecErrorNotSupported);
  Result := SetState(Mode, 0, nil);
  if Result <> 0 then
    Exit;
  Result := Other^.Operations^.Leave(Other);
end;

function TypecAltModeAttention(Mode: PTypecAltMode; Vdo: LongWord): LongInt;
var
  Other: PTypecAltMode;
begin
  Other := Mode^.Partner;
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if (Other^.Operations <> nil) and Assigned(Other^.Operations^.Attention) then
    Other^.Operations^.Attention(Other, Vdo);
  Result := 0;
end;

function TypecAltModeVdm(Mode: PTypecAltMode; Header: LongWord; Vdos: PLongWord; Count: LongInt): LongInt;
var
  Other: PTypecAltMode;
begin
  if Mode = nil then
    Exit(0);
  Other := Mode^.Partner;
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if (Other^.Operations = nil) or not Assigned(Other^.Operations^.Vdm) then
    Exit(TypecErrorNotSupported);
  Result := Other^.Operations^.Vdm(Other, Header, Vdos, Count);
end;

function TypecCableAltModeEnter(Mode: PTypecAltMode; Plug: LongInt; Vdo: PLongWord): LongInt;
var
  Other: PTypecAltMode;
begin
  if (Mode = nil) or Mode^.Active then
    Exit(0);
  Other := Mode^.Partner;
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if not Other^.Active then
    Exit(TypecErrorPermission);
  if (Other^.CableOperations = nil) or not Assigned(Other^.CableOperations^.Enter) then
    Exit(TypecErrorNotSupported);
  Result := Other^.CableOperations^.Enter(Other, Plug, Vdo);
end;

function TypecCableAltModeExit(Mode: PTypecAltMode; Plug: LongInt): LongInt;
var
  Other: PTypecAltMode;
begin
  if (Mode = nil) or not Mode^.Active then
    Exit(0);
  Other := Mode^.Partner;
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if (Other^.CableOperations = nil) or not Assigned(Other^.CableOperations^.Leave) then
    Exit(TypecErrorNotSupported);
  Result := Other^.CableOperations^.Leave(Other, Plug);
end;

function TypecCableAltModeVdm(Mode: PTypecAltMode; Plug: LongInt; Header: LongWord; Vdos: PLongWord;
  Count: LongInt): LongInt;
var
  Other: PTypecAltMode;
begin
  if Mode = nil then
    Exit(0);
  if Mode^.Kind = TypecModeOfPlug then
    Other := Mode^.Partner
  else
    Other := Mode^.Plugs[Plug];
  if Other = nil then
    Exit(TypecErrorNoDevice);
  if (Other^.CableOperations = nil) or not Assigned(Other^.CableOperations^.Vdm) then
    Exit(TypecErrorNotSupported);
  Result := Other^.CableOperations^.Vdm(Other, Plug, Header, Vdos, Count);
end;

function TypecAltModeGetPartner(Mode: PTypecAltMode): PTypecAltMode;
begin
  if Mode = nil then
    Exit(nil);
  Result := Mode^.Partner;
end;

function TypecAltModeGetPlug(Mode: PTypecAltMode; Plug: LongInt): PTypecAltMode;
begin
  Result := nil;
  if (Mode = nil) or (Mode^.Partner = nil) or (Plug < 0) or (Plug > 1) then
    Exit;
  Result := Mode^.Partner^.Plugs[Plug];
end;

procedure TypecAltModeUpdateActive(Mode: PTypecAltMode; Active: Boolean);
begin
  if (Mode = nil) or (Mode^.Active = Active) then
    Exit;
  Mode^.Active := Active;
end;

function TypecAltModeSvdmVersion(Mode: PTypecAltMode): LongInt;
begin
  if not Mode^.Port^.PartnerPresent then
    Exit(TypecErrorNoDevice);
  Result := Mode^.Port^.SvdmVersion;
end;

function TypecAltModeCableSvdmVersion(Mode: PTypecAltMode): LongInt;
begin
  if not Mode^.Port^.Cable.Present then
    Exit(TypecErrorNoDevice);
  Result := Mode^.Port^.CableSvdmVersion;
end;

function TypecAltModeDataHost(Mode: PTypecAltMode): Boolean;
begin
  Result := Mode^.Port^.DataHost;
end;

function TypecCableAltModeUnsupported(Mode: PTypecAltMode): Boolean;
var
  Cable: TTypecCableKnowledge;
begin
  Result := False;
  Cable := Mode^.Port^.Cable;
  if not Cable.Present then
    Exit;
  { An e-marked cable with its SOP' modes. }
  if TypecAltModeGetPlug(Mode, TypecPlugSopPrime) <> nil then
    Exit;
  if not Cable.IdentityKnown then
    Exit;
  { Not e-marked. }
  if Cable.IdentityHeader = 0 then
    Exit(True);
  case (Cable.IdentityHeader shr 27) and 7 of
    3: Result := (Cable.CableVdo and 7) = 0;
    4: Result := True;
  end;
end;

function TypecFindPortMode(Port: PTypecAltPort; Svid: Word; ModeNumber: LongWord): PTypecAltMode;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to MaximumTypecPortModes - 1 do
    if (Port^.PortModes[Index] <> nil) and (Port^.PortModes[Index]^.Svid = Svid) and
      (Port^.PortModes[Index]^.Mode = ModeNumber) then
      Exit(Port^.PortModes[Index]);
end;

procedure InitializeTypecWork(out Work: TTypecWork; Routine: TTypecWorkRoutine; Context: Pointer);
begin
  Work.Pending := False;
  Work.Routine := Routine;
  Work.Context := Context;
end;

procedure ScheduleTypecWork(Port: PTypecAltPort; Work: PTypecWork);
var
  Index: LongInt;
  Free: LongInt;
begin
  if Work^.Pending then
    Exit;
  Free := -1;
  for Index := 0 to MaximumTypecWork - 1 do
    if Port^.Work[Index] = Work then
    begin
      Work^.Pending := True;
      Exit;
    end
    else if (Port^.Work[Index] = nil) and (Free < 0) then
      Free := Index;
  if Free < 0 then
    Exit;
  Port^.Work[Free] := Work;
  Work^.Pending := True;
end;

procedure CancelTypecWork(Port: PTypecAltPort; Work: PTypecWork);
var
  Index: LongInt;
begin
  Work^.Pending := False;
  for Index := 0 to MaximumTypecWork - 1 do
    if Port^.Work[Index] = Work then
      Port^.Work[Index] := nil;
end;

procedure RunTypecPortWork(Port: PTypecAltPort);
var
  Index: LongInt;
  Ran: Boolean;
  Work: PTypecWork;
  Rounds: LongInt;
begin
  { A bound on the rounds: a driver that schedules itself forever stops
    after 64. }
  Rounds := 0;
  repeat
    Ran := False;
    for Index := 0 to MaximumTypecWork - 1 do
    begin
      Work := Port^.Work[Index];
      if (Work <> nil) and Work^.Pending then
      begin
        Work^.Pending := False;
        Work^.Routine(Work^.Context);
        Ran := True;
      end;
    end;
    Inc(Rounds);
  until not Ran or (Rounds >= 64);
end;

end.
