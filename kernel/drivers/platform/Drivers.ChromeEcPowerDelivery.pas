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

  The command numbers and the parameter and response layouts are those
  of the Chromium OS embedded controller's host interface
  (include/ec_commands.h, Copyright The ChromiumOS Authors,
  BSD-3-Clause).
}

{
  The ChromeOS embedded controller's USB Power Delivery and keyboard
  backlight commands: what goes over the wire (Drivers.ChromeEcLpc moves
  it, Drivers.FrameworkUsbPorts and Drivers.FrameworkEc ask).

  Every one of them only reads, but the keyboard backlight's setter:
  - EC_CMD_GET_CMD_VERSIONS (08h, version 1: a 16-bit command): the
    versions of a command the controller takes (bit N, version N);
  - EC_CMD_USB_PD_PORTS (102h): how many USB-C ports it manages;
  - EC_CMD_USB_PD_POWER_INFO (103h, a port): the port's power role
    (nothing, source, sink, sink not charging), the charger's type (PD,
    Type-C current, BC 1.2, ...), whether the partner can be both, the
    voltage now and at most (mV), the current at most and the limit
    taken (mA), and the most power offered (uW);
  - EC_CMD_USB_PD_CONTROL (101h, a port and "no change" in every field,
    which makes it a question): whether a partner is connected and can
    speak PD, the power and data roles, the polarity, the protocol
    state's name, and in version 2 the CC state, the DisplayPort pin
    assignment and the cable;
  - EC_CMD_USB_PD_MUX_INFO (11Ah, a port): what the port's mux carries
    (USB, DisplayPort, Thunderbolt-compatible, USB4) and its hot plug
    detect;
  - EC_CMD_PWM_GET_KEYBOARD_BACKLIGHT (22h): the percent and whether the
    controller drives a keyboard backlight at all;
    EC_CMD_PWM_SET_KEYBOARD_BACKLIGHT (23h): the percent.

  Plain Pascal (host tested by tools/LaptopPlatformTest).
}
unit Drivers.ChromeEcPowerDelivery;

{$mode objfpc}
{$pointermath on}

interface

const
  EcCommandGetCommandVersions = $0008;
  EcCommandGetKeyboardBacklight = $0022;
  EcCommandSetKeyboardBacklight = $0023;
  EcCommandUsbPdControl = $0101;
  EcCommandUsbPdPorts = $0102;
  EcCommandUsbPdPowerInfo = $0103;
  EcCommandUsbPdMuxInfo = $011A;

  { EC_CMD_USB_PD_POWER_INFO's role. }
  PdPowerDisconnected = 0;
  PdPowerSource = 1;
  PdPowerSink = 2;
  PdPowerSinkNotCharging = 3;
  { Its charger type. }
  PdChargerNone = 0;
  PdChargerPd = 1;
  PdChargerTypeC = 2;
  PdChargerProprietary = 3;
  PdChargerBc12Dcp = 4;
  PdChargerBc12Cdp = 5;
  PdChargerBc12Sdp = 6;
  PdChargerOther = 7;
  PdChargerVbus = 8;
  PdChargerUnknown = 9;
  PdChargerDedicated = 10;
  { Its dual role. }
  PdDualRoleNone = 0;
  PdDualRoleCharger = 1;
  PdDualRoleDevice = 2;

  { EC_CMD_USB_PD_CONTROL's answer: enabled bits. }
  PdControlCommsEnabled = $01;
  PdControlConnected = $02;
  PdControlPdCapable = $04;
  { Role bits. }
  PdControlRolePowerSource = $01;
  PdControlRoleDataHost = $02;
  PdControlRoleVconn = $04;
  PdControlRoleDualPower = $08;
  PdControlRoleDualData = $10;
  PdControlRoleUsbComm = $20;
  PdControlRoleUnconstrained = $40;
  { CC states (version 2). }
  PdCcNone = 0;
  PdCcAudioAccessory = 1;
  PdCcDebugAccessory = 2;
  PdCcSinkAttached = 3;
  PdCcSourceAttached = 4;
  PdCcSourceDebugAccessory = 5;

  { EC_CMD_USB_PD_MUX_INFO's flags. }
  PdMuxUsbEnabled = $01;
  PdMuxDisplayPortEnabled = $02;
  PdMuxPolarityInverted = $04;
  PdMuxHotPlugIrq = $08;
  PdMuxHotPlugLevel = $10;
  PdMuxSafeMode = $20;
  PdMuxThunderboltEnabled = $40;
  PdMuxUsb4Enabled = $80;

  PdStateNameLength = 32;
  PdPowerInfoLength = 16;
  PdControlVersion0Length = 4;
  PdControlVersion1Length = 35;
  PdControlVersion2Length = 41;

type
  TEcPdPowerInfo = record
    Role: Byte;
    ChargerType: Byte;
    DualRole: Byte;
    { Millivolts, milliamperes, microwatts. }
    VoltageMaximum: LongWord;
    VoltageNow: LongWord;
    CurrentMaximum: LongWord;
    CurrentLimit: LongWord;
    MaximumPower: LongWord;
  end;

  TEcPdControl = record
    Version: Byte;
    Enabled: Byte;
    Role: Byte;
    Polarity: Byte;
    { Version 0: a number; 1 and 2: a name. }
    StateNumber: Byte;
    StateName: array[0..PdStateNameLength] of Char;
    HasVersion2: Boolean;
    CcState: Byte;
    DisplayPortMode: Byte;
    ControlFlags: Byte;
    CableSpeed: Byte;
    CableGeneration: Byte;
  end;

{ EC_CMD_GET_CMD_VERSIONS version 1's parameters (2 bytes). }
procedure EncodeCommandVersionsQuery(Command: Word; Parameters: PByte);
function DecodeCommandVersions(Data: PByte; Length: LongWord; out VersionMask: LongWord): Boolean;
{ The highest version both the controller (Mask) and this driver
  (Highest) know; -1 if none. }
function HighestCommonVersion(Mask: LongWord; Highest: Integer): Integer;

function DecodePdPorts(Data: PByte; Length: LongWord; out PortCount: LongWord): Boolean;
{ One byte: the port. }
procedure EncodePdPort(Port: Byte; Parameters: PByte);
function DecodePdPowerInfo(Data: PByte; Length: LongWord; out Info: TEcPdPowerInfo): Boolean;
{ The question form of EC_CMD_USB_PD_CONTROL (4 bytes: the port, then
  "no change" for the role, the mux and the swap). }
procedure EncodePdControlQuery(Port: Byte; Parameters: PByte);
function DecodePdControl(Data: PByte; Length: LongWord; Version: Byte; out Control: TEcPdControl): Boolean;
function DecodePdMuxInfo(Data: PByte; Length: LongWord; out Flags: Byte): Boolean;

{ EC_CMD_PWM_GET_KEYBOARD_BACKLIGHT: the percent, and whether the
  controller has the backlight on at all. }
function DecodeKeyboardBacklight(Data: PByte; Length: LongWord; out Percent: Byte; out Enabled: Boolean): Boolean;
{ EC_CMD_PWM_SET_KEYBOARD_BACKLIGHT: one byte, 0-100. }
procedure EncodeKeyboardBacklight(Percent: LongWord; Parameters: PByte);

{ The power the port takes or gives now, in milliwatts (voltage now
  times the current limit; 0 when nothing is connected). }
function PdPortMilliwatts(constref Info: TEcPdPowerInfo): LongWord;
function PdRoleName(Role: Byte): PChar;
function PdChargerTypeName(ChargerType: Byte): PChar;

implementation

{ Plain units (host tests too): no runtime fill routine. }
procedure ClearBytes(Target: Pointer; Count: PtrUInt);
var
  Index: PtrUInt;
begin
  for Index := 1 to Count do
    PByte(Target)[Index - 1] := 0;
end;


function Read16(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8);
end;

function Read32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure EncodeCommandVersionsQuery(Command: Word; Parameters: PByte);
begin
  Parameters[0] := Byte(Command and $FF);
  Parameters[1] := Byte(Command shr 8);
end;

function DecodeCommandVersions(Data: PByte; Length: LongWord; out VersionMask: LongWord): Boolean;
begin
  VersionMask := 0;
  Result := Length >= 4;
  if Result then
    VersionMask := Read32(Data);
end;

function HighestCommonVersion(Mask: LongWord; Highest: Integer): Integer;
var
  Version: Integer;
begin
  for Version := Highest downto 0 do
    if (Mask and (LongWord(1) shl Version)) <> 0 then
      Exit(Version);
  Result := -1;
end;

function DecodePdPorts(Data: PByte; Length: LongWord; out PortCount: LongWord): Boolean;
begin
  PortCount := 0;
  Result := Length >= 1;
  if Result then
    PortCount := Data[0];
end;

procedure EncodePdPort(Port: Byte; Parameters: PByte);
begin
  Parameters[0] := Port;
end;

function DecodePdPowerInfo(Data: PByte; Length: LongWord; out Info: TEcPdPowerInfo): Boolean;
begin
  ClearBytes(@Info, SizeOf(Info));
  Result := Length >= PdPowerInfoLength;
  if not Result then
    Exit;
  Info.Role := Data[0];
  Info.ChargerType := Data[1];
  Info.DualRole := Data[2];
  { Data[3] is reserved. }
  Info.VoltageMaximum := Read16(Data + 4);
  Info.VoltageNow := Read16(Data + 6);
  Info.CurrentMaximum := Read16(Data + 8);
  Info.CurrentLimit := Read16(Data + 10);
  Info.MaximumPower := Read32(Data + 12);
end;

procedure EncodePdControlQuery(Port: Byte; Parameters: PByte);
begin
  Parameters[0] := Port;
  { USB_PD_CTRL_ROLE_NO_CHANGE, USB_PD_CTRL_MUX_NO_CHANGE,
    USB_PD_CTRL_SWAP_NONE. }
  Parameters[1] := 0;
  Parameters[2] := 0;
  Parameters[3] := 0;
end;

function DecodePdControl(Data: PByte; Length: LongWord; Version: Byte; out Control: TEcPdControl): Boolean;
var
  Index: Integer;
begin
  ClearBytes(@Control, SizeOf(Control));
  Control.Version := Version;
  case Version of
    0: Result := Length >= PdControlVersion0Length;
    1: Result := Length >= PdControlVersion1Length;
  else
    Result := Length >= PdControlVersion2Length;
  end;
  if not Result then
    Exit;
  Control.Enabled := Data[0];
  Control.Role := Data[1];
  Control.Polarity := Data[2];
  if Version = 0 then
  begin
    Control.StateNumber := Data[3];
    Exit;
  end;
  Index := 0;
  while (Index < PdStateNameLength) and (Data[3 + Index] <> 0) do
  begin
    if Data[3 + Index] in [32..126] then
      Control.StateName[Index] := Char(Data[3 + Index])
    else
      Control.StateName[Index] := '?';
    Inc(Index);
  end;
  Control.StateName[Index] := #0;
  if Version >= 2 then
  begin
    Control.HasVersion2 := True;
    Control.CcState := Data[35];
    Control.DisplayPortMode := Data[36];
    { Data[37] is reserved. }
    Control.ControlFlags := Data[38];
    Control.CableSpeed := Data[39];
    Control.CableGeneration := Data[40];
  end;
end;

function DecodePdMuxInfo(Data: PByte; Length: LongWord; out Flags: Byte): Boolean;
begin
  Flags := 0;
  Result := Length >= 1;
  if Result then
    Flags := Data[0];
end;

function DecodeKeyboardBacklight(Data: PByte; Length: LongWord; out Percent: Byte; out Enabled: Boolean): Boolean;
begin
  Percent := 0;
  Enabled := False;
  Result := Length >= 2;
  if not Result then
    Exit;
  Percent := Data[0];
  if Percent > 100 then
    Percent := 100;
  Enabled := Data[1] <> 0;
end;

procedure EncodeKeyboardBacklight(Percent: LongWord; Parameters: PByte);
begin
  if Percent > 100 then
    Percent := 100;
  Parameters[0] := Byte(Percent);
end;

function PdPortMilliwatts(constref Info: TEcPdPowerInfo): LongWord;
begin
  if Info.Role = PdPowerDisconnected then
    Exit(0);
  Result := LongWord((QWord(Info.VoltageNow) * Info.CurrentLimit) div 1000);
end;

function PdRoleName(Role: Byte): PChar;
begin
  case Role of
    PdPowerDisconnected: Result := 'nothing';
    PdPowerSource: Result := 'source';
    PdPowerSink: Result := 'sink';
    PdPowerSinkNotCharging: Result := 'sink (not charging)';
  else
    Result := 'unknown role';
  end;
end;

function PdChargerTypeName(ChargerType: Byte): PChar;
begin
  case ChargerType of
    PdChargerNone: Result := 'none';
    PdChargerPd: Result := 'USB PD';
    PdChargerTypeC: Result := 'Type-C current';
    PdChargerProprietary: Result := 'proprietary';
    PdChargerBc12Dcp: Result := 'BC 1.2 DCP';
    PdChargerBc12Cdp: Result := 'BC 1.2 CDP';
    PdChargerBc12Sdp: Result := 'BC 1.2 SDP';
    PdChargerOther: Result := 'other';
    PdChargerVbus: Result := 'VBUS';
    PdChargerDedicated: Result := 'dedicated';
  else
    Result := 'unknown';
  end;
end;

end.
