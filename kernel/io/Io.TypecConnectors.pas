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
  The USB Type-C connector class (Linux's drivers/usb/typec/class.c,
  Documentation/ABI/testing/sysfs-class-typec): each port as a class
  device "portN", what is plugged into it as "portN-partner", its cable
  as "portN-cable", and the alternate modes the partner is in as
  "portN-partner.M", with Linux's attributes and words:

    port: data_role ("[host] device"), power_role ("[source] sink"),
      port_type ("[dual] source sink"), vconn_source, power_operation_
      mode ("default", "1.5A", "3.0A", "usb_power_delivery"),
      orientation ("normal", "reverse", "unknown"), preferred_role,
      usb_typec_revision, usb_power_delivery_revision;
    partner: accessory_mode ("none", "analog_audio", "debug"),
      supports_usb_power_delivery, usb_mode ("usb2", "usb3", "usb4"),
      and the power contract (pd_voltage_mv, pd_current_ma,
      pd_power_max_mw: the usb_power_delivery directory's selected
      PDO, flattened);
    cable: type ("active", "passive"), plug_type ("type-c"), and the
      speed the controller found (speed, generation);
    alternate mode: svid ("ff01" DisplayPort, "8087" Thunderbolt),
      mode, active ("yes", "no"), description.

  A driver (cros-ec's, Drivers.ChromeEcTypec; UCSI's later) registers
  its ports and hands each port's state over whenever it reads it; the
  partner, cable and modes come and go with it. Passive level.
}
unit Io.TypecConnectors;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices;

const
  TypecOrientationUnknown = 0;
  TypecOrientationNormal = 1;
  TypecOrientationReverse = 2;
  TypecAccessoryNone = 0;
  TypecAccessoryAudio = 1;
  TypecAccessoryDebug = 2;
  TypecUsbMode2 = 2;
  TypecUsbMode3 = 3;
  TypecUsbMode4 = 4;
  TypecSvidDisplayPort = $FF01;
  TypecSvidThunderbolt = $8087;
  MaximumTypecModes = 2;

type
  TTypecPortState = record
    Connected: Boolean;
    PowerSource: Boolean;
    DataHost: Boolean;
    VconnSource: Boolean;
    DualPower: Boolean;
    DualData: Boolean;
    PdCapable: Boolean;
    Orientation: LongWord;
    Accessory: LongWord;
    UsbMode: LongWord;
    { The contract (millivolts, milliamperes, milliwatts). }
    VoltageMillivolts: LongWord;
    CurrentMilliamps: LongWord;
    MaximumMilliwatts: LongWord;
    CablePresent: Boolean;
    CableActive: Boolean;
    CableSpeed: LongWord;
    CableGeneration: LongWord;
    ModeCount: LongInt;
    ModeSvids: array[0..MaximumTypecModes - 1] of Word;
    ModeNumbers: array[0..MaximumTypecModes - 1] of LongWord;
    ModeActive: array[0..MaximumTypecModes - 1] of Boolean;
    { The policy engine's state ("SNK_READY"), for the port. }
    StateName: array[0..31] of Char;
  end;

  PTypecPort = ^TTypecPort;
  TTypecPort = record
    Node: PDeviceNode;
    Number: LongWord;
    Port: PClassDevice;
    Partner: PClassDevice;
    Cable: PClassDevice;
    Modes: array[0..MaximumTypecModes - 1] of PClassDevice;
    State: TTypecPortState;
    UsbPdRevision: LongWord;
  end;

{ Port Number of Node (portN). Passive level. }
function RegisterTypecPort(Node: PDeviceNode; Number: LongWord): PTypecPort;
procedure UnregisterTypecPort(Port: PTypecPort);
{ The port's state now: the partner, cable and modes follow. }
procedure UpdateTypecPort(Port: PTypecPort; constref State: TTypecPortState);
function TypecModeDescription(Svid: Word): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes;

type
  { What a child class device is of its port. }
  TTypecPart = (PartPort, PartPartner, PartCable, PartMode0, PartMode1);
  PTypecHandle = ^TTypecHandle;
  TTypecHandle = record
    { The port's record, or Saved once the port is taken away while
      its node is held (the part parked, serving its last state). }
    Port: PTypecPort;
    Part: TTypecPart;
    Saved: TTypecPort;
  end;

var
  Lock: TMutex;
  Ready: Boolean;
  Routines: TClassDeviceRoutines;

function TypecModeDescription(Svid: Word): PChar;
begin
  case Svid of
    TypecSvidDisplayPort: Result := 'DisplayPort';
    TypecSvidThunderbolt: Result := 'Thunderbolt3';
  else
    Result := '';
  end;
end;

procedure Choice(Text: PChar; Capacity: LongInt; First, Second: PChar; FirstChosen, Both: Boolean);
begin
  Text[0] := #0;
  if not Both then
  begin
    if FirstChosen then
      AppendText(Text, Capacity, First)
    else
      AppendText(Text, Capacity, Second);
    Exit;
  end;
  if FirstChosen then
    AppendText(Text, Capacity, '[');
  AppendText(Text, Capacity, First);
  if FirstChosen then
    AppendText(Text, Capacity, ']');
  AppendText(Text, Capacity, ' ');
  if not FirstChosen then
    AppendText(Text, Capacity, '[');
  AppendText(Text, Capacity, Second);
  if not FirstChosen then
    AppendText(Text, Capacity, ']');
end;

function OrientationText(Orientation: LongWord): PChar;
begin
  case Orientation of
    TypecOrientationNormal: Result := 'normal';
    TypecOrientationReverse: Result := 'reverse';
  else
    Result := 'unknown';
  end;
end;

function YesNo(Value: Boolean): PChar;
begin
  if Value then
    Result := 'yes'
  else
    Result := 'no';
end;

procedure DescribePort(constref Port: TTypecPort; var List: TClassAttributeList);
var
  Text: array[0..ClassAttributeTextLength - 1] of Char;
begin
  Choice(@Text[0], SizeOf(Text), 'host', 'device', Port.State.DataHost, Port.State.DualData);
  AddTextAttribute(List, 'data_role', @Text[0]);
  Choice(@Text[0], SizeOf(Text), 'source', 'sink', Port.State.PowerSource, Port.State.DualPower);
  AddTextAttribute(List, 'power_role', @Text[0]);
  if Port.State.DualPower then
    AddTextAttribute(List, 'port_type', '[dual] source sink')
  else if Port.State.PowerSource then
    AddTextAttribute(List, 'port_type', 'source')
  else
    AddTextAttribute(List, 'port_type', 'sink');
  AddTextAttribute(List, 'vconn_source', YesNo(Port.State.VconnSource));
  if Port.State.Connected and Port.State.PdCapable then
    AddTextAttribute(List, 'power_operation_mode', 'usb_power_delivery')
  else
    AddTextAttribute(List, 'power_operation_mode', 'default');
  if Port.State.Connected then
    AddTextAttribute(List, 'orientation', OrientationText(Port.State.Orientation))
  else
    AddTextAttribute(List, 'orientation', 'unknown');
  AddTextAttribute(List, 'preferred_role', 'none');
  AddTextAttribute(List, 'usb_typec_revision', '2.0');
  AddTextAttribute(List, 'usb_power_delivery_revision', '3.0');
  AddTextAttribute(List, 'pd_state', @Port.State.StateName[0]);
end;

procedure DescribePartner(constref Port: TTypecPort; var List: TClassAttributeList);
begin
  case Port.State.Accessory of
    TypecAccessoryAudio: AddTextAttribute(List, 'accessory_mode', 'analog_audio');
    TypecAccessoryDebug: AddTextAttribute(List, 'accessory_mode', 'debug');
  else
    AddTextAttribute(List, 'accessory_mode', 'none');
  end;
  AddTextAttribute(List, 'supports_usb_power_delivery', YesNo(Port.State.PdCapable));
  case Port.State.UsbMode of
    TypecUsbMode4: AddTextAttribute(List, 'usb_mode', 'usb4');
    TypecUsbMode3: AddTextAttribute(List, 'usb_mode', 'usb3');
  else
    AddTextAttribute(List, 'usb_mode', 'usb2');
  end;
  if Port.State.VoltageMillivolts <> 0 then
  begin
    AddIntegerAttribute(List, 'pd_voltage_mv', Port.State.VoltageMillivolts);
    AddIntegerAttribute(List, 'pd_current_ma', Port.State.CurrentMilliamps);
    AddIntegerAttribute(List, 'pd_power_max_mw', Port.State.MaximumMilliwatts);
  end;
end;

procedure DescribeCable(constref Port: TTypecPort; var List: TClassAttributeList);
begin
  if Port.State.CableActive then
    AddTextAttribute(List, 'type', 'active')
  else
    AddTextAttribute(List, 'type', 'passive');
  AddTextAttribute(List, 'plug_type', 'type-c');
  AddIntegerAttribute(List, 'speed', Port.State.CableSpeed);
  AddIntegerAttribute(List, 'generation', Port.State.CableGeneration);
end;

procedure DescribeMode(constref Port: TTypecPort; Index: LongInt; var List: TClassAttributeList);
var
  Text: array[0..7] of Char;
  Digit: LongInt;
begin
  Text[0] := #0;
  AppendHexText(@Text[0], SizeOf(Text), Port.State.ModeSvids[Index], 4);
  { svid_show's %04x. }
  for Digit := 0 to 3 do
    if Text[Digit] in ['A'..'F'] then
      Text[Digit] := Char(Ord(Text[Digit]) + 32);
  AddNamedAttribute(List, 'svid', Port.State.ModeSvids[Index], @Text[0]);
  AddIntegerAttribute(List, 'mode', Port.State.ModeNumbers[Index]);
  AddTextAttribute(List, 'active', YesNo(Port.State.ModeActive[Index]));
  AddTextAttribute(List, 'description', TypecModeDescription(Port.State.ModeSvids[Index]));
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Handle: PTypecHandle;
  Copy: TTypecPort;
begin
  Handle := PTypecHandle(Device^.ClassData);
  AcquireMutex(Lock);
  Copy := Handle^.Port^;
  ReleaseMutex(Lock);
  case Handle^.Part of
    PartPort: DescribePort(Copy, List);
    PartPartner: DescribePartner(Copy, List);
    PartCable: DescribeCable(Copy, List);
    PartMode0: DescribeMode(Copy, 0, List);
    PartMode1: DescribeMode(Copy, 1, List);
  end;
end;

procedure Release(Device: PClassDevice);
begin
  FreeKernelMemory(Device^.ClassData);
end;

procedure EnsureReady;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  Routines.Describe := @Describe;
  Routines.Release := @Release;
  Ready := True;
end;

function AddPart(Port: PTypecPort; Part: TTypecPart; ClassKind: LongWord; Suffix: PChar; KindText: PChar): PClassDevice;
var
  Handle: PTypecHandle;
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Handle := AllocateZeroedKernelMemory(SizeOf(TTypecHandle));
  LeaveLedgerOwner(PreviousOwner);
  if Handle = nil then
    Exit(nil);
  Handle^.Port := Port;
  Handle^.Part := Part;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'port');
  AppendDecimalText(@Name[0], SizeOf(Name), Port^.Number);
  AppendText(@Name[0], SizeOf(Name), Suffix);
  Result := RegisterClassDevice(Port^.Node, ClassKind, @Name[0], KindText, @Routines, Handle, Claimed);
  if Result = nil then
    FreeKernelMemory(Handle)
  else if Claimed then
  begin
    { A held part claimed back: it points at this port record now. }
    AcquireMutex(Lock);
    PTypecHandle(Result^.ClassData)^.Port := Port;
    ReleaseMutex(Lock);
    FreeKernelMemory(Handle);
  end;
end;

procedure DropPart(var Device: PClassDevice);
begin
  if Device = nil then
    Exit;
  UnregisterClassDevice(Device);
  Device := nil;
end;

function RegisterTypecPort(Node: PDeviceNode; Number: LongWord): PTypecPort;
var
  PreviousOwner: TLedgerOwner;
begin
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := AllocateZeroedKernelMemory(SizeOf(TTypecPort));
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    Exit;
  Result^.Node := Node;
  Result^.Number := Number;
  Result^.Port := AddPart(Result, PartPort, DeviceClassTypecPort, '', 'typec_port');
  if Result^.Port = nil then
  begin
    FreeKernelMemory(Result);
    Result := nil;
  end;
end;

procedure DropChildren(Port: PTypecPort);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumTypecModes - 1 do
    DropPart(Port^.Modes[Index]);
  DropPart(Port^.Cable);
  DropPart(Port^.Partner);
end;

{ Points Device's handle at its own copy of Port, so a parked part
  outlives the port's record. }
procedure KeepState(Port: PTypecPort; Device: PClassDevice);
var
  Handle: PTypecHandle;
begin
  if Device = nil then
    Exit;
  Handle := PTypecHandle(Device^.ClassData);
  AcquireMutex(Lock);
  Handle^.Saved := Port^;
  Handle^.Port := @Handle^.Saved;
  ReleaseMutex(Lock);
end;

procedure UnregisterTypecPort(Port: PTypecPort);
var
  Index: LongInt;
begin
  if Port = nil then
    Exit;
  for Index := 0 to MaximumTypecModes - 1 do
    KeepState(Port, Port^.Modes[Index]);
  KeepState(Port, Port^.Cable);
  KeepState(Port, Port^.Partner);
  KeepState(Port, Port^.Port);
  DropChildren(Port);
  DropPart(Port^.Port);
  FreeKernelMemory(Port);
end;

procedure UpdateTypecPort(Port: PTypecPort; constref State: TTypecPortState);
var
  Before: TTypecPortState;
  Index: LongInt;
  Suffix: array[0..15] of Char;
begin
  if Port = nil then
    Exit;
  AcquireMutex(Lock);
  Before := Port^.State;
  Port^.State := State;
  ReleaseMutex(Lock);
  if not State.Connected then
  begin
    DropChildren(Port);
    if Before.Connected then
      NoteClassDeviceChanged(Port^.Port, 'disconnected');
    Exit;
  end;
  if Port^.Partner = nil then
  begin
    Port^.Partner := AddPart(Port, PartPartner, DeviceClassTypecPartner, '-partner', 'typec_partner');
    NoteClassDeviceChanged(Port^.Port, 'connected');
  end
  else if (Before.PowerSource <> State.PowerSource) or (Before.DataHost <> State.DataHost) or
          (Before.VoltageMillivolts <> State.VoltageMillivolts) then
    NoteClassDeviceChanged(Port^.Port, 'roles or contract');
  if State.CablePresent and (Port^.Cable = nil) then
    Port^.Cable := AddPart(Port, PartCable, DeviceClassTypecCable, '-cable', 'typec_cable')
  else if not State.CablePresent then
    DropPart(Port^.Cable);
  for Index := 0 to MaximumTypecModes - 1 do
    if (Index < State.ModeCount) and (Port^.Modes[Index] = nil) then
    begin
      Suffix[0] := #0;
      AppendText(@Suffix[0], SizeOf(Suffix), '-partner.');
      AppendDecimalText(@Suffix[0], SizeOf(Suffix), Index);
      if Index = 0 then
        Port^.Modes[Index] := AddPart(Port, PartMode0, DeviceClassTypecAltMode, @Suffix[0], 'typec_alternate_mode')
      else
        Port^.Modes[Index] := AddPart(Port, PartMode1, DeviceClassTypecAltMode, @Suffix[0], 'typec_alternate_mode');
    end
    else if Index >= State.ModeCount then
      DropPart(Port^.Modes[Index]);
end;

end.
