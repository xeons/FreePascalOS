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
  What the Framework embedded controller says of the USB-C ports (its
  power delivery commands, Drivers.ChromeEcPowerDelivery), and its own
  keyboard backlight where it has one (the Framework Laptop 13's; the
  16's keyboard modules light themselves, Drivers.QmkKeyboardBacklight).

  Only questions are sent, never a setter of power: GET_CMD_VERSIONS
  first, for each command used, so that a command the controller does
  not know is never sent; USB_PD_PORTS; then per port USB_PD_POWER_INFO
  (role, charger, voltage, current), USB_PD_CONTROL in its question form
  (port, then "no change" for role, mux and swap) and USB_PD_MUX_INFO
  (USB, DisplayPort, USB4, Thunderbolt). The keyboard backlight's
  PWM_GET/PWM_SET_KEYBOARD_BACKLIGHT is the one setter, a documented one.

  At start (the platform thread, after Drivers.FrameworkEc):
    [usb-c] 4 ports (embedded controller): port 0 nothing; port 1 sink
    20000 mV 3250 mA (65000 mW, PD charger, SNK_READY) charging; ...
  Then PollFrameworkUsbPorts (the platform thread, every few seconds)
  reads them again and logs each port that changed ("[usb-c] port 1:
  connected, sink ..."). GetUsbCPorts gives the latest for
  CallGetPlatformState.
}
unit Drivers.FrameworkUsbPorts;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

procedure StartFrameworkUsbPorts;
procedure PollFrameworkUsbPorts;
{ The ports and the charger input power (mW); False if not known. }
function GetUsbCPorts(out Count: LongWord; out Ports: array of TAbiUsbCPort; out InputMilliwatts: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Drivers.ChromeEcCommands,
  Drivers.ChromeEcPowerDelivery,
  Drivers.ChromeEcCells,
  Drivers.FrameworkEc,
  Io.KeyboardBacklight,
  Drivers.ChromeEcUsbPdCharger,
  Drivers.ChromeEcTypec,
  Debug.Output;

const
  HighestControlVersion = 2;

var
  Lock: TSpinLock;
  Known: Boolean = False;
  PortCount: LongWord = 0;
  Ports: array[0..AbiPlatformUsbCPortCapacity - 1] of TAbiUsbCPort;
  InputPower: LongWord;
  HasPowerInfo: Boolean;
  HasMuxInfo: Boolean;
  ControlVersion: Integer = -1;

{ --- Commands ------------------------------------------------------------------------ }

{ The versions of Code the controller knows (a bit each); 0 if none or
  it would not say. }
function VersionsOf(Code: Word): LongWord;
var
  Parameters: array[0..1] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
begin
  EncodeCommandVersionsQuery(Code, @Parameters[0]);
  if (SendFrameworkEcCommand(EcCommandGetCommandVersions, 1, @Parameters[0], 2, @Answer[0], SizeOf(Answer),
      Length) <> EcResultSuccess) or not DecodeCommandVersions(@Answer[0], Length, Result) then
    Result := 0;
end;

function AskPowerInfo(Port: Byte; out Info: TEcPdPowerInfo): Boolean;
var
  Parameters: array[0..0] of Byte;
  Answer: array[0..31] of Byte;
  Length: LongWord;
begin
  EncodePdPort(Port, @Parameters[0]);
  Result := (SendFrameworkEcCommand(EcCommandUsbPdPowerInfo, 0, @Parameters[0], 1, @Answer[0], SizeOf(Answer),
    Length) = EcResultSuccess) and DecodePdPowerInfo(@Answer[0], Length, Info);
end;

function AskControl(Port: Byte; out Control: TEcPdControl): Boolean;
var
  Parameters: array[0..3] of Byte;
  Answer: array[0..63] of Byte;
  Length: LongWord;
begin
  if ControlVersion < 0 then
    Exit(False);
  EncodePdControlQuery(Port, @Parameters[0]);
  Result := (SendFrameworkEcCommand(EcCommandUsbPdControl, Byte(ControlVersion), @Parameters[0], 4, @Answer[0],
    SizeOf(Answer), Length) = EcResultSuccess) and DecodePdControl(@Answer[0], Length, Byte(ControlVersion), Control);
end;

function AskMux(Port: Byte; out Flags: Byte): Boolean;
var
  Parameters: array[0..0] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
begin
  Flags := 0;
  if not HasMuxInfo then
    Exit(False);
  EncodePdPort(Port, @Parameters[0]);
  Result := (SendFrameworkEcCommand(EcCommandUsbPdMuxInfo, 0, @Parameters[0], 1, @Answer[0], SizeOf(Answer),
    Length) = EcResultSuccess) and DecodePdMuxInfo(@Answer[0], Length, Flags);
end;

{ --- One port ------------------------------------------------------------------------- }

procedure ReadPort(Port: Byte; out Record_: TAbiUsbCPort);
var
  Info: TEcPdPowerInfo;
  Control: TEcPdControl;
  Mux: Byte;
  HasInfo, HasControl, HasMux: Boolean;
begin
  ZeroMemory(@Record_, SizeOf(Record_));
  ZeroMemory(@Info, SizeOf(Info));
  ZeroMemory(@Control, SizeOf(Control));
  Mux := 0;
  HasInfo := HasPowerInfo and AskPowerInfo(Port, Info);
  HasControl := False;
  HasMux := False;
  if HasInfo then
  begin
    { The cros-usbpd-charger cell's supply of the port. }
    UpdateUsbPdCharger(Port, Info);
    Record_.ChargerType := Info.ChargerType;
    case Info.Role of
      PdPowerSource:
        Record_.Flags := Record_.Flags or UsbCPortConnected or UsbCPortPowerSource;
      PdPowerSink:
        Record_.Flags := Record_.Flags or UsbCPortConnected or UsbCPortPowerSink or UsbCPortCharging;
      PdPowerSinkNotCharging:
        Record_.Flags := Record_.Flags or UsbCPortConnected or UsbCPortPowerSink;
    end;
    if Info.Role <> PdPowerDisconnected then
    begin
      Record_.VoltageMillivolts := Info.VoltageNow;
      Record_.CurrentMilliamps := Info.CurrentLimit;
      Record_.PowerMilliwatts := PdPortMilliwatts(Info);
      Record_.MaximumPowerMilliwatts := Info.MaximumPower div 1000;
    end;
  end;
  HasControl := AskControl(Port, Control);
  if HasControl then
  begin
    if (Control.Enabled and PdControlConnected) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortConnected;
    if (Control.Enabled and PdControlPdCapable) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortPdCapable;
    if (Control.Role and PdControlRoleDataHost) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortDataHost;
    CopyText(@Record_.StateName[0], @Control.StateName[0], AbiPlatformNameCapacity);
  end;
  HasMux := AskMux(Port, Mux);
  if HasMux then
  begin
    if (Mux and PdMuxUsbEnabled) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortUsb;
    if (Mux and PdMuxDisplayPortEnabled) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortDisplayPort;
    if (Mux and PdMuxUsb4Enabled) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortUsb4;
    if (Mux and PdMuxThunderboltEnabled) <> 0 then
      Record_.Flags := Record_.Flags or UsbCPortThunderbolt;
  end;
  { The Type-C connector class's port, partner, cable and modes. }
  UpdateChromeEcTypec(Port, HasInfo, Info, HasControl, Control, HasMux, Mux);
end;

procedure WritePort(Port: LongWord; constref Record_: TAbiUsbCPort);
begin
  DebugWrite('port ');
  DebugWriteDecimal(Port);
  if (Record_.Flags and UsbCPortConnected) = 0 then
  begin
    DebugWrite(' nothing');
    Exit;
  end;
  if (Record_.Flags and UsbCPortPowerSink) <> 0 then
    DebugWrite(' sink ')
  else if (Record_.Flags and UsbCPortPowerSource) <> 0 then
    DebugWrite(' source ')
  else
    DebugWrite(' connected ');
  if Record_.VoltageMillivolts <> 0 then
  begin
    DebugWriteDecimal(Record_.VoltageMillivolts);
    DebugWrite(' mV ');
    DebugWriteDecimal(Record_.CurrentMilliamps);
    DebugWrite(' mA (');
    DebugWriteDecimal(Record_.PowerMilliwatts);
    DebugWrite(' mW');
    if (Record_.Flags and UsbCPortPowerSink) <> 0 then
    begin
      DebugWrite(', ');
      DebugWrite(PdChargerTypeName(Byte(Record_.ChargerType)));
    end;
    DebugWrite(')');
  end;
  if Record_.StateName[0] <> #0 then
  begin
    DebugWrite(' ');
    DebugWrite(@Record_.StateName[0]);
  end;
  if (Record_.Flags and UsbCPortCharging) <> 0 then
    DebugWrite(' charging');
  if (Record_.Flags and UsbCPortDisplayPort) <> 0 then
    DebugWrite(' DisplayPort');
  if (Record_.Flags and UsbCPortUsb4) <> 0 then
    DebugWrite(' USB4');
  if (Record_.Flags and UsbCPortThunderbolt) <> 0 then
    DebugWrite(' Thunderbolt');
  if (Record_.Flags and UsbCPortUsb) <> 0 then
    DebugWrite(' USB');
end;

function Near(First, Second, Tolerance: LongWord): Boolean;
begin
  if First > Second then
    Result := First - Second < Tolerance
  else
    Result := Second - First < Tolerance;
end;

function SamePort(constref First, Second: TAbiUsbCPort): Boolean;
begin
  { A few millivolts or milliamperes either way is not a change. }
  Result := (First.Flags = Second.Flags) and (First.ChargerType = Second.ChargerType) and
    Near(First.VoltageMillivolts, Second.VoltageMillivolts, 500) and
    Near(First.CurrentMilliamps, Second.CurrentMilliamps, 250);
end;

{ --- Keyboard backlight -------------------------------------------------------------- }

function GetEcLight(Context: Pointer; out Percent: LongWord): Boolean;
var
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Level: Byte;
  Enabled: Boolean;
begin
  Percent := 0;
  { Its cell's driver stopped (cros-keyboard-leds): not asked. }
  if not EcCellIsRunning(EcCellKeyboardLeds) then
    Exit(False);
  Result := (SendFrameworkEcCommand(EcCommandGetKeyboardBacklight, 0, nil, 0, @Answer[0], SizeOf(Answer),
    Length) = EcResultSuccess) and DecodeKeyboardBacklight(@Answer[0], Length, Level, Enabled);
  if Result then
    Percent := Level;
end;

function SetEcLight(Context: Pointer; Percent: LongWord): Boolean;
var
  Parameters: array[0..0] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
begin
  if not EcCellIsRunning(EcCellKeyboardLeds) then
    Exit(False);
  EncodeKeyboardBacklight(Percent, @Parameters[0]);
  Result := SendFrameworkEcCommand(EcCommandSetKeyboardBacklight, 0, @Parameters[0], 1, @Answer[0],
    SizeOf(Answer), Length) = EcResultSuccess;
end;

procedure FindEcLight;
var
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Level: Byte;
  Enabled: Boolean;
begin
  if ((VersionsOf(EcCommandGetKeyboardBacklight) and 1) = 0) or
     ((VersionsOf(EcCommandSetKeyboardBacklight) and 1) = 0) then
  begin
    DebugWriteLine('[kbd-light] the embedded controller has no keyboard backlight commands (the 16''s keyboard ' +
      'modules light themselves)');
    Exit;
  end;
  if (SendFrameworkEcCommand(EcCommandGetKeyboardBacklight, 0, nil, 0, @Answer[0], SizeOf(Answer),
      Length) <> EcResultSuccess) or not DecodeKeyboardBacklight(@Answer[0], Length, Level, Enabled) then
  begin
    DebugWriteLine('[kbd-light] the embedded controller lists PWM_GET_KEYBOARD_BACKLIGHT but did not answer it');
    Exit;
  end;
  if not Enabled then
  begin
    DebugWriteLine('[kbd-light] the embedded controller says its keyboard backlight is not there');
    Exit;
  end;
  RegisterKeyboardLight('Framework embedded controller', @SetEcLight, @GetEcLight, nil, Level);
end;

{ --- Start and poll -------------------------------------------------------------------- }

procedure StartFrameworkUsbPorts;
var
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Count: LongWord;
  Index: Integer;
begin
  if not FrameworkEcIsPresent then
    Exit;
  InitializeSpinLock(Lock);
  FindEcLight;
  if (VersionsOf(EcCommandUsbPdPorts) and 1) = 0 then
  begin
    DebugWriteLine('[usb-c] the embedded controller does not list USB_PD_PORTS: no USB-C port state');
    Exit;
  end;
  if (SendFrameworkEcCommand(EcCommandUsbPdPorts, 0, nil, 0, @Answer[0], SizeOf(Answer), Length) <>
      EcResultSuccess) or not DecodePdPorts(@Answer[0], Length, Count) or (Count = 0) then
  begin
    DebugWriteLine('[usb-c] USB_PD_PORTS did not answer: no USB-C port state');
    Exit;
  end;
  if Count > AbiPlatformUsbCPortCapacity then
    Count := AbiPlatformUsbCPortCapacity;
  HasPowerInfo := (VersionsOf(EcCommandUsbPdPowerInfo) and 1) <> 0;
  HasMuxInfo := (VersionsOf(EcCommandUsbPdMuxInfo) and 1) <> 0;
  ControlVersion := HighestCommonVersion(VersionsOf(EcCommandUsbPdControl), HighestControlVersion);
  InputPower := 0;
  for Index := 0 to Count - 1 do
  begin
    ReadPort(Byte(Index), Ports[Index]);
    if (Ports[Index].Flags and UsbCPortPowerSink) <> 0 then
      Inc(InputPower, Ports[Index].PowerMilliwatts);
  end;
  PortCount := Count;
  Known := True;
  DebugBeginMessage;
  DebugWriteTag('usb-c');
  DebugWriteDecimal(Count);
  DebugWrite(' ports (embedded controller; power info ');
  if HasPowerInfo then
    DebugWrite('yes')
  else
    DebugWrite('no');
  DebugWrite(', control v');
  if ControlVersion >= 0 then
    DebugWriteDecimal(LongWord(ControlVersion))
  else
    DebugWrite('-');
  DebugWrite(', mux ');
  if HasMuxInfo then
    DebugWrite('yes')
  else
    DebugWrite('no');
  DebugWrite('):');
  for Index := 0 to Count - 1 do
  begin
    DebugWrite(' ');
    WritePort(Index, Ports[Index]);
    if Index + 1 < Count then
      DebugWrite(';');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure PollFrameworkUsbPorts;
var
  Index: Integer;
  Fresh: TAbiUsbCPort;
  Changed: Boolean;
  PreviousLevel: TPriorityLevel;
  Total: LongWord;
begin
  { Its cell's driver stopped (cros-usbpd-charger): the last reading
    stays, not asked again. }
  if not Known or not EcCellIsRunning(EcCellUsbPdCharger) then
    Exit;
  Total := 0;
  for Index := 0 to PortCount - 1 do
  begin
    ReadPort(Byte(Index), Fresh);
    Changed := not SamePort(Fresh, Ports[Index]);
    if (Fresh.Flags and UsbCPortPowerSink) <> 0 then
      Inc(Total, Fresh.PowerMilliwatts);
    PreviousLevel := AcquireSpinLock(Lock);
    Ports[Index] := Fresh;
    ReleaseSpinLock(Lock, PreviousLevel);
    if Changed then
    begin
      DebugBeginMessage;
      DebugWriteTag('usb-c');
      WritePort(Index, Fresh);
      DebugWriteLine('');
      DebugEndMessage;
    end;
  end;
  InputPower := Total;
end;

function GetUsbCPorts(out Count: LongWord; out Ports: array of TAbiUsbCPort; out InputMilliwatts: LongWord): Boolean;
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Count := 0;
  InputMilliwatts := 0;
  if not Known or not EcCellIsRunning(EcCellUsbPdCharger) then
    Exit(False);
  PreviousLevel := AcquireSpinLock(Lock);
  Count := PortCount;
  if Count > LongWord(Length(Ports)) then
    Count := Length(Ports);
  for Index := 0 to Count - 1 do
    Ports[Index] := Drivers.FrameworkUsbPorts.Ports[Index];
  InputMilliwatts := InputPower;
  ReleaseSpinLock(Lock, PreviousLevel);
  Result := True;
end;

end.
